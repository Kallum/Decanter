import Foundation

/// Running any Windows command in a bottle (the Run Command window): splitting what was typed into a
/// program and its arguments, extra environment variables, Wine's log channels, and turning a command
/// into a tile.
enum RunCommand {
    /// Splits a typed command into words. Double or single quotes keep spaces inside a word; backslashes
    /// are left alone, since Windows paths are full of them.
    static func split(_ line: String) -> [String] { line.argumentWords }

    /// What Wine is asked to run: an .msi goes through Windows Installer, anything else runs as typed
    /// (a Mac path to a program, a C:\ path, or a Windows command such as `cmd` or `notepad`).
    static func wineArguments(for words: [String]) -> [String] {
        guard let first = words.first else { return [] }
        if first.lowercased().hasSuffix(".msi") { return ["msiexec", "/i"] + words }
        return words
    }

    /// The folder a Mac path to a program is in, so it starts where it lives (like double-clicking it).
    static func workingDirectory(for words: [String]) -> URL? {
        guard let first = words.first, first.hasPrefix("/") else { return nil }
        let folder = URL(fileURLWithPath: first).deletingLastPathComponent()
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder) && isFolder.boolValue ? folder : nil
    }

    /// `NAME=value` pairs separated by spaces (quote a value to give it spaces).
    static func environment(from text: String) throws -> [String: String] {
        var result: [String: String] = [:]
        for word in split(text) {
            guard let equals = word.firstIndex(of: "=") else {
                throw DecanterError("“\(word)” isn't an environment variable. Write each one as NAME=value.")
            }
            let name = String(word[..<equals])
            guard isVariableName(name) else {
                throw DecanterError("“\(name)” isn't a valid environment variable name. Use letters, digits and underscores, not starting with a digit.")
            }
            result[name] = String(word[word.index(after: equals)...])
        }
        return result
    }

    private static func isVariableName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, !CharacterSet.decimalDigits.contains(first) else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_"))
        return name.unicodeScalars.allSatisfy { $0.isASCII && allowed.contains($0) }
    }

    /// WINEDEBUG for a run: silent without a log file; with one, Wine's errors and warnings plus any
    /// extra channels typed (e.g. "+loaddll +seh" or "+loaddll,+seh").
    static func wineDebug(logging: Bool, channels: String) -> String {
        guard logging else { return "-all" }
        let extra = channels.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
        return (["err+all", "warn+all", "fixme-all"] + extra).joined(separator: ",")
    }

    /// Where a bottle's Run Command log goes.
    static func logFile(for bottleID: UUID) -> URL {
        Paths.logs.appendingPathComponent("run-command-\(bottleID.uuidString).log")
    }

    /// The tile a command can be saved as: its program must be an .exe in the bottle's C: drive, given
    /// as a Mac path inside the bottle or a C:\ path. Nil for anything else (it couldn't open later).
    static func program(for words: [String], prefix: URL) -> BottleProgram? {
        guard let first = words.first, first.lowercased().hasSuffix(".exe") else { return nil }
        let driveC = prefix.appendingPathComponent("drive_c", isDirectory: true).standardizedFileURL.path + "/"
        let path: String?
        if first.hasPrefix("/") {
            let full = URL(fileURLWithPath: first).standardizedFileURL.path
            path = full.hasPrefix(driveC) ? String(full.dropFirst(driveC.count)) : nil
        } else {
            path = ApplicationInstaller.driveCPath(fromWindows: first)
        }
        guard let path, !path.isEmpty else { return nil }
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let program = BottleProgram(name: name, path: path, arguments: Array(words.dropFirst()))
        return program.executableURL(prefix: prefix) == nil ? nil : program
    }
}
