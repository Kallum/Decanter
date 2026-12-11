import Foundation

extension WindowsVersion {
    /// Reads the version `winecfg -v` (no value) prints, e.g. "win10".
    static func parseWinecfgOutput(_ output: String) -> WindowsVersion? {
        output.split(whereSeparator: \.isNewline)
            .lazy.compactMap { WindowsVersion(rawValue: $0.trimmingCharacters(in: .whitespaces).lowercased()) }
            .first
    }
}

/// Something about a bottle the user should know about before using it.
enum BottleIssue: Equatable, Sendable {
    /// Prefix setup never finished (interrupted or failed). It can be retried.
    case setupIncomplete
    /// Metadata says ready, but the prefix's registry files are gone.
    case prefixMissing
    /// The bottle's custom wine binary isn't there any more.
    case wineMissing(String)
    /// No Wine is installed for Decanter to use.
    case noWine
    /// A launcher bottle whose launcher isn't installed (install failed or files were removed).
    case launcherMissing(String)
    /// The bottle uses D3DMetal, but its engine or D3DMetal itself isn't set up.
    case d3dmetalMissing
    /// The bottle uses DXMT, but DXMT isn't set up (or needs rebuilding after a D3DMetal engine update).
    case dxmtMissing

    var message: String {
        switch self {
        case .setupIncomplete: "Setting up this bottle didn't finish."
        case .prefixMissing: "This bottle's Windows files are missing."
        case .wineMissing(let path): "This bottle's Wine (\(path)) can't be found."
        case .noWine: "Wine isn't installed. Open Install to set up Wine."
        case .launcherMissing(let name): "\(name) isn't installed in this bottle."
        case .d3dmetalMissing: "D3DMetal isn't set up. Choose D3DMetal in Graphics to set it up, or pick another option."
        case .dxmtMissing: "DXMT isn't set up. Choose DXMT in Graphics again to set it up, or pick another option."
        }
    }
}

/// How a bottle's settings turn into a Wine process environment.
enum BottleRuntime {
    /// Variables a bottle's custom environment may not set, because Decanter manages them.
    static let reservedVariables: Set<String> = ["WINEPREFIX", "WINEDLLOVERRIDES"]
    static let overrideModes: Set<String> = ["n", "b", "n,b", "b,n", ""]

    /// The wine binary a bottle runs with: its own custom build, the D3DMetal engine for D3DMetal
    /// bottles, or Decanter's Wine.
    static func wine(for bottle: Bottle) -> URL? {
        if let custom = bottle.customWinePath {
            return FileManager.default.isExecutableFile(atPath: custom) ? URL(fileURLWithPath: custom) : nil
        }
        if bottle.graphics == .d3dmetal { return D3DMetalRuntime.isReady ? D3DMetalRuntime.wine : nil }
        if bottle.graphics == .dxmt { return DXMTRuntime.isReady ? DXMTRuntime.wine : nil }
        return Wine.locate()
    }

    /// `WINEDLLOVERRIDES` syntax: "d3d11=n,b;dxgi=n,b". Sorted so the value is stable.
    static func dllOverridesValue(_ overrides: [String: String]) -> String? {
        guard !overrides.isEmpty else { return nil }
        return overrides.keys.sorted().map { "\($0)=\(overrides[$0]!)" }.joined(separator: ";")
    }

    /// Full environment for a program started in `bottle`, whose prefix is at `prefix`.
    static func environment(for bottle: Bottle, prefix: URL) -> [String: String] {
        var env = Wine.environment(prefix: prefix)
        if bottle.frameRateLimit != .off, bottle.graphics.supportsFrameRateLimit {
            env["D3DM_MAX_FPS"] = String(bottle.frameRateLimit.rawValue)        // D3DMetal
            env["DXVK_FRAME_RATE"] = String(bottle.frameRateLimit.rawValue)     // DXVK
        }
        if !bottle.msync {
            env["WINEMSYNC"] = "0"
            env["WINEESYNC"] = "0"
        }
        if bottle.metalHUD { env["MTL_HUD_ENABLED"] = "1" }
        var overrides = bottle.dllOverrides
        if bottle.graphics.supportsDLSS {
            // D3DMetal's DLSS bridge (nvngx.dll) answers games only with DLSS on; otherwise it's switched
            // off, so games don't find DLSS and don't try to use it.
            if bottle.dlss {
                env[bottle.graphics == .dxmt ? "DXMT_ENABLE_NVEXT" : "D3DM_ENABLE_METALFX"] = "1"
                overrides["nvngx"] = overrides["nvngx"] ?? "b"
            } else {
                overrides["nvngx"] = overrides["nvngx"] ?? ""
            }
        }
        for (key, value) in bottle.environment where !reservedVariables.contains(key) { env[key] = value }
        if let value = dllOverridesValue(overrides) { env["WINEDLLOVERRIDES"] = value }
        return env
    }

    /// Rejects settings that would be ignored or would break the environment.
    static func validate(_ bottle: Bottle) throws {
        for key in bottle.environment.keys {
            guard key.range(of: #"^[A-Za-z_][A-Za-z0-9_]*$"#, options: .regularExpression) != nil else {
                throw BottleError.invalidSetting("“\(key)” isn't a valid environment variable name.")
            }
            guard !reservedVariables.contains(key) else {
                throw BottleError.invalidSetting("\(key) is managed by Decanter and can't be set here.")
            }
        }
        if bottle.environment.values.contains(where: { $0.contains("\0") }) {
            throw BottleError.invalidSetting("Environment values can't contain NUL characters.")
        }
        for (dll, mode) in bottle.dllOverrides {
            guard dll.range(of: #"^[A-Za-z0-9_.\-]+$"#, options: .regularExpression) != nil else {
                throw BottleError.invalidSetting("“\(dll)” isn't a valid DLL name.")
            }
            guard overrideModes.contains(mode) else {
                throw BottleError.invalidSetting("“\(mode)” isn't a valid override for \(dll). Use n, b, n,b, b,n or empty (disabled).")
            }
        }
    }
}

extension BottleStore {
    /// Problems that stop the bottle from being used as-is. Empty means it's usable.
    /// `defaultWineInstalled` lets callers checking many bottles look up Decanter's Wine once.
    func issues(for bottle: Bottle, defaultWineInstalled: Bool? = nil) -> [BottleIssue] {
        var issues: [BottleIssue] = []
        switch bottle.state {
        case .creating: issues.append(.setupIncomplete)
        case .ready: if !Wine.prefixReady(at: prefixURL(for: bottle.id)) { issues.append(.prefixMissing) }
        }
        if let custom = bottle.customWinePath {
            if !FileManager.default.isExecutableFile(atPath: custom) { issues.append(.wineMissing(custom)) }
        } else if bottle.graphics == .d3dmetal {
            if !D3DMetalRuntime.isReady { issues.append(.d3dmetalMissing) }
        } else if bottle.graphics == .dxmt {
            if !DXMTRuntime.isReady { issues.append(.dxmtMissing) }
        } else if !(defaultWineInstalled ?? (Wine.locate() != nil)) {
            issues.append(.noWine)
        }
        if case .launcher(let recipeID) = bottle.kind, bottle.state == .ready {
            let prefix = prefixURL(for: bottle.id)
            let installed = bottle.programs.contains { p in
                p.isLauncher && p.executableURL(prefix: prefix).map { FileManager.default.fileExists(atPath: $0.path) } == true
            }
            if !installed { issues.append(.launcherMissing(Catalog.recipe(recipeID)?.name ?? "The launcher")) }
        }
        return issues
    }
}

/// Creates and configures bottles' Wine prefixes. Only one operation runs on a bottle at a time;
/// different bottles can be worked on in parallel (each prefix has its own wineserver).
actor BottleManager {
    let store: BottleStore
    private var busy: Set<UUID> = []

    /// Where generated .app launchers go (tests use a temporary folder).
    let appsRoot: URL

    init(store: BottleStore = .standard, appsRoot: URL = Paths.appsOut) {
        self.store = store
        self.appsRoot = appsRoot
    }

    func isBusy(_ id: UUID) -> Bool { busy.contains(id) }

    /// Runs `body` with exclusive use of a bottle, or throws `.busy` if something else is using it.
    func exclusive<T: Sendable>(_ id: UUID, _ body: @Sendable () async throws -> T) async throws -> T {
        guard busy.insert(id).inserted else { throw BottleError.busy }
        defer { busy.remove(id) }
        return try await body()
    }

    /// Creates a bottle and sets up its prefix. If setup fails the bottle stays (state `creating`)
    /// so the user can retry with `setUp` or delete it; nothing is removed automatically.
    func create(name: String, windowsVersion: WindowsVersion = .default, kind: BottleKind = .general,
                wine: URL? = nil, log: @escaping @Sendable (String) -> Void) async throws -> Bottle {
        let bottle = try store.create(name: name, windowsVersion: windowsVersion, kind: kind)
        return try await setUp(bottle.id, wine: wine, log: log)
    }

    /// Initializes (or finishes initializing) a bottle's prefix, applies its Windows version and
    /// marks it ready. Safe to run again on a bottle whose setup was interrupted.
    /// `wine` overrides the bottle's own Wine (used by tests).
    func setUp(_ id: UUID, wine: URL? = nil, log: @escaping @Sendable (String) -> Void) async throws -> Bottle {
        let store = store
        return try await exclusive(id) {
            let bottle = try store.load(id)
            let wine = try wine ?? Self.requireWine(for: bottle)
            let prefix = store.prefixURL(for: id)
            log("Setting up bottle “\(bottle.displayName)”…")
            try await Wine.initPrefix(wine, prefix: prefix, log: log)
            BottleFolders.isolate(prefix: prefix)
            try await Self.applyWindowsVersion(bottle.windowsVersion, wine: wine, prefix: prefix, log: log)
            // Reload so a rename made while Wine was working isn't overwritten.
            var latest = try store.load(id)
            latest.state = .ready
            let saved = try store.update(latest)
            log("Bottle “\(saved.displayName)” is ready (\(saved.windowsVersion.label)).")
            return saved
        }
    }

    /// Changes the Windows version Wine reports in a ready bottle. Metadata changes only if Wine accepted it.
    func setWindowsVersion(_ version: WindowsVersion, for id: UUID, wine: URL? = nil,
                           log: @escaping @Sendable (String) -> Void) async throws -> Bottle {
        let store = store
        return try await exclusive(id) {
            let bottle = try store.load(id)
            guard bottle.state == .ready else { throw BottleError.setupIncomplete }
            let wine = try wine ?? Self.requireWine(for: bottle)
            try await Self.applyWindowsVersion(version, wine: wine, prefix: store.prefixURL(for: id), log: log)
            var latest = try store.load(id)
            latest.windowsVersion = version
            return try store.update(latest)
        }
    }

    /// Turns Retina mode on or off for a ready bottle. Programs pick it up the next time they start.
    func setRetinaMode(_ enabled: Bool, for id: UUID, wine: URL? = nil,
                       log: @escaping @Sendable (String) -> Void) async throws -> Bottle {
        let store = store
        return try await exclusive(id) {
            let bottle = try store.load(id)
            guard bottle.state == .ready else { throw BottleError.setupIncomplete }
            let wine = try wine ?? Self.requireWine(for: bottle)
            log(enabled ? "Turning Retina mode on…" : "Turning Retina mode off…")
            guard await Wine.setRetina(wine, prefix: store.prefixURL(for: id), enabled: enabled, log: log) else {
                throw BottleError.wineFailed("Wine couldn't change Retina mode.")
            }
            var latest = try store.load(id)
            latest.retinaMode = enabled
            return try store.update(latest)
        }
    }

    /// Switches a ready bottle's graphics backend (DXVK is downloaded the first time it's chosen).
    func setGraphics(_ graphics: Graphics, for id: UUID, wine: URL? = nil,
                     log: @escaping @Sendable (String) -> Void) async throws -> Bottle {
        let store = store
        return try await exclusive(id) {
            let bottle = try store.load(id)
            guard bottle.state == .ready else { throw BottleError.setupIncomplete }
            var target = bottle
            target.graphics = graphics
            // D3DMetal runs in its own Wine (D3DMetalRuntime), so the switch can change Wine builds.
            let oldWine = wine ?? BottleRuntime.wine(for: bottle)
            if graphics == .dxmt, wine == nil, target.customWinePath == nil { try await DXMTRuntime.setUp(log: log) }
            let wine = try wine ?? Self.requireWine(for: target)
            let prefix = store.prefixURL(for: id)
            let environment = BottleRuntime.environment(for: target, prefix: prefix)
            if let oldWine, oldWine.standardizedFileURL != wine.standardizedFileURL {
                // Two Wine builds can't share a prefix at once: stop everything on the old one first.
                log("Stopping “\(bottle.displayName)” before switching Wine…")
                await ProcessRunner.run(Wine.wineserver(for: oldWine), ["-k"], env: environment, onLine: { _ in })
                await Wine.waitForServer(oldWine, prefix: prefix, log: { _ in })
                // Skip the new Wine's rebuild of the prefix: the prefix is already complete, and the
                // rebuild crashes in both directions between CrossOver's Wine and Decanter's.
                Wine.markPrefixCurrent(prefix, for: wine)
            }
            try await BottleGraphics.apply(graphics, prefix: prefix, wine: wine,
                                           environment: environment,
                                           hasSteam: bottle.programs.contains { $0.recipeID == Catalog.steamRecipeID },
                                           log: log)
            var latest = try store.load(id)
            latest.graphics = graphics
            return try store.update(latest)
        }
    }

    /// Wine's own tools that Decanter can open in a bottle.
    enum Tool: String, Sendable {
        case winecfg, regedit, controllers, uninstaller
        var label: String {
            switch self {
            case .winecfg: "Wine Configuration"
            case .regedit: "Registry Editor"
            case .controllers: "Game Controllers"
            case .uninstaller: "Uninstall Programs"
            }
        }
        /// Wine's controller panel (joy.cpl) shows connected controllers and tests their buttons.
        var arguments: [String] { self == .controllers ? ["control", "joy.cpl"] : [rawValue] }
    }

    /// Opens a Wine tool in a ready bottle and waits until it is closed. The bottle stays busy
    /// meanwhile, so its settings can't be changed underneath the tool.
    func runTool(_ tool: Tool, in id: UUID, wine: URL? = nil, log: @escaping @Sendable (String) -> Void) async throws {
        let store = store, appsRoot = appsRoot
        try await exclusive(id) {
            let bottle = try store.load(id)
            guard bottle.state == .ready else { throw BottleError.setupIncomplete }
            let wine = try wine ?? Self.requireWine(for: bottle)
            let prefix = store.prefixURL(for: id)
            log("Opening \(tool.label) in “\(bottle.displayName)”…")
            let running = Wine.windowsProcesses(prefix: prefix)
            await ProcessRunner.run(wine, tool.arguments, env: BottleRuntime.environment(for: bottle, prefix: prefix), onLine: log)
            // Wait for the tool's own window to close, not for everything in the bottle (Steam stays open).
            await Wine.waitForNewPrograms(prefix: prefix, since: running)
            if tool == .uninstaller {
                for program in try Self.removeUninstalledPrograms(in: id, store: store, appsRoot: appsRoot) {
                    log("Removed \(program.name) (uninstalled).")
                }
            }
        }
    }

    /// Stops every Wine process that uses this bottle's prefix, including detached launchers.
    func stopAllProcesses(in id: UUID, wine: URL? = nil,
                          log: @escaping @Sendable (String) -> Void) async throws {
        let store = store
        try await exclusive(id) {
            let bottle = try store.load(id)
            let wine = try wine ?? Self.requireWine(for: bottle)
            let prefix = store.prefixURL(for: id)
            log("Stopping every app in “\(bottle.displayName)”…")
            let status = await ProcessRunner.run(Wine.wineserver(for: wine), ["-k"],
                                                 env: BottleRuntime.environment(for: bottle, prefix: prefix),
                                                 onLine: log)
            guard status == 0 else {
                throw BottleError.wineFailed("Wine couldn't stop this bottle's processes (exit \(status)).")
            }
            await Wine.waitForServer(wine, prefix: prefix, log: log)
            log("All apps in “\(bottle.displayName)” have stopped.")
        }
    }

    /// Stops the bottle if Wine is available, then removes its complete folder.
    func deleteBottle(_ id: UUID, wine: URL? = nil,
                      log: @escaping @Sendable (String) -> Void) async throws {
        let store = store
        try await exclusive(id) {
            let bottle = try store.load(id)
            let prefix = store.prefixURL(for: id)
            if let executable = wine ?? BottleRuntime.wine(for: bottle) {
                log("Stopping “\(bottle.displayName)” before deleting it…")
                _ = await ProcessRunner.run(Wine.wineserver(for: executable), ["-k"],
                                            env: BottleRuntime.environment(for: bottle, prefix: prefix), onLine: log)
                await Wine.waitForServer(executable, prefix: prefix, log: log)
            }
            try store.delete(id)
            log("Deleted “\(bottle.displayName)” and its bottle files.")
        }
    }

    /// Asks Wine which Windows version the prefix currently reports.
    static func currentWindowsVersion(wine: URL, prefix: URL) async -> WindowsVersion? {
        let out = ProcessRunner.Collected()
        await Wine.run(wine, ["winecfg", "-v"], prefix: prefix, log: { out.append($0) })
        return WindowsVersion.parseWinecfgOutput(out.text)
    }

    /// Sets the version with `winecfg -v <name>`, then reads it back to confirm.
    static func applyWindowsVersion(_ version: WindowsVersion, wine: URL, prefix: URL,
                                    log: @escaping @Sendable (String) -> Void) async throws {
        log("Setting reported Windows version to \(version.label)…")
        // winecfg -v exits once the setting is written; waiting for the whole bottle would hang while Steam is open.
        let status = await Wine.run(wine, ["winecfg", "-v", version.rawValue], prefix: prefix, log: log)
        guard status == 0 else {
            throw BottleError.wineFailed("Wine couldn't set the Windows version to \(version.label) (exit \(status)).")
        }
        let reported = await currentWindowsVersion(wine: wine, prefix: prefix)
        guard reported == version else {
            throw BottleError.wineFailed("Wine reports \(reported?.label ?? "an unknown version") instead of \(version.label).")
        }
    }

    /// Downloads a recipe's official installer, runs it in a ready bottle and records the launcher.
    /// Running it again on the same bottle repairs or reinstalls the launcher in place.
    func installLauncher(_ recipe: InstallerRecipe, into id: UUID, wine: URL? = nil,
                         download: @escaping @Sendable (URL, URL) async throws -> Void = { try await Net.download($0, to: $1) },
                         installDXVK: @escaping @Sendable (@escaping @Sendable (String) -> Void) async throws -> Void = { try await Wine.installDXVK(log: $0) },
                         prepareD3DMetal: @escaping @Sendable (@escaping @Sendable (String) -> Void) async -> Bool = BottleManager.prepareD3DMetal,
                         log: @escaping @Sendable (String) -> Void) async throws -> Bottle {
        guard recipe.support.canInstall, let plan = recipe.install else { throw BottleError.notInstallable(recipe.name) }
        let store = store
        let chosenWine = wine                                  // a caller's Wine (tests) is used for everything
        return try await exclusive(id) {
            let bottle = try store.load(id)
            guard bottle.state == .ready else { throw BottleError.setupIncomplete }
            let wine = try wine ?? Self.requireWine(for: bottle)
            let prefix = store.prefixURL(for: id)
            let env = BottleRuntime.environment(for: bottle, prefix: prefix)

            // Staged inside the bottle's own folder, never in a shared location.
            let staging = store.directory(for: id).appendingPathComponent("staging", isDirectory: true)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            let installer = staging.appendingPathComponent(plan.installerFileName)
            defer { try? FileManager.default.removeItem(at: installer) }
            log("Downloading the \(recipe.name) installer from \(plan.installerURL.host ?? "its publisher")…")
            try await download(plan.installerURL, installer)
            guard Self.isWindowsExecutable(installer) else {
                throw BottleError.wineFailed("The downloaded \(recipe.name) installer isn't a Windows program.")
            }

            // Everything the launcher needs goes in *before* its Setup runs, so whatever Setup opens at
            // the end (Steam's "Run Steam" box) already runs in the bottle's final Wine, with Steam's
            // window fix in place; otherwise Steam's sign-in window is black.
            var saved = bottle
            // D3DMetal needs its engine: set up the built-in D3DMetal (downloading the engine once).
            // Without it, DXVK is the next best choice for a game launcher.
            var graphics = plan.graphics
            if graphics == .d3dmetal, await !prepareD3DMetal(log) {
                log("Using DXVK for \(recipe.name) instead. You can switch to D3DMetal later in the bottle's settings.")
                graphics = .dxvk
            }
            if saved.graphics != graphics {
                var target = saved
                target.graphics = graphics
                let targetWine = chosenWine ?? BottleRuntime.wine(for: target) ?? wine
                // The launcher works either way, so a failed switch (say, DXVK can't be downloaded) only
                // leaves the bottle on its current backend; it can be changed later in the bottle's settings.
                do {
                    if targetWine.standardizedFileURL != wine.standardizedFileURL {
                        await ProcessRunner.run(Wine.wineserver(for: wine), ["-k"], env: env)
                        await Wine.waitForServer(wine, prefix: prefix, log: { _ in })
                    }
                    try await BottleGraphics.apply(graphics, prefix: prefix, wine: targetWine,
                                                   environment: BottleRuntime.environment(for: target, prefix: prefix),
                                                   hasSteam: recipe.id == Catalog.steamRecipeID,
                                                   installDXVK: installDXVK, log: log)
                    var withGraphics = try store.load(id)
                    withGraphics.graphics = graphics
                    saved = try store.update(withGraphics)
                } catch {
                    log("Couldn't switch \(recipe.name)'s bottle to \(graphics.shortLabel): \(error.localizedDescription) You can change Graphics in the bottle's settings.")
                }
            }
            // Setup and the launcher run in the bottle's own Wine (the D3DMetal engine for D3DMetal bottles).
            let launchWine = chosenWine ?? BottleRuntime.wine(for: saved) ?? wine
            let launchEnv = BottleRuntime.environment(for: saved, prefix: prefix)
            if recipe.id == Catalog.steamRecipeID {
                // Only Wine's files and a registry setting: none of Steam's own files are needed yet.
                await SteamCEFFix.ensure(prefix: prefix, wine: launchWine, environment: launchEnv, log: log)
            }

            log("Opening \(recipe.name) Setup. Follow its steps; Decanter carries on when it closes.")
            let status = await ProcessRunner.run(launchWine, [installer.path] + plan.installerArguments, env: launchEnv, onLine: log)
            // If Setup opened the launcher at the end, it's already set up properly: leave it running.

            let program = BottleProgram(name: recipe.name, path: plan.launcherPath, arguments: plan.launchArguments,
                                        isLauncher: true, recipeID: recipe.id)
            guard let exe = program.executableURL(prefix: prefix), FileManager.default.fileExists(atPath: exe.path) else {
                throw BottleError.wineFailed("\(recipe.name) didn't install (Setup exit code \(status)). See Activity for details.")
            }
            var latest = try store.load(id)
            latest.programs.removeAll { $0.isLauncher && $0.recipeID == recipe.id }
            latest.programs.append(program)
            saved = try store.update(latest)
            _ = try await BottleLauncher.build(program: program, bottle: saved, prefix: prefix, wine: launchWine, appsRoot: appsRoot)
            log("\(recipe.name) is installed in “\(saved.displayName)”.")
            return saved
        }
    }

    /// Makes D3DMetal ready (the built-in copy, and the engine downloaded once). True if it's ready.
    @Sendable static func prepareD3DMetal(log: @escaping @Sendable (String) -> Void) async -> Bool {
        if D3DMetalRuntime.isReady { return true }
        do {
            log("Setting up D3DMetal…")
            try await D3DMetalRuntime.setUp(log: log)
        } catch {
            log("Couldn't set up D3DMetal: \(error.localizedDescription)")
        }
        return D3DMetalRuntime.isReady
    }

    /// Installs a Windows application from an .exe or .msi installer into a bottle, then adds a
    /// tile for each app it installed (found from its new shortcuts, or else new programs in
    /// Program Files). The installer is copied into the bottle first, so the original is never
    /// run from a Downloads folder or a disk that might go away. Returns the programs it added.
    @discardableResult
    func installApplication(_ installer: URL, into id: UUID, wine: URL? = nil,
                            log: @escaping @Sendable (String) -> Void) async throws -> [BottleProgram] {
        guard let kind = ApplicationInstaller.kind(of: installer) else {
            throw BottleError.wineFailed("\(installer.lastPathComponent) isn't a Windows installer (.exe or .msi) Decanter can run.")
        }
        let store = store, appsRoot = appsRoot
        return try await exclusive(id) {
            let bottle = try store.load(id)
            guard bottle.state == .ready else { throw BottleError.setupIncomplete }
            let wine = try wine ?? Self.requireWine(for: bottle)
            let prefix = store.prefixURL(for: id)
            BottleFolders.isolate(prefix: prefix)
            var env = BottleRuntime.environment(for: bottle, prefix: prefix)
            // Installers' shortcuts stay inside the bottle; Wine would otherwise add menu files to the Mac.
            env["WINEDLLOVERRIDES"] = [env["WINEDLLOVERRIDES"], "winemenubuilder.exe=d"].compactMap { $0 }.joined(separator: ";")

            let staging = store.directory(for: id).appendingPathComponent("staging", isDirectory: true)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            let staged = staging.appendingPathComponent(installer.lastPathComponent.fileSafe)
            try? FileManager.default.removeItem(at: staged)
            try FileManager.default.copyItem(at: installer, to: staged)
            defer { try? FileManager.default.removeItem(at: staged) }

            let before = ApplicationInstaller.snapshot(prefix: prefix)
            let running = Wine.windowsProcesses(prefix: prefix)
            log("Running \(installer.lastPathComponent) in “\(bottle.displayName)”. Follow its steps in the installer window.")
            let status = await ProcessRunner.run(wine, ApplicationInstaller.command(for: kind, staged: staged),
                                                 env: env, cwd: staging, onLine: log)
            // Installers often hand over to another process and exit; wait for what they started
            // (not for programs already open in the bottle, such as Steam).
            log("Waiting for the installer to finish (if it opened the app, close it to finish)…")
            await Wine.waitForNewPrograms(prefix: prefix, since: running)

            let found = ApplicationInstaller.newPrograms(prefix: prefix, before: before)
            guard !found.isEmpty else {
                if status != 0 { throw BottleError.wineFailed("The installer stopped (exit code \(status)) without installing an app. See Activity for details.") }
                log("The installer finished, but Decanter couldn't tell which app it installed. Open the bottle's C: drive to find it.")
                return []
            }
            var latest = try store.load(id)
            let existing = Set(latest.programs.map { $0.path.lowercased() })
            let added = found.filter { !existing.contains($0.path.lowercased()) }
                .map { BottleProgram(name: $0.name, path: $0.path) }
            latest.programs.append(contentsOf: added)
            let saved = try store.update(latest)
            for program in added {
                _ = try? await BottleLauncher.build(program: program, bottle: saved, prefix: prefix, wine: wine, appsRoot: appsRoot)
                log("✓ Installed \(program.name)")
            }
            if added.isEmpty { log("The installer finished; its apps were already in this bottle.") }
            return added
        }
    }

    /// Installs Windows runtimes (Visual C++, .NET) into a bottle from Microsoft's servers, one at a
    /// time, and records each one that installs. Stops at the first that fails.
    func installDependencies(_ dependencies: [Dependency], into id: UUID, wine: URL? = nil,
                             log: @escaping @Sendable (String) -> Void) async throws {
        let store = store
        try await exclusive(id) {
            let bottle = try store.load(id)
            guard bottle.state == .ready else { throw BottleError.setupIncomplete }
            let wine = try wine ?? Self.requireWine(for: bottle)
            let prefix = store.prefixURL(for: id)
            var env = BottleRuntime.environment(for: bottle, prefix: prefix)
            env["WINEDLLOVERRIDES"] = [env["WINEDLLOVERRIDES"], "winemenubuilder.exe=d"].compactMap { $0 }.joined(separator: ";")
            let staging = store.directory(for: id).appendingPathComponent("staging", isDirectory: true)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

            func record(_ dependency: Dependency) throws {
                var latest = try store.load(id)
                if !latest.dependencies.contains(dependency) { latest.dependencies.append(dependency) }
                _ = try store.update(latest)
            }
            for dependency in Dependency.allCases where dependencies.contains(dependency) {
                if dependency.isPresent(prefix: prefix) {
                    try record(dependency)
                    log("✓ \(dependency.name) is already installed in this bottle.")
                    continue
                }
                log("Downloading \(dependency.name) (\(dependency.downloadSize)) from Microsoft…")
                let installer = try await dependency.download(to: staging)
                defer { try? FileManager.default.removeItem(at: installer) }
                log("Installing \(dependency.name)… (this can take a few minutes)")
                if dependency == .dotnet48 {
                    // Wine's placeholder .NET (registry entries claiming 4.8.1, a stand-in mscoree.dll)
                    // makes Microsoft's installer think .NET is already there; clear it first, as
                    // winetricks does. The installer also only accepts the Windows versions it was
                    // released for.
                    for key in [#"HKLM\Software\Microsoft\NET Framework Setup\NDP\v4"#,
                                #"HKLM\Software\Wow6432Node\Microsoft\NET Framework Setup\NDP\v4"#] {
                        _ = await ProcessRunner.run(wine, ["reg", "delete", key, "/f"], env: env, onLine: { _ in })
                    }
                    for folder in ["system32", "syswow64"] {
                        let stub = prefix.appendingPathComponent("drive_c/windows/\(folder)/mscoree.dll")
                        if !Dependency.isMicrosoftDLL(stub) { try? FileManager.default.removeItem(at: stub) }
                    }
                    _ = await ProcessRunner.run(wine, ["winecfg", "-v", "win7"], env: env, onLine: { _ in })
                }
                if !dependency.replacedDLLs.isEmpty {
                    let folder = prefix.appendingPathComponent("drive_c/windows/\(dependency.systemFolder)")
                    for dll in dependency.replacedDLLs {
                        let file = folder.appendingPathComponent("\(dll).dll")
                        if FileManager.default.fileExists(atPath: file.path), !Dependency.isMicrosoftDLL(file) {
                            try? FileManager.default.removeItem(at: file)
                        }
                    }
                }
                let running = Wine.windowsProcesses(prefix: prefix)
                var status: Int32
                if dependency == .directX {
                    // Microsoft's package unpacks itself (/Q /T:folder) into one CAB file per component.
                    let unpacked = staging.appendingPathComponent("directx", isDirectory: true)
                    defer { try? FileManager.default.removeItem(at: unpacked) }
                    try? FileManager.default.removeItem(at: unpacked)
                    try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
                    _ = await ProcessRunner.run(wine, [installer.path, "/Q", "/T:Z:\(unpacked.path)"], env: env, cwd: staging, onLine: { _ in })
                    guard ((try? FileManager.default.contentsOfDirectory(atPath: unpacked.path)) ?? []).contains(where: { $0.lowercased().hasSuffix(".cab") }) else {
                        throw BottleError.wineFailed("Couldn't unpack Microsoft's DirectX package.")
                    }
                    // Microsoft's own setup (DXSETUP) fails on some Wine builds and skips files that
                    // Wine's stand-ins claim are newer, so the helper DLLs are taken straight out of
                    // its CAB files (macOS's tar reads them), as winetricks does.
                    let copied = try await Dependency.installDirectXHelpers(from: unpacked, windows: prefix.appendingPathComponent("drive_c/windows"))
                    status = copied > 0 ? 0 : 1
                    log("Copied \(copied) of Microsoft's DirectX helper libraries into this bottle.")
                    let names = Dependency.directXHelperNames(inSystem32: prefix.appendingPathComponent("drive_c/windows/system32"))
                    if !names.isEmpty {
                        let reg = staging.appendingPathComponent("directx-overrides.reg")
                        defer { try? FileManager.default.removeItem(at: reg) }
                        try Dependency.nativeOverridesRegistry(names).write(to: reg, atomically: true, encoding: .utf8)
                        _ = await ProcessRunner.run(wine, ["regedit", "/S", "Z:\(reg.path)"], env: env, onLine: { _ in })
                        log("Set this bottle to use Microsoft's DirectX helper libraries (\(names.count)).")
                    }
                } else {
                    status = await ProcessRunner.run(wine, [installer.path] + dependency.installerArguments,
                                                     env: env, cwd: staging, onLine: log)
                    await Wine.waitForNewPrograms(prefix: prefix, since: running)
                }
                if dependency == .dotnet48, !Dependency.isMicrosoftDLL(prefix.appendingPathComponent("drive_c/windows/system32/mscoree.dll")) {
                    // Microsoft's loader comes from a Windows 7 update in the .NET 4.0 package;
                    // Wine's own update installer (wusa) puts it in place.
                    log("Installing .NET's loader (from Microsoft's .NET 4.0 package, 48 MB)…")
                    let package = try await Dependency.downloadDotnet40(to: staging)
                    let unpacked = staging.appendingPathComponent("dotnet40", isDirectory: true)
                    defer { try? FileManager.default.removeItem(at: package); try? FileManager.default.removeItem(at: unpacked) }
                    try? FileManager.default.removeItem(at: unpacked)
                    try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
                    _ = await ProcessRunner.run(wine, [package.path, "/x:Z:\(unpacked.path)", "/q"], env: env, onLine: { _ in })
                    let update = unpacked.appendingPathComponent(Dependency.loaderUpdate)
                    guard FileManager.default.fileExists(atPath: update.path) else {
                        throw BottleError.wineFailed("Couldn't unpack .NET's loader from Microsoft's package.")
                    }
                    _ = await ProcessRunner.run(wine, ["wusa.exe", "Z:" + update.path, "/quiet", "/norestart"], env: env, onLine: log)
                }
                if dependency == .dotnet48 {
                    // Programs use Microsoft's .NET runtime loader, not Wine's.
                    _ = await ProcessRunner.run(wine, ["reg", "add", #"HKCU\Software\Wine\DllOverrides"#, "/v", "mscoree",
                                                       "/t", "REG_SZ", "/d", "native", "/f"], env: env, onLine: { _ in })
                    _ = await ProcessRunner.run(wine, ["winecfg", "-v", bottle.windowsVersion.rawValue], env: env, onLine: { _ in })
                }
                // Exit codes don't survive the trip through Wine intact (only their low 8 bits do),
                // so success is judged by the runtime's files. Windows Installer can still be copying
                // them for a while after the setup program itself has finished.
                for _ in 0..<120 where !dependency.isPresent(prefix: prefix) {
                    try await Task.sleep(nanoseconds: 500_000_000)
                }
                if !dependency.replacedDLLs.isEmpty, dependency.isPresent(prefix: prefix) {
                    // Wine would otherwise still load its own stand-ins ahead of Microsoft's files.
                    let reg = staging.appendingPathComponent("vcredist-overrides.reg")
                    defer { try? FileManager.default.removeItem(at: reg) }
                    try Dependency.nativeOverridesRegistry(dependency.replacedDLLs).write(to: reg, atomically: true, encoding: .utf8)
                    _ = await ProcessRunner.run(wine, ["regedit", "/S", "Z:\(reg.path)"], env: env, onLine: { _ in })
                }
                guard dependency.isPresent(prefix: prefix) else {
                    throw BottleError.wineFailed("\(dependency.name) didn't install (installer exit code \(status)). See Activity for details.")
                }
                try record(dependency)
                log("✓ Installed \(dependency.name)")
            }
        }
    }

    /// After Wine's uninstaller closes: drops tiles for apps whose program is gone (Steam and its
    /// games are kept; Steam manages those itself).
    @discardableResult
    static func removeUninstalledPrograms(in id: UUID, store: BottleStore, appsRoot: URL) throws -> [BottleProgram] {
        var bottle = try store.load(id)
        let prefix = store.prefixURL(for: id)
        let gone = bottle.programs.filter { program in
            !program.isLauncher && program.steamAppID == nil
                && !(program.executableURL(prefix: prefix).map { FileManager.default.fileExists(atPath: $0.path) } ?? false)
        }
        guard !gone.isEmpty else { return [] }
        bottle.programs.removeAll { program in gone.contains { $0.id == program.id } }
        let saved = try store.update(bottle)
        BottleLauncher.removeStaleLaunchers(for: saved, appsRoot: appsRoot)
        return gone
    }

    /// Prepares a macOS .app launcher for a program in its bottle. Refused while another operation
    /// is changing the bottle; the caller opens the returned app with Launch Services.
    func launch(_ programID: UUID, in id: UUID, wine: URL? = nil,
                log: @escaping @Sendable (String) -> Void = { _ in }) async throws -> URL {
        guard !busy.contains(id) else { throw BottleError.busy }
        let bottle = try store.load(id)
        guard bottle.state == .ready else { throw BottleError.setupIncomplete }
        guard let savedProgram = bottle.programs.first(where: { $0.id == programID }) else { throw BottleError.programMissing("That program") }
        var program = savedProgram
        if program.recipeID == Catalog.steamRecipeID {
            // Older bottles stored -no-browser, which disables Steam's CEF interface entirely.
            program.arguments = Wine.steamFlags
        }
        let prefix = store.prefixURL(for: id)
        guard let exe = program.executableURL(prefix: prefix), FileManager.default.fileExists(atPath: exe.path) else {
            throw BottleError.programMissing(program.name)
        }
        let wine = try wine ?? Self.requireWine(for: bottle)
        if bottle.graphics == .d3dmetal, wine.standardizedFileURL == D3DMetalRuntime.wine.standardizedFileURL {
            _ = try? D3DMetalRuntime.patchProfileName()       // before anything runs: Windows user = Mac user
        }
        if !BottleFolders.isolate(prefix: prefix).isEmpty {
            log("Gave “\(bottle.displayName)” its own Desktop, Documents and other folders.")
        }
        if bottle.graphics.usesCrossOverEngine {
            // D3DMetal's (or DXMT's) DLLs come from the engine; put them back if the prefix has other copies.
            _ = try? BottleGraphics.installFiles(bottle.graphics, prefix: prefix, wine: wine)
        }
        if bottle.graphics == .dxvk {
            // Wine can put its own Direct3D DLLs back when it updates a prefix.
            do {
                if try BottleGraphics.installFiles(.dxvk, prefix: prefix, wine: wine) { log("Put DXVK back in this bottle.") }
            } catch {
                log("Couldn't check DXVK in this bottle: \(error.localizedDescription)")
            }
        }
        if program.recipeID == Catalog.steamRecipeID || program.steamAppID != nil {
            // A game started while Steam is closed opens Steam too, so Steam's window fix must be in place.
            await SteamCEFFix.ensure(prefix: prefix, wine: wine,
                                     environment: BottleRuntime.environment(for: bottle, prefix: prefix), log: log)
        }
        return try await BottleLauncher.build(program: program, bottle: bottle, prefix: prefix, wine: wine, appsRoot: appsRoot)
    }

    /// Adds a tile for each game the bottle's Steam has installed and removes tiles for games it no
    /// longer has. Throws `.busy` while another operation is using the bottle. Returns true if it saved changes.
    func syncSteamGames(in id: UUID) throws -> Bool {
        guard !busy.contains(id) else { throw BottleError.busy }
        var bottle = try store.load(id)
        guard bottle.state == .ready,
              let steam = bottle.programs.first(where: { $0.isLauncher && $0.recipeID == Catalog.steamRecipeID })
        else { return false }
        let prefix = store.prefixURL(for: id)
        let games = SteamLibrary.installedGames(prefix: prefix, steamPath: steam.path)
        let programs = SteamLibrary.merge(games, into: bottle.programs, steamPath: steam.path, prefix: prefix)
        defer { BottleLauncher.removeStaleLaunchers(for: bottle, appsRoot: appsRoot) }   // uninstalled games' apps
        guard programs != bottle.programs else { return false }
        bottle.programs = programs
        _ = try store.update(bottle)
        return true
    }

    /// Windows programs start with the "MZ" DOS header.
    static func isWindowsExecutable(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        return (try? h.read(upToCount: 2)) == Data("MZ".utf8)
    }

    private static func requireWine(for bottle: Bottle) throws -> URL {
        if let wine = BottleRuntime.wine(for: bottle) { return wine }
        if bottle.customWinePath == nil, bottle.graphics == .d3dmetal { throw BottleError.wineFailed(BottleIssue.d3dmetalMissing.message) }
        if bottle.customWinePath == nil, bottle.graphics == .dxmt { throw BottleError.wineFailed(BottleIssue.dxmtMissing.message) }
        if let custom = bottle.customWinePath { throw BottleError.wineFailed(BottleIssue.wineMissing(custom).message) }
        throw BottleError.wineFailed(BottleIssue.noWine.message)
    }
}
