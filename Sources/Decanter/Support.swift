import Foundation

enum Paths {
    static let fm = FileManager.default
    /// ~/Library/Application Support/Decanter.
    static let support: URL = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Decanter", isDirectory: true)
    static let wineDir = support.appendingPathComponent("wine", isDirectory: true)
    static let dxvkDir = support.appendingPathComponent("dxvk", isDirectory: true)
    /// Default local folder per bottle. UserDefaults keeps the selected bottle root in Decanter's
    /// existing app-support location so preferences remain local when bottles move to an SSD.
    static let defaultBottles = support.appendingPathComponent("Bottles", isDirectory: true)
    static var bottles: URL {
        guard let path = UserDefaults.standard.string(forKey: "bottleStoragePath"), !path.isEmpty else {
            return defaultBottles
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }
    static let logs: URL = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Decanter", isDirectory: true)
    static let appsOut: URL = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Decanter Bottles", isDirectory: true)

    static func ensure(_ url: URL) {
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
    }

}

struct DecanterError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Turns chunks of process output into whole lines for the Activity log. Text left without a line
/// break is held until more arrives, except a waiting prompt ("Password:", "Enter code:"), which is
/// shown at once because nothing more comes until someone answers it.
final class LineBuffer: @unchecked Sendable {
    private let deliver: @Sendable (String) -> Void
    private let guardLock = NSLock()
    private var partial = ""

    init(onLine: @escaping @Sendable (String) -> Void) { deliver = onLine }

    func feed(_ data: Data) {
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        if let text { feed(text) }
    }

    func feed(_ text: String) {
        guardLock.lock()
        var parts = (partial + text).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        partial = parts.removeLast()
        if Self.isPrompt(partial) { parts.append(partial); partial = "" }
        guardLock.unlock()
        parts.filter { !$0.allSatisfy(\.isWhitespace) }.forEach(deliver)
    }

    func flush() {
        guardLock.lock()
        let leftover = partial
        partial = ""
        guardLock.unlock()
        if !leftover.allSatisfy(\.isWhitespace) { deliver(leftover) }
    }

    /// Ends with a colon after "password" or "code" on the same line, ignoring trailing spaces.
    static func isPrompt(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasSuffix(":") else { return false }
        let lower = trimmed.lowercased()
        return lower.contains("password") || lower.contains("code")
    }
}

enum ProcessRunner {
    /// Starts `executable` and passes each line it prints (output and errors together) to `onLine`.
    /// Returns its exit status once it ends, or -1 if it couldn't start.
    @discardableResult
    static func run(_ executable: URL,
                    _ args: [String],
                    env: [String: String] = [:],
                    cwd: URL? = nil,
                    onLine: @escaping @Sendable (String) -> Void = { _ in }) async -> Int32 {
        let process = Process()
        process.executableURL = executable
        process.arguments = args
        process.environment = ProcessInfo.processInfo.environment.merging(env) { $1 }
        process.currentDirectoryURL = cwd
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        let lines = LineBuffer(onLine: onLine)
        let reader = output.fileHandleForReading
        return await withCheckedContinuation { finished in
            reader.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty { handle.readabilityHandler = nil } else { lines.feed(chunk) }
            }
            process.terminationHandler = { ended in
                reader.readabilityHandler = nil
                if let tail = try? reader.readToEnd() { lines.feed(tail) }
                lines.flush()
                finished.resume(returning: ended.terminationStatus)
            }
            do { try process.run() } catch {
                reader.readabilityHandler = nil
                onLine("Couldn't start \(executable.lastPathComponent): \(error.localizedDescription)")
                finished.resume(returning: -1)
            }
        }
    }

    /// Runs a program to completion and returns its status with everything it printed.
    static func capture(_ executable: String, _ args: [String], env: [String: String] = [:]) async -> (Int32, String) {
        let printed = Collected()
        let status = await run(URL(fileURLWithPath: executable), args, env: env, onLine: printed.append)
        return (status, printed.text)
    }

    /// Lines gathered from a process, safe to add to from its output thread.
    final class Collected: @unchecked Sendable {
        private let guardLock = NSLock()
        private var gathered: [String] = []
        @Sendable func append(_ line: String) { guardLock.withLock { gathered.append(line) } }
        var text: String { guardLock.withLock { gathered.joined(separator: "\n") } }
    }
}

enum Net {
    private static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("Decanter", forHTTPHeaderField: "User-Agent")
        return request
    }

    private static func check(_ response: URLResponse, _ what: String) throws {
        guard let code = (response as? HTTPURLResponse)?.statusCode, !(200...299).contains(code) else { return }
        throw DecanterError("\(what) failed (HTTP \(code)).")
    }

    /// Downloads `url` to `dest`, replacing anything already there.
    static func download(_ url: URL, to dest: URL) async throws {
        let (file, response) = try await URLSession.shared.download(for: request(url))
        try check(response, "Downloading \(url.lastPathComponent)")
        let fm = FileManager.default
        if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
        try fm.moveItem(at: file, to: dest)
    }

    /// A release on GitHub: its tag and downloadable files.
    struct GitHubRelease: Decodable {
        struct Asset: Decodable {
            let name: String
            let url: URL
            enum CodingKeys: String, CodingKey { case name, url = "browser_download_url" }
        }
        let tag: String
        let assets: [Asset]
        enum CodingKeys: String, CodingKey { case tag = "tag_name", assets }
    }

    /// The release of `repository` ("owner/name") with this tag, or its newest one when tag is nil.
    static func release(_ repository: String, tag: String? = nil) async throws -> GitHubRelease {
        let which = tag.map { "tags/\($0)" } ?? "latest"
        let url = URL(string: "https://api.github.com/repos/\(repository)/releases/\(which)")!
        let (data, response) = try await URLSession.shared.data(for: request(url))
        try check(response, "Looking up \(repository)")
        return try JSONDecoder().decode(GitHubRelease.self, from: data)
    }
}

extension String {
    /// This text as one word for bash: wrapped in single quotes, with any single quote spliced in.
    var shellQuoted: String { "'\(replacingOccurrences(of: "'", with: #"'"'"'"#))'" }

    /// Usable as a file or folder name: characters macOS or Windows reject become spaces, and runs
    /// of spaces shrink to one. Never empty.
    var fileSafe: String {
        let rejected = Set(#"/\:?%*|"<>"#)
        let words = String(map { rejected.contains($0) ? " " : $0 }).split(whereSeparator: \.isWhitespace)
        return words.isEmpty ? "Game" : words.joined(separator: " ")
    }

    /// The words of a simple command line: split at spaces, except inside single or double quotes,
    /// which are removed. "" counts as an empty word.
    var argumentWords: [String] {
        var words: [String] = []
        var word: String?
        var openQuote: Character?
        for character in self {
            if let quote = openQuote {
                if character == quote { openQuote = nil } else { word!.append(character) }
            } else if character == "'" || character == "\"" {
                openQuote = character
                word = word ?? ""
            } else if character.isWhitespace {
                if let finished = word { words.append(finished) }
                word = nil
            } else {
                word = (word ?? "") + String(character)
            }
        }
        if let last = word { words.append(last) }
        return words
    }
}
