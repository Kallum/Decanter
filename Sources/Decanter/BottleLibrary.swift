import AppKit
import Darwin
import Foundation

/// What a bottle card or detail page shows as its status.
enum BottleStatus: Equatable {
    case working(String)
    case running
    case ready
    case needsAttention(String)

    var label: String {
        switch self {
        case .working(let what): what
        case .running: "Running"
        case .ready: "Ready"
        case .needsAttention: "Needs attention"
        }
    }
}

/// The bottles the UI shows and the work running on them. Everything is re-read from
/// `BottleStore` after each change, so the screen always matches what's on disk.
@MainActor
final class BottleLibrary: ObservableObject {
    @Published private(set) var bottles: [Bottle] = []
    @Published private(set) var damaged: [DamagedBottle] = []
    @Published private(set) var issues: [UUID: [BottleIssue]] = [:]
    /// What each busy bottle is doing.
    @Published private(set) var activity: [UUID: String] = [:]
    /// Bottles with a live wineserver, however their program was opened (Decanter, Finder, the Dock).
    @Published private(set) var runningBottles: Set<UUID> = []
    @Published private(set) var refreshingStorages = false
    @Published private(set) var storageLocations: [BottleStorageLocation] = []
    /// The latest output line from each busy bottle's work.
    @Published private(set) var lastLine: [UUID: String] = [:]
    /// Decanter's own Wine (used by bottles without a custom one), looked up on each reload.
    @Published private(set) var defaultWine: URL?
    @Published var errorMessage: String?
    /// Sheet requests from anywhere in the UI (sidebar menu, cards, detail page).
    @Published var showCreate = false
    @Published var renaming: Bottle?
    /// The bottle whose Graphics was set to D3DMetal before D3DMetal was set up (shows the setup sheet).
    @Published var d3dmetalSetupFor: Bottle?
    /// What D3DMetal's setup is doing right now, if anything.
    @Published private(set) var d3dmetalWork: String?
    /// Bumped after D3DMetal's setup changes, so views re-read D3DMetalRuntime's state.
    @Published private(set) var d3dmetalRevision = 0
    @Published var pendingDelete: Bottle?
    /// An installer dropped on a bottle, waiting for "Install" in the confirmation.
    @Published var pendingInstall: PendingInstall?
    /// An installer chosen on the Install page, waiting for a bottle to be picked.
    @Published var unlistedInstaller: IdentifiedURL?
    /// The Run Command window, while it's open.
    @Published var runCommandRequest: RunCommandRequest?

    private(set) var store: BottleStore
    /// False when a caller (the tests) hands in its own store: that library then uses only that
    /// store, and never reads or saves the user's storage list, scans drives, or sees real bottles.
    private let usesSharedStorage: Bool
    /// One manager per storage folder, so its one-operation-per-bottle lock covers every caller.
    private var managers: [String: BottleManager] = [:]
    /// Generated .app launchers: ~/Applications/Decanter Bottles, or inside a test's own store.
    private var launchersRoot: URL {
        usesSharedStorage ? Paths.appsOut : store.root.appendingPathComponent(".launchers", isDirectory: true)
    }

    func manager(for bottleID: UUID) -> BottleManager {
        let bottleStore = store(for: bottleID)
        let key = bottleStore.root.standardizedFileURL.path
        if let existing = managers[key] { return existing }
        let created = BottleManager(store: bottleStore, appsRoot: launchersRoot)
        managers[key] = created
        return created
    }
    private var storesByBottle: [UUID: BottleStore] = [:]
    private var volumeObservers: [NSObjectProtocol] = []
    private var storageWatchers: [String: DispatchSourceFileSystemObject] = [:]
    /// Steam's library state for each Steam bottle when its games were last checked.
    private var steamSignatures: [UUID: String] = [:]
    /// When Decanter last opened a program in each bottle; shown as running until Wine's server is up.
    private var launchedAt: [UUID: Date] = [:]
    /// Replaces every bottle's Wine (tests use a fake one).
    private let wineOverride: URL?
    /// Replaces installer downloads (tests serve local files).
    private let downloadOverride: (@Sendable (URL, URL) async throws -> Void)?
    /// Downloads DXVK for bottles that switch to it. Tests (which pass their own downloads) never
    /// reach the network: DXVK isn't downloaded there.
    private var dxvkInstaller: @Sendable (@escaping @Sendable (String) -> Void) async throws -> Void {
        if downloadOverride != nil { return { _ in throw DecanterError("DXVK isn't downloaded in tests.") } }
        return { try await Wine.installDXVK(log: $0) }
    }
    /// Gets D3DMetal ready for a new Steam bottle. Tests never touch the real engine.
    private var d3dmetalPreparer: @Sendable (@escaping @Sendable (String) -> Void) async -> Bool {
        if downloadOverride != nil { return { _ in false } }
        return BottleManager.prepareD3DMetal
    }
    /// Receives every log line; AppModel forwards them to the Activity pane.
    var onLog: (String) -> Void = { _ in }
    init(store: BottleStore = .standard, wineOverride: URL? = nil,
         downloadOverride: (@Sendable (URL, URL) async throws -> Void)? = nil) {
        self.store = store
        self.usesSharedStorage = store.root.standardizedFileURL == Paths.bottles.standardizedFileURL
        self.wineOverride = wineOverride
        self.downloadOverride = downloadOverride
        self.storageLocations = []
        self.storageLocations = currentStorageLocations()
        if usesSharedStorage { observeVolumeChanges() }
        reload()
        refreshStorages()
        monitorRunningBottles()
    }

    /// Checks every couple of seconds which bottles have a live wineserver, so a program opened
    /// from its .app in Finder or the Dock shows as running too, and stops showing when it quits.
    private func monitorRunningBottles() {
        Task { @MainActor [weak self] in
            var tick = 0
            while let self {
                self.updateRunningBottles()
                self.syncSteamGamesIfChanged()
                if tick % 3 == 0 { await self.clearLeftoverProcesses() }
                tick += 1
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    /// When each running bottle was first seen with nothing on screen and no launcher running.
    private var idleSince: [UUID: Date] = [:]
    /// How long a bottle may sit with only background processes before Decanter closes them.
    static let idleGrace: TimeInterval = 20

    /// Bottles shouldn't leave Wine running in the background. Stops Wine processes whose bottle no
    /// longer exists, and closes a bottle once nothing in it has shown anything (a window, or a
    /// menu-bar icon like Steam's) for a while, no launcher is still starting something, and
    /// Decanter isn't working in it.
    func clearLeftoverProcesses() async {
        guard downloadOverride == nil else { return }                     // never in tests
        let processes = await Task.detached { WineProcesses.all() }.value
        let known = Set(bottles.map { store(for: $0.id).prefixURL(for: $0.id).standardizedFileURL.path })
        // Processes from a bottle that's gone (deleted, or a folder that moved away).
        let orphans = processes.filter { !known.contains($0.prefix) && !FileManager.default.fileExists(atPath: $0.prefix) }
        if !orphans.isEmpty {
            onLog("Stopped \(orphans.count) leftover Wine process(es) from a bottle that no longer exists.")
            let pids = orphans.map(\.pid)
            await Task.detached { WineProcesses.terminate(pids) }.value
        }

        let showing = await Task.detached { WineProcesses.showingSomething() }.value
        let now = Date()
        for bottle in bottles where runningBottles.contains(bottle.id) {
            let prefix = store(for: bottle.id).prefixURL(for: bottle.id)
            let mine = processes.filter { $0.prefix == prefix.standardizedFileURL.path }.map(\.pid)
            let id = bottle.id
            let launching = await Task.detached { WineProcesses.launcherRunning(forBottle: id) }.value
            let busy = activity[id] != nil || (launchedAt[id].map { now.timeIntervalSince($0) < 60 } ?? false)
            if busy || launching || mine.contains(where: showing.contains) {
                idleSince[id] = nil
                continue
            }
            guard let since = idleSince[id] else { idleSince[id] = now; continue }
            guard now.timeIntervalSince(since) >= Self.idleGrace, let wine = BottleRuntime.wine(for: bottle) else { continue }
            idleSince[id] = nil
            onLog("Closed background programs left running in “\(bottle.displayName)” (nothing was open).")
            let env = BottleRuntime.environment(for: bottle, prefix: prefix)
            await ProcessRunner.run(Wine.wineserver(for: wine), ["-k"], env: env)
        }
    }

    /// Shows games as tiles next to Steam once Steam has installed them (and removes uninstalled ones).
    /// Only reads Steam's small manifest files, and only syncs when one of them changed.
    func syncSteamGamesIfChanged() {
        for bottle in bottles where bottle.state == .ready && activity[bottle.id] == nil {
            guard let steam = bottle.programs.first(where: { $0.isLauncher && $0.recipeID == Catalog.steamRecipeID }) else { continue }
            let prefix = store(for: bottle.id).prefixURL(for: bottle.id)
            let signature = SteamLibrary.signature(prefix: prefix, steamPath: steam.path)
            guard steamSignatures[bottle.id] != signature else { continue }
            steamSignatures[bottle.id] = signature
            let manager = manager(for: bottle.id)
            Task { @MainActor in
                do {
                    if try await manager.syncSteamGames(in: bottle.id) { self.reload() }
                } catch {
                    self.steamSignatures[bottle.id] = nil   // try again on the next check
                }
            }
        }
    }

    func updateRunningBottles() {
        let now = Date()
        var running: Set<UUID> = []
        for bottle in bottles {
            if Wine.serverRunning(prefix: store(for: bottle.id).prefixURL(for: bottle.id)) {
                running.insert(bottle.id)
                if let started = launchedAt[bottle.id], now.timeIntervalSince(started) >= 60 { launchedAt[bottle.id] = nil }
            } else if let started = launchedAt[bottle.id], now.timeIntervalSince(started) < 15 {
                running.insert(bottle.id)
            } else {
                launchedAt[bottle.id] = nil
            }
        }
        if running != runningBottles { runningBottles = running }
    }

    private func currentStorageLocations() -> [BottleStorageLocation] {
        usesSharedStorage
            ? Self.loadStorageLocations(current: store.root)
            : [BottleStorageLocation(rootPath: store.root.path, name: "On My Mac")]
    }

    private func observeVolumeChanges() {
        let center = NSWorkspace.shared.notificationCenter
        let mounted = center.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refreshStorages() }
        }
        let unmounted = center.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
        volumeObservers.append(contentsOf: [mounted, unmounted])
    }

    /// Finds bottle folders users have moved to arbitrary locations on mounted external drives.
    func refreshStorages() {
        guard usesSharedStorage, !refreshingStorages else { return }
        refreshingStorages = true
        Task { @MainActor in
            let found = await Task.detached(priority: .utility) {
                Self.discoverExternalBottleRoots()
            }.value
            var known = Set(storageLocations.map(\.id))
            for location in found where known.insert(location.id).inserted {
                storageLocations.append(location)
            }
            saveStorageLocations()
            reload()
            refreshMovedBottleLaunchers()
            refreshingStorages = false
        }
    }

    private func refreshMovedBottleLaunchers() {
        for bottle in bottles {
            let bottleStore = store(for: bottle.id)
            let prefix = bottleStore.prefixURL(for: bottle.id)
            guard let wine = wineOverride ?? BottleRuntime.wine(for: bottle) else { continue }
            for program in bottle.programs {
                let launcher = BottleLauncher.applicationURL(program: program, bottle: bottle, appsRoot: launchersRoot)
                    .appendingPathComponent("Contents/MacOS/launch")
                let expectedPrefix = "export WINEPREFIX=\(prefix.path.shellQuoted)"
                // Launchers also name this app's spinner, so they're rebuilt when Decanter moves.
                let spinner = Bundle.main.executableURL?.deletingLastPathComponent()
                    .appendingPathComponent("decanter-spinner").path
                // …and when the bottle's Wine changed (a graphics switch to or from D3DMetal or DXMT).
                let expectedWine = "WINE=\(wine.path.shellQuoted)"
                guard let script = try? String(contentsOf: launcher, encoding: .utf8),
                      !script.contains(expectedPrefix) || !script.contains(BottleLauncher.scriptStamp)
                        || !script.contains(expectedWine)
                        || (spinner.map { FileManager.default.isExecutableFile(atPath: $0) && !script.contains($0.shellQuoted) } ?? false)
                else { continue }
                do {
                    _ = try BottleLauncher.build(program: program, bottle: bottle, prefix: prefix, wine: wine,
                                                 appsRoot: launchersRoot)
                    onLog("✓ Updated \(program.name)'s launcher.")
                } catch {
                    onLog("Could not update \(program.name)'s launcher after finding its moved bottle: \(error.localizedDescription)")
                }
            }
        }
    }

    /// Looks for Decanter's own folder (<drive>/Decanter/Bottles, where Add Storage puts bottles) on each
    /// mounted drive. Bottles kept anywhere else are found through the storages the user has added.
    private nonisolated static func discoverExternalBottleRoots() -> [BottleStorageLocation] {
        let fm = FileManager.default
        let volumes = (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: "/Volumes", isDirectory: true),
                                                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                    options: [.skipsHiddenFiles])) ?? []
        return volumes.compactMap { volume -> BottleStorageLocation? in
            // /Volumes also holds a symlink back to the startup disk; that's "On My Mac", not a drive.
            let values = try? volume.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isDirectory == true, values?.isSymbolicLink != true else { return nil }
            let root = volume.appendingPathComponent("Decanter/Bottles", isDirectory: true).standardizedFileURL
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
            return BottleStorageLocation(rootPath: root.path, name: volume.lastPathComponent)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func reload() {
        storageLocations = currentStorageLocations()
        defaultWine = wineOverride ?? Wine.locate()
        var allBottles: [Bottle] = []
        var allDamaged: [DamagedBottle] = []
        var bottleStores: [UUID: BottleStore] = [:]
        var seenBottleIDs = Set<UUID>()
        let scanOrder = storageLocations.sorted { left, right in
            (left.id != BottleStorageLocation.local.id) && (right.id == BottleStorageLocation.local.id)
        }
        for location in scanOrder where location.isAvailable {
            let bottleStore = BottleStore(root: location.root)
            let listing = bottleStore.list()
            for bottle in listing.bottles where seenBottleIDs.insert(bottle.id).inserted {
                allBottles.append(bottle)
                bottleStores[bottle.id] = bottleStore
            }
            allDamaged.append(contentsOf: listing.damaged)
        }
        bottles = allBottles.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        damaged = allDamaged
        storesByBottle = bottleStores
        // Wine can link a bottle's Desktop, Documents, … back to the Mac's own; keep them separate.
        for bottle in allBottles where bottle.state == .ready {
            let prefix = (bottleStores[bottle.id] ?? store).prefixURL(for: bottle.id)
            BottleFolders.isolate(prefix: prefix)
            // Keep Steam's window fix current even when Steam is opened from its Dock or Desktop app.
            if wineOverride == nil, bottle.programs.contains(where: { $0.recipeID == Catalog.steamRecipeID }),
               let wine = BottleRuntime.wine(for: bottle) {
                _ = try? SteamCEFFix.installFiles(prefix: prefix, wine: wine, proxy: SteamCEFFix.bundledProxy)
            }
        }
        let wineInstalled = defaultWine != nil
        issues = Dictionary(uniqueKeysWithValues: allBottles.map { bottle in
            (bottle.id, (bottleStores[bottle.id] ?? store).issues(for: bottle, defaultWineInstalled: wineInstalled))
        })
        syncStorageWatchers()
    }

    /// Watches storage roots so a Finder move is picked up without requiring the user to restart Decanter.
    private func syncStorageWatchers() {
        guard usesSharedStorage else { return }
        let availablePaths = Set(storageLocations.filter(\.isAvailable).map { $0.root.standardizedFileURL.path })
        for path in storageWatchers.keys.filter({ !availablePaths.contains($0) }) {
            storageWatchers.removeValue(forKey: path)?.cancel()
        }
        for path in availablePaths where storageWatchers[path] == nil {
            let descriptor = path.withCString { Darwin.open($0, O_EVTONLY) }
            guard descriptor >= 0 else { continue }
            let watcher = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: descriptor,
                eventMask: [.write, .delete, .rename, .revoke],
                queue: .main
            )
            watcher.setEventHandler { [weak self] in
                Task { @MainActor in self?.refreshStorages() }
            }
            watcher.setCancelHandler { Darwin.close(descriptor) }
            storageWatchers[path] = watcher
            watcher.resume()
        }
    }

    private static func loadStorageLocations(current: URL) -> [BottleStorageLocation] {
        var locations = (try? JSONDecoder().decode([BottleStorageLocation].self,
            from: UserDefaults.standard.data(forKey: "bottleStorageLocations") ?? Data())) ?? []
        locations.insert(.local, at: 0)
        if current.standardizedFileURL != Paths.defaultBottles.standardizedFileURL {
            let name = current.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
            locations.append(BottleStorageLocation(rootPath: current.path, name: name.isEmpty ? "External Drive" : name))
        }
        var seen = Set<String>()
        return locations.filter { seen.insert($0.id).inserted }
    }

    private func saveStorageLocations() {
        guard usesSharedStorage else { return }
        let persistent = storageLocations.filter { $0.id != BottleStorageLocation.local.id }
        if let data = try? JSONEncoder().encode(persistent) {
            UserDefaults.standard.set(data, forKey: "bottleStorageLocations")
        }
    }

    func addStorage(volumeRoot: URL) throws {
        guard volumeRoot.path.hasPrefix("/Volumes/") else { throw DecanterError("Choose a folder on an external drive.") }
        let root = volumeRoot.appendingPathComponent("Decanter/Bottles", isDirectory: true).standardizedFileURL
        guard !storageLocations.contains(where: { $0.id == root.path }) else { return }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        storageLocations.append(BottleStorageLocation(rootPath: root.path, name: volumeRoot.lastPathComponent))
        saveStorageLocations()
        reload()
    }

    func removeStorage(_ location: BottleStorageLocation) throws {
        guard location.id != BottleStorageLocation.local.id else { return }
        let listing = BottleStore(root: location.root).list()
        guard listing.bottles.isEmpty && listing.damaged.isEmpty else {
            throw DecanterError("This storage still contains bottles. Delete those bottles before removing it.")
        }
        storageLocations.removeAll { $0.id == location.id }
        saveStorageLocations()
        reload()
    }

    func store(for bottleID: UUID) -> BottleStore { storesByBottle[bottleID] ?? store }
    func store(for locationID: String) -> BottleStore? {
        guard let location = storageLocations.first(where: { $0.id == locationID }), location.isAvailable else { return nil }
        return BottleStore(root: location.root)
    }

    func bottle(_ id: UUID) -> Bottle? { bottles.first { $0.id == id } }

    var storageURL: URL { store.root }
    var hasAvailableStorage: Bool { storageLocations.contains(where: \.isAvailable) }
    var usingExternalStorage: Bool {
        store.root.standardizedFileURL != Paths.defaultBottles.standardizedFileURL
    }
    var storageAvailable: Bool {
        guard usingExternalStorage else { return true }
        guard store.root.path.hasPrefix("/Volumes/") else {
            return FileManager.default.fileExists(atPath: store.root.path)
        }
        let parts = store.root.path.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return false }
        return FileManager.default.fileExists(atPath: "/\(parts[0])/\(parts[1])")
    }

    func status(of bottle: Bottle) -> BottleStatus {
        if let working = activity[bottle.id] { return .working(working) }
        if runningBottles.contains(bottle.id) { return .running }
        if let issue = issues[bottle.id]?.first { return .needsAttention(issue.message) }
        return .ready
    }

    @discardableResult
    func delete(_ id: UUID) -> Task<Void, Never> {
        // Programs are still using the bottle's files; deleting under them could lose their data.
        guard !runningBottles.contains(id) else {
            errorMessage = "Stop “\(bottle(id)?.displayName ?? "this bottle")” before deleting it."
            return Task {}
        }
        let wine = wineOverride
        let appsDirectory = launchersRoot.appendingPathComponent(id.uuidString, isDirectory: true)
        let logsDirectory = Paths.logs
        let bottleLogPrefix = "bottle-\(id.uuidString)"
        let task = perform(id, "Deleting…") { manager, log in
            try await manager.deleteBottle(id, wine: wine, log: log)
            try? FileManager.default.removeItem(at: appsDirectory)
            if let files = try? FileManager.default.contentsOfDirectory(at: logsDirectory, includingPropertiesForKeys: nil) {
                for file in files where file.lastPathComponent == "\(bottleLogPrefix).log"
                    || file.lastPathComponent.hasPrefix("\(bottleLogPrefix)-") {
                    try? FileManager.default.removeItem(at: file)
                }
            }
            log("Removed the bottle's generated launchers and logs.")
        }
        return Task { @MainActor in
            await task.value
            launchedAt[id] = nil
            runningBottles.remove(id)
            reload()
        }
    }

    /// "Wine 11.18" or the custom build's version or file name.
    func wineDescription(for bottle: Bottle) -> String {
        if let custom = bottle.customWinePath {
            let url = URL(fileURLWithPath: custom)
            return Wine.version(of: url).map { "Wine \($0) (custom)" } ?? "Custom: \(url.lastPathComponent)"
        }
        if bottle.graphics == .dxmt {
            guard DXMTRuntime.isReady else { return "DXMT not set up" }
            return D3DMetalRuntime.engineWineVersion.map { "Wine \($0) (DXMT \(DXMTRuntime.version))" } ?? "DXMT \(DXMTRuntime.version)"
        }
        if bottle.graphics == .d3dmetal {
            guard D3DMetalRuntime.isEngineInstalled else { return "D3DMetal engine not installed" }
            return D3DMetalRuntime.engineWineVersion.map { "Wine \($0) (D3DMetal engine)" } ?? "D3DMetal engine"
        }
        guard let wine = defaultWine else { return "Not installed" }
        return Wine.version(of: wine).map { "Wine \($0)" } ?? "Wine"
    }

    // MARK: Changes

    /// Validates and records the bottle right away (so name errors reach the caller), then sets up
    /// its prefix in the background. The returned task finishes when setup does.
    @discardableResult
    func create(name: String, windowsVersion: WindowsVersion, customWinePath: String? = nil,
                storageID: String? = nil) throws -> (Bottle, Task<Void, Never>) {
        guard let targetStore = store(for: storageID ?? storageLocations[0].id) else {
            throw DecanterError("That storage location isn't available. Reconnect the drive or choose another storage.")
        }
        let bottle = try targetStore.create(name: name, windowsVersion: windowsVersion, customWinePath: customWinePath)
        storesByBottle[bottle.id] = targetStore
        onLog("▶︎ Created bottle “\(bottle.displayName)”")
        reload()
        return (bottle, setUp(bottle.id))
    }

    /// Sets up (or finishes setting up) a bottle's prefix.
    @discardableResult
    func setUp(_ id: UUID) -> Task<Void, Never> {
        let wine = wineOverride
        return perform(id, "Setting up…") { manager, log in
            _ = try await manager.setUp(id, wine: wine, log: log)
        }
    }

    /// Renaming only changes metadata, so it's allowed even while the bottle is busy.
    func rename(_ id: UUID, to name: String) throws {
        try store(for: id).rename(id, to: name)
        reload()
    }

    func placeProgram(_ programID: UUID, at position: BottleProgramPosition, in bottleID: UUID) {
        do {
            let bottleStore = store(for: bottleID)
            var bottle = try bottleStore.load(bottleID)
            guard let index = bottle.programs.firstIndex(where: { $0.id == programID }) else { return }
            bottle.programs[index].desktopPosition = position
            _ = try bottleStore.update(bottle)
            reload()
        } catch {
            errorMessage = "Couldn't save the app position: \(error.localizedDescription)"
        }
    }

    /// Bottles created from a recipe, e.g. every Steam bottle.
    func bottles(for recipe: InstallerRecipe) -> [Bottle] {
        bottles.filter { $0.kind == .launcher(recipeID: recipe.id) }
    }

    /// "Steam", or "Steam 2" if that name is taken.
    func uniqueName(_ base: String, in bottleStore: BottleStore) -> String {
        let taken = Set(bottleStore.list().bottles.map { $0.displayName.lowercased() })
        if !taken.contains(base.lowercased()) { return base }
        return (2...).lazy.map { "\(base) \($0)" }.first { !taken.contains($0.lowercased()) }!
    }

    /// Creates a new launcher bottle, sets it up and installs the launcher into it. The bottle is
    /// recorded first, so a failed install leaves it in place with a Retry option.
    @discardableResult
    func install(_ recipe: InstallerRecipe, storageID: String? = nil) throws -> (Bottle, Task<Void, Never>) {
        guard let targetStore = store(for: storageID ?? storageLocations[0].id) else {
            throw DecanterError("That storage location isn't available. Reconnect the drive or choose another storage.")
        }
        guard recipe.support.canInstall, let plan = recipe.install else { throw BottleError.notInstallable(recipe.name) }
        let bottle = try targetStore.create(name: uniqueName(plan.bottleName, in: targetStore), windowsVersion: plan.windowsVersion,
                                      kind: .launcher(recipeID: recipe.id))
        storesByBottle[bottle.id] = targetStore
        onLog("▶︎ Created bottle “\(bottle.displayName)” for \(recipe.name)")
        reload()
        let wine = wineOverride, download = downloadOverride ?? { try await Net.download($0, to: $1) }
        let installDXVK = dxvkInstaller, prepareD3DMetal = d3dmetalPreparer
        let task = perform(bottle.id, "Installing \(recipe.name)…") { manager, log in
            _ = try await manager.setUp(bottle.id, wine: wine, log: log)
            _ = try await manager.installLauncher(recipe, into: bottle.id, wine: wine, download: download,
                                                  installDXVK: installDXVK, prepareD3DMetal: prepareD3DMetal, log: log)
        }
        return (bottle, task)
    }

    /// Installs (or repairs) a recipe's launcher in an existing bottle, finishing its setup first if needed.
    @discardableResult
    func reinstall(_ recipe: InstallerRecipe, into id: UUID) -> Task<Void, Never> {
        let wine = wineOverride, download = downloadOverride ?? { try await Net.download($0, to: $1) }
        let installDXVK = dxvkInstaller, prepareD3DMetal = d3dmetalPreparer
        let needsSetup = bottle(id)?.state != .ready
        return perform(id, "Installing \(recipe.name)…") { manager, log in
            if needsSetup { _ = try await manager.setUp(id, wine: wine, log: log) }
            _ = try await manager.installLauncher(recipe, into: id, wine: wine, download: download,
                                                  installDXVK: installDXVK, prepareD3DMetal: prepareD3DMetal, log: log)
        }
    }

    /// Starts a program in its bottle. Wine presents the program's windows on the macOS desktop.
    func launch(_ program: BottleProgram, in bottle: Bottle) {
        let wine = wineOverride, manager = manager(for: bottle.id)
        let logLine = onLog
        Task {
            do {
                let app = try await manager.launch(program.id, in: bottle.id, wine: wine, log: { message in
                    Task { @MainActor in logLine(message) }
                })
                onLog("▶︎ Started \(program.name) in “\(bottle.displayName)”")
                NSWorkspace.shared.openApplication(at: app, configuration: .init()) { _, error in
                    Task { @MainActor in
                        if let error {
                            self.errorMessage = "\(program.name): \(error.localizedDescription)"
                            return
                        }
                        self.launchedAt[bottle.id] = Date()
                        self.runningBottles.insert(bottle.id)
                    }
                }
            } catch {
                errorMessage = "\(program.name): \(error.localizedDescription)"
            }
        }
    }

    // MARK: Run Command

    /// Runs whatever was typed in the Run Command window in a bottle, without waiting for it.
    func runCommand(_ command: String, in id: UUID, environment extra: [String: String],
                    logging: Bool, channels: String) throws {
        guard let bottle = bottle(id) else { throw DecanterError("That bottle isn't available.") }
        guard bottle.state == .ready else { throw BottleError.setupIncomplete }
        let words = RunCommand.split(command)
        guard !words.isEmpty else { throw DecanterError("Type a command to run, or choose a program with Browse….") }
        guard let wine = wineOverride ?? BottleRuntime.wine(for: bottle) else {
            throw DecanterError("Wine isn't installed yet. Install it from the Install page.")
        }
        let prefix = store(for: id).prefixURL(for: id)
        var environment = BottleRuntime.environment(for: bottle, prefix: prefix)
        environment.merge(extra) { _, typed in typed }
        environment["WINEDEBUG"] = RunCommand.wineDebug(logging: logging, channels: channels)

        let process = Process()
        process.executableURL = wine
        process.arguments = RunCommand.wineArguments(for: words)
        process.environment = environment
        if let folder = RunCommand.workingDirectory(for: words) { process.currentDirectoryURL = folder }
        var logNote = ""
        if logging {
            Paths.ensure(Paths.logs)
            let file = RunCommand.logFile(for: id)
            FileManager.default.createFile(atPath: file.path,
                                           contents: Data("=== \(Date()) · \(command)\nWINEDEBUG=\(environment["WINEDEBUG"] ?? "")\n".utf8))
            let handle = try FileHandle(forWritingTo: file)
            handle.seekToEndOfFile()
            process.standardOutput = handle
            process.standardError = handle
            logNote = " Log: \(file.path)"
        } else {
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
        }
        try process.run()
        launchedAt[id] = Date()
        runningBottles.insert(id)
        onLog("▶︎ Ran \(command) in “\(bottle.displayName)”.\(logNote)")
    }

    /// Adds a typed command to a bottle as a tile (and a Mac app), if it names a program in the bottle.
    @discardableResult
    func saveCommandAsLauncher(_ command: String, in id: UUID) throws -> BottleProgram {
        guard let bottle = bottle(id) else { throw DecanterError("That bottle isn't available.") }
        let bottleStore = store(for: id)
        let prefix = bottleStore.prefixURL(for: id)
        guard let program = RunCommand.program(for: RunCommand.split(command), prefix: prefix) else {
            throw DecanterError("Only a Windows program (.exe) inside “\(bottle.displayName)” can be saved as a launcher. Use Browse… to pick one from its C: drive.")
        }
        guard let file = program.executableURL(prefix: prefix), FileManager.default.fileExists(atPath: file.path) else {
            throw DecanterError("“\(program.path)” isn't in “\(bottle.displayName)”'s C: drive.")
        }
        var latest = try bottleStore.load(id)
        guard !latest.programs.contains(where: { $0.path.lowercased() == program.path.lowercased() && $0.arguments == program.arguments }) else {
            throw DecanterError("“\(bottle.displayName)” already has a launcher for this command.")
        }
        latest.programs.append(program)
        let saved = try bottleStore.update(latest)
        if let wine = wineOverride ?? BottleRuntime.wine(for: saved) {
            _ = try? BottleLauncher.build(program: program, bottle: saved, prefix: prefix, wine: wine, appsRoot: launchersRoot)
        }
        onLog("✓ Added \(program.name) to “\(saved.displayName)”.")
        reload()
        return program
    }

    /// Stops all Windows programs and Wine helpers in this bottle.
    @discardableResult
    func stop(_ id: UUID) -> Task<Void, Never> {
        let wine = wineOverride
        launchedAt[id] = nil
        BottleLauncher.stopSpinner()
        return perform(id, "Stopping…") { manager, log in
            try await manager.stopAllProcesses(in: id, wine: wine, log: log)
        }
    }

    /// Downloads and installs the D3DMetal engine (CrossOver-patched Wine).
    func installD3DMetalEngine() {
        runD3DMetalSetup("Downloading the D3DMetal engine…") { log in try await D3DMetalRuntime.installEngine(log: log) }
    }

    /// Imports D3DMetal from the user's Game Porting Toolkit download.
    func importD3DMetal(from source: URL) {
        runD3DMetalSetup("Importing D3DMetal…") { log in try await D3DMetalRuntime.importD3DMetal(from: source, log: log) }
    }

    /// One click: installs the built-in D3DMetal, downloads the engine if needed, then switches the bottle.
    func setUpD3DMetal(for id: UUID) {
        runD3DMetalSetup("Setting up D3DMetal…", then: { [weak self] in
            guard let self, D3DMetalRuntime.isReady else { return }
            self.d3dmetalSetupFor = nil
            self.setGraphics(.d3dmetal, for: id)
        }) { log in try await D3DMetalRuntime.setUp(log: log) }
    }

    /// After a Decanter update that carries a different built-in D3DMetal, installs it (only when
    /// D3DMetal was already set up, and never under a running D3DMetal bottle).
    func installBuiltInD3DMetalIfNewer() {
        guard D3DMetalRuntime.isEngineInstalled,
              !bottles.contains(where: { $0.graphics == .d3dmetal && runningBottles.contains($0.id) }) else { return }
        if (try? D3DMetalRuntime.patchProfileName()) == true {
            onLog("The D3DMetal engine now uses your Mac user name for Windows (not “crossover”).")
            reload()                                      // bottles drop their old crossover link
        }
        guard D3DMetalRuntime.isImported, D3DMetalRuntime.bundled != nil else { return }
        do {
            if try D3DMetalRuntime.installBundled() {
                onLog("Installed the D3DMetal \(D3DMetalRuntime.bundledVersion ?? "") built into this Decanter.")
                d3dmetalRevision += 1
            }
        } catch {
            onLog("Couldn't install the built-in D3DMetal: \(error.localizedDescription)")
        }
    }

    /// Saves the engine and D3DMetal as a zip to give to a friend (no bottles or accounts).
    func exportD3DMetalSetup(to zip: URL) {
        runD3DMetalSetup("Exporting the D3DMetal setup…") { log in try await D3DMetalRuntime.exportSetup(to: zip, log: log) }
    }

    /// Imports a setup another Decanter exported, in place of both setup steps.
    func importD3DMetalSetup(from zip: URL) {
        let busy = bottles.contains { $0.graphics == .d3dmetal && runningBottles.contains($0.id) }
        guard !busy else {
            errorMessage = "Stop the bottles that use D3DMetal before importing a setup."
            return
        }
        runD3DMetalSetup("Importing the D3DMetal setup…") { log in try await D3DMetalRuntime.importSetup(from: zip, log: log) }
    }

    private func runD3DMetalSetup(_ title: String, then done: @escaping @MainActor () -> Void = {}, _ work: @escaping @Sendable (@escaping @Sendable (String) -> Void) async throws -> Void) {
        guard d3dmetalWork == nil else { return }
        d3dmetalWork = title
        let logLine = onLog
        Task { @MainActor in
            var succeeded = false
            do {
                try await work { message in Task { @MainActor in logLine(message) } }
                succeeded = true
            } catch {
                errorMessage = error.localizedDescription
            }
            d3dmetalWork = nil
            d3dmetalRevision += 1
            reload()
            if succeeded { done() }
        }
    }

    @discardableResult
    func setGraphics(_ graphics: Graphics, for id: UUID) -> Task<Void, Never> {
        let wine = wineOverride
        return perform(id, "Switching to \(graphics.shortLabel)…") { manager, log in
            let saved = try await manager.setGraphics(graphics, for: id, wine: wine, log: log)
            // The launchers name the bottle's Wine, which can change with graphics (D3DMetal, DXMT).
            await MainActor.run { self.rebuildLaunchers(for: saved, wine: wine) }
        }
    }

    @discardableResult
    func setRetinaMode(_ enabled: Bool, for id: UUID) -> Task<Void, Never> {
        let wine = wineOverride
        return perform(id, enabled ? "Turning Retina mode on…" : "Turning Retina mode off…") { manager, log in
            _ = try await manager.setRetinaMode(enabled, for: id, wine: wine, log: log)
            log(enabled ? "✓ Retina mode on. Programs started from now on draw at full resolution."
                        : "✓ Retina mode off.")
        }
    }

    @discardableResult
    func setWindowsVersion(_ version: WindowsVersion, for id: UUID) -> Task<Void, Never> {
        let wine = wineOverride
        return perform(id, "Switching to \(version.label)…") { manager, log in
            _ = try await manager.setWindowsVersion(version, for: id, wine: wine, log: log)
        }
    }

    @discardableResult
    // MARK: Your own applications

    /// Checks a dropped file and asks for confirmation before installing it into the bottle.
    func requestInstall(_ installer: URL, into id: UUID) {
        guard ApplicationInstaller.kind(of: installer) != nil else {
            errorMessage = "“\(installer.lastPathComponent)” isn't a Windows installer. Drop an .exe or .msi file."
            return
        }
        guard bottle(id)?.state == .ready else {
            errorMessage = BottleError.setupIncomplete.localizedDescription
            return
        }
        pendingInstall = PendingInstall(installer: installer, bottleID: id)
    }

    /// Runs a Windows installer (.exe or .msi) in a bottle and adds tiles for what it installed.
    @discardableResult
    func installApplication(_ installer: URL, into id: UUID) -> Task<Void, Never> {
        let wine = wineOverride
        return perform(id, "Installing \(installer.deletingPathExtension().lastPathComponent)…") { manager, log in
            try await manager.installApplication(installer, into: id, wine: wine, log: log)
        }
    }

    /// Makes a new bottle for an installer, sets it up, then runs the installer in it.
    func installApplicationInNewBottle(_ installer: URL, name: String, windowsVersion: WindowsVersion,
                                       storageID: String? = nil) throws -> (Bottle, Task<Void, Never>) {
        guard ApplicationInstaller.kind(of: installer) != nil else {
            throw DecanterError("“\(installer.lastPathComponent)” isn't a Windows installer (.exe or .msi).")
        }
        guard let targetStore = store(for: storageID ?? storageLocations[0].id) else {
            throw DecanterError("That storage location isn't available. Reconnect the drive or choose another storage.")
        }
        let bottle = try targetStore.create(name: name, windowsVersion: windowsVersion)
        storesByBottle[bottle.id] = targetStore
        onLog("▶︎ Created bottle “\(bottle.displayName)” for \(installer.lastPathComponent)")
        reload()
        let wine = wineOverride
        let task = perform(bottle.id, "Installing \(installer.deletingPathExtension().lastPathComponent)…") { manager, log in
            _ = try await manager.setUp(bottle.id, wine: wine, log: log)
            try await manager.installApplication(installer, into: bottle.id, wine: wine, log: log)
        }
        return (bottle, task)
    }

    /// Caps games' frame rate in a bottle. Launchers carry the bottle's settings, so they're rebuilt
    /// (games started from the Dock or desktop get the new limit too).
    func setFrameRateLimit(_ limit: FrameRateLimit, for id: UUID) {
        changeLaunchSettings(of: id, note: "frame rate limit \(limit.label). Applies to games started from now on.") {
            $0.frameRateLimit = limit
        }
    }

    func setMetalHUD(_ on: Bool, for id: UUID) {
        changeLaunchSettings(of: id, note: "Metal HUD \(on ? "on" : "off"). Applies to programs started from now on.") {
            $0.metalHUD = on
        }
    }

    func setMSync(_ on: Bool, for id: UUID) {
        changeLaunchSettings(of: id, note: "MSync \(on ? "on" : "off"). Applies to programs started from now on.") {
            $0.msync = on
        }
    }

    func setDLSS(_ on: Bool, for id: UUID) {
        guard let saved = changeLaunchSettings(of: id, note: "DLSS \(on ? "on" : "off"). Turn DLSS on in a game's own settings; applies to games started from now on.", {
            $0.dlss = on
        }), on, let wine = wineOverride ?? BottleRuntime.wine(for: saved) else { return }
        // Games find NVIDIA's DLSS through this key, as on a Windows PC with an NVIDIA driver.
        let prefix = store(for: id).prefixURL(for: id)
        Task.detached {
            _ = await Wine.run(wine, ["reg", "add", #"HKLM\SOFTWARE\NVIDIA Corporation\Global\NGXCore"#, "/v", "FullPath",
                                      "/t", "REG_SZ", "/d", #"C:\Windows\System32"#, "/f"], prefix: prefix, log: { _ in })
        }
    }

    /// Rebuilds a bottle's launchers (only those that changed) so they start programs as the bottle now says.
    func rebuildLaunchers(for bottle: Bottle, wine override: URL?) {
        guard let wine = override ?? BottleRuntime.wine(for: bottle) else { return }
        let prefix = store(for: bottle.id).prefixURL(for: bottle.id)
        for program in bottle.programs {
            _ = try? BottleLauncher.build(program: program, bottle: bottle, prefix: prefix, wine: wine, appsRoot: launchersRoot)
        }
    }

    /// Saves a change to how a bottle's programs start, and rebuilds its launchers to match.
    @discardableResult
    private func changeLaunchSettings(of id: UUID, note: String, _ change: (inout Bottle) -> Void) -> Bottle? {
        do {
            let bottleStore = store(for: id)
            var bottle = try bottleStore.load(id)
            change(&bottle)
            let saved = try bottleStore.update(bottle)
            rebuildLaunchers(for: saved, wine: wineOverride)
            onLog("“\(saved.displayName)”: \(note)")
            reload()
            return saved
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    /// Bottle whose Install Dependencies sheet is open.
    @Published var dependenciesFor: Bottle?

    @discardableResult
    func installDependencies(_ dependencies: [Dependency], into id: UUID) -> Task<Void, Never> {
        let wine = wineOverride
        return perform(id, "Installing dependencies…") { manager, log in
            try await manager.installDependencies(dependencies, into: id, wine: wine, log: log)
        }
    }

    func open(_ tool: BottleManager.Tool, in id: UUID) -> Task<Void, Never> {
        let wine = wineOverride
        return perform(id, "\(tool.label) open") { manager, log in
            try await manager.runTool(tool, in: id, wine: wine, log: log)
        }
    }

    private func perform(_ id: UUID, _ title: String,
                         _ work: @escaping @Sendable (BottleManager, @escaping @Sendable (String) -> Void) async throws -> Void) -> Task<Void, Never> {
        guard activity[id] == nil else {
            errorMessage = BottleError.busy.localizedDescription
            return Task {}
        }
        activity[id] = title
        let name = bottle(id)?.displayName ?? "bottle"
        onLog("▶︎ \(name): \(title)")
        let log: @Sendable (String) -> Void = { [weak self] line in
            Task { @MainActor in
                self?.lastLine[id] = line
                self?.onLog(line)
            }
        }
        let manager = manager(for: id)
        return Task {
            do {
                try await work(manager, log)
            } catch {
                errorMessage = "\(name): \(error.localizedDescription)"
                onLog("✖︎ \(name): \(error.localizedDescription)")
            }
            activity[id] = nil
            lastLine[id] = nil
            reload()
        }
    }
}

struct PendingInstall: Identifiable {
    let id = UUID()
    let installer: URL
    let bottleID: UUID
}

/// Opens the Run Command window, on a bottle if one is chosen.
struct RunCommandRequest: Identifiable {
    let id = UUID()
    var bottleID: UUID?
}

struct IdentifiedURL: Identifiable {
    let id = UUID()
    let url: URL
}
