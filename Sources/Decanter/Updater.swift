import AppKit
import Foundation

/// The update feed: a small JSON file at a link the person sharing Decanter hosts (Dropbox, a web
/// server…). Scripts/publish-update.sh writes it.
///
///     { "decanter":  { "version": "0.2.0", "url": "https://…/Decanter-0.2.0.zip", "sha256": "…" },
///       "d3dmetal": { "version": "4.0b3", "url": "https://…/D3DMetal-setup.zip", "sha256": "…" },
///       "notes": "What changed" }
///
/// Both entries are optional. "d3dmetal" is a setup exported by Decanter (the engine plus D3DMetal),
/// so D3DMetal and the engine can update without a new Decanter.
struct UpdateFeed: Codable, Equatable, Sendable {
    struct Item: Codable, Equatable, Sendable {
        var version: String
        var url: URL
        var sha256: String
        /// For "d3dmetal": the engine version inside the setup, so an engine-only update shows too.
        var engine: String?
    }
    var decanter: Item?
    var d3dmetal: Item?
    var notes: String?

    init(decanter: Item? = nil, d3dmetal: Item? = nil, notes: String? = nil) {
        self.decanter = decanter; self.d3dmetal = d3dmetal; self.notes = notes
    }

    private enum CodingKeys: String, CodingKey { case decanter, d3dmetal, notes }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        decanter = try c.decodeIfPresent(Item.self, forKey: .decanter)
        d3dmetal = try c.decodeIfPresent(Item.self, forKey: .d3dmetal)
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(decanter, forKey: .decanter)
        try c.encodeIfPresent(d3dmetal, forKey: .d3dmetal)
        try c.encodeIfPresent(notes, forKey: .notes)
    }
}

enum Updater {
    static let feedKey = "DecanterUpdateURL"

    /// The update link built into the app (UPDATE_URL=… ./build.sh). It can't be changed in the app,
    /// so every copy only ever updates from where it was built to.
    static var feedURL: URL? {
        guard let text = (Bundle.main.object(forInfoDictionaryKey: feedKey) as? String)?
            .trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        return directLink(text)
    }

    /// Only https links (plain http only on this Mac, for testing), and Dropbox share links turned
    /// into direct downloads.
    static func directLink(_ text: String) -> URL? {
        guard var parts = URLComponents(string: text), let host = parts.host?.lowercased() else { return nil }
        let scheme = parts.scheme?.lowercased()
        guard scheme == "https" || (scheme == "http" && (host == "localhost" || host == "127.0.0.1")) else { return nil }
        if let host = parts.host?.lowercased(), host == "dropbox.com" || host.hasSuffix(".dropbox.com") {
            var items = (parts.queryItems ?? []).filter { $0.name != "dl" && $0.name != "raw" }
            items.append(URLQueryItem(name: "dl", value: "1"))
            parts.queryItems = items
        }
        return parts.url
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// "0.10.0" is newer than "0.9.2"; "1.0" equals "1.0.0".
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        func parts(_ v: String) -> [Int] { v.split(whereSeparator: { !$0.isNumber }).map { Int($0) ?? 0 } }
        var a = parts(candidate), b = parts(current)
        let count = max(a.count, b.count)
        a += Array(repeating: 0, count: count - a.count)
        b += Array(repeating: 0, count: count - b.count)
        return a.lexicographicallyPrecedes(b) == false && a != b
    }

    static func fetchFeed(_ url: URL) async throws -> UpdateFeed {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("Decanter", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw DecanterError("Couldn't reach the update link (HTTP \(http.statusCode)).")
        }
        do { return try JSONDecoder().decode(UpdateFeed.self, from: data) }
        catch { throw DecanterError("The update link doesn't point to a Decanter update file (update.json).") }
    }

    static var workFolder: URL { Paths.support.appendingPathComponent("updates", isDirectory: true) }

    /// Downloads an item and checks it against its SHA-256 before anything uses it.
    static func download(_ item: UpdateFeed.Item, named name: String) async throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: workFolder, withIntermediateDirectories: true)
        let file = workFolder.appendingPathComponent(name)
        try await Net.download(directLink(item.url.absoluteString) ?? item.url, to: file)
        guard try D3DMetalRuntime.sha256(of: file) == item.sha256.lowercased() else {
            try? fm.removeItem(at: file)
            throw DecanterError("The download doesn't match the update file's checksum, so it wasn't installed.")
        }
        return file
    }

    // MARK: Decanter itself

    /// Unpacks a downloaded Decanter zip and checks it's Decanter at the expected version.
    /// Returns the new app, ready to swap in.
    static func stageApp(from zip: URL, expecting version: String,
                         bundleID: String? = Bundle.main.bundleIdentifier) async throws -> URL {
        let fm = FileManager.default
        let staging = zip.deletingLastPathComponent().appendingPathComponent("staged", isDirectory: true)
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        let status = await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-x", "-k", zip.path, staging.path])
        let apps = ((try? fm.contentsOfDirectory(atPath: staging.path)) ?? []).filter { $0.hasSuffix(".app") }
        guard status == 0, apps.count == 1 else { throw DecanterError("The update doesn't contain Decanter.") }
        let app = staging.appendingPathComponent(apps[0], isDirectory: true)
        guard let info = Bundle(url: app)?.infoDictionary,
              let bundleID, let newID = info["CFBundleIdentifier"] as? String,
              newID == bundleID
        else { throw DecanterError("The update isn't Decanter, so it wasn't installed.") }
        guard info["CFBundleShortVersionString"] as? String == version else {
            throw DecanterError("The update's version doesn't match the update file.")
        }
        let check = await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/codesign"), ["--verify", "--deep", "--strict", app.path])
        guard check == 0 else { throw DecanterError("The update's code signature is broken, so it wasn't installed.") }
        // Downloaded by Decanter itself, already checked against the update file.
        _ = await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/xattr"), ["-dr", "com.apple.quarantine", app.path])
        return app
    }

    /// The script that swaps the app once Decanter has quit, then opens the new one. If the swap
    /// fails it puts the old app back, so Decanter is never left missing.
    static func swapScript(pid: Int32, app: URL, staged: URL, reopen: Bool = true) -> String {
        let backup = staged.deletingLastPathComponent().appendingPathComponent("previous.app").path
        return """
        #!/bin/bash
        while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done
        APP=\(app.path.shellQuoted); NEW=\(staged.path.shellQuoted); OLD=\(backup.shellQuoted)
        rm -rf "$OLD"
        if mv "$APP" "$OLD"; then
          if mv "$NEW" "$APP"; then rm -rf "$OLD"; else mv "$OLD" "$APP"; fi
        fi
        # The download and unpacked copy aren't needed any more.
        rm -rf "$(dirname "$NEW")" "$(dirname "$(dirname "$NEW")")"/*.zip
        \(reopen ? #"open "$APP""# : "")
        """
    }

    /// Quits Decanter, swaps in the staged app and reopens it.
    @MainActor static func relaunch(into staged: URL) throws {
        let app = Bundle.main.bundleURL
        guard app.pathExtension == "app" else { throw DecanterError("Decanter isn't running from an app, so it can't update itself.") }
        guard FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
            throw DecanterError("Decanter can't replace itself in \(app.deletingLastPathComponent().path). Move Decanter to your Applications folder and try again.")
        }
        let script = workFolder.appendingPathComponent("swap.sh")
        try swapScript(pid: ProcessInfo.processInfo.processIdentifier, app: app, staged: staged)
            .write(to: script, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path]
        try process.run()
        // Quit normally; if something (an open sheet, for one) holds the app open, exit anyway so
        // the waiting swap script can run. Bottles and games are separate processes and keep running.
        for window in NSApp.windows { if let sheet = window.attachedSheet { window.endSheet(sheet) } }
        NSApp.terminate(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { exit(0) }
    }
}

/// What the update window shows, and the work behind its buttons.
@MainActor final class UpdateCenter: ObservableObject {
    enum State: Equatable {
        case idle, checking, upToDate, failed(String)
        case available(UpdateFeed)
    }
    @Published private(set) var state: State = .idle
    @Published private(set) var work: String?
    @Published var showWindow = false
    @Published private(set) var d3dmetalInstalled: String?

    var appUpdate: UpdateFeed.Item? {
        guard case .available(let feed) = state, let item = feed.decanter,
              Updater.isNewer(item.version, than: Updater.currentVersion) else { return nil }
        return item
    }

    var d3dmetalUpdate: UpdateFeed.Item? {
        guard case .available(let feed) = state, let item = feed.d3dmetal else { return nil }
        let newD3DMetal = item.version != (d3dmetalInstalled ?? D3DMetalRuntime.importedVersion)
        let newEngine = item.engine.map { $0 != D3DMetalRuntime.installedEngineVersion } ?? false
        return newD3DMetal || newEngine ? item : nil
    }

    /// How often Decanter looks for updates while it's open.
    static let automaticInterval: Duration = .seconds(2 * 60 * 60)
    private var automaticChecks: Task<Void, Never>?
    private var lastAutomaticCheck = Date.distantPast
    /// Updates the window already offered on its own; "Later" isn't asked again for the same ones.
    private var offered: Set<String> = []

    /// Checks now, then every couple of hours and whenever Decanter comes back to the front after
    /// an hour or more, so an update you publish reaches everyone without them asking.
    func startAutomaticChecks() {
        guard automaticChecks == nil else { return }
        // Anything left from an earlier update (a download, an unpacked copy) is no longer needed.
        try? FileManager.default.removeItem(at: Updater.workFolder)
        check(userInitiated: false)
        automaticChecks = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: UpdateCenter.automaticInterval)
                self?.check(userInitiated: false)
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, Date().timeIntervalSince(self.lastAutomaticCheck) > 60 * 60 else { return }
                self.check(userInitiated: false)
            }
        }
    }

    /// Checks the feed. Quietly in the background (opens the window only for something new it
    /// hasn't offered yet), or with the window open when asked from the menu.
    func check(userInitiated: Bool) {
        if !userInitiated { lastAutomaticCheck = Date() }
        if userInitiated { showWindow = true }
        guard state != .checking, work == nil else { return }
        guard let url = Updater.feedURL else {
            state = userInitiated ? .failed("This copy of Decanter doesn't check for updates.") : .idle
            return
        }
        state = .checking
        Task {
            do {
                let feed = try await Updater.fetchFeed(url)
                state = .available(feed)
                if appUpdate == nil && d3dmetalUpdate == nil { state = .upToDate }
                else if !userInitiated {
                    let found = Set([appUpdate.map { "decanter \($0.version)" }, d3dmetalUpdate.map { "d3dmetal \($0.version) \($0.engine ?? "")" }].compactMap { $0 })
                    if !found.isSubset(of: offered) { offered.formUnion(found); showWindow = true }
                }
            } catch {
                state = userInitiated ? .failed(error.localizedDescription) : .idle
            }
        }
    }

    func installApp(_ item: UpdateFeed.Item) {
        run("Downloading Decanter \(item.version)…") { [unowned self] in
            let zip = try await Updater.download(item, named: "Decanter-\(item.version).zip")
            let staged = try await Updater.stageApp(from: zip, expecting: item.version)
            self.showWindow = false
            try await Task.sleep(for: .milliseconds(300))      // let the sheet close
            try Updater.relaunch(into: staged)
        }
    }

    func installD3DMetal(_ item: UpdateFeed.Item, into bottles: BottleLibrary) {
        guard !bottles.bottles.contains(where: { $0.graphics == .d3dmetal && bottles.runningBottles.contains($0.id) }) else {
            state = .failed("Stop the bottles that use D3DMetal, then install the D3DMetal update.")
            return
        }
        run("Downloading D3DMetal \(item.version)…") { [weak self] in
            let zip = try await Updater.download(item, named: "D3DMetal-\(item.version).zip")
            try await D3DMetalRuntime.importSetup(from: zip, log: { _ in })
            try? FileManager.default.removeItem(at: zip)
            self?.d3dmetalInstalled = item.version
            bottles.reload()
        }
    }

    private func run(_ title: String, _ body: @escaping @MainActor () async throws -> Void) {
        guard work == nil else { return }
        work = title
        Task {
            do { try await body() } catch { state = .failed(error.localizedDescription) }
            work = nil
        }
    }
}
