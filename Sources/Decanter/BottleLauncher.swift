import AppKit
import Foundation

/// Builds a normal macOS application bundle for a program in a bottle. Finder and Launch Services
/// open this wrapper; its script starts Wine with the bottle's own prefix and environment.
enum BottleLauncher {
    @MainActor
    static func build(program: BottleProgram, bottle: Bottle, prefix: URL, wine: URL,
                      appsRoot: URL = Paths.appsOut) throws -> URL {
        try BottleRuntime.validate(bottle)
        let fm = FileManager.default
        let directory = appsRoot.appendingPathComponent(bottle.id.uuidString, isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        let app = applicationURL(program: program, bottle: bottle, appsRoot: appsRoot)
        let legacyApp = directory.appendingPathComponent(
            "\(program.name.fileSafe)-\(program.id.uuidString.prefix(8)).app", isDirectory: true)
        guard let executable = program.executableURL(prefix: prefix) else {
            throw BottleError.programMissing(program.name)
        }
        let iconSource = program.iconURL(prefix: prefix) ?? executable
        let info = infoPlist(program: program, bottle: bottle, iconSource: iconSource)
        let script = launchScript(program: program, bottle: bottle, prefix: prefix, wine: wine, executable: executable)

        // Keep an up-to-date launcher as it is. Rebuilding gives macOS a "new" app each time, so Finder
        // and the Dock have to look its icon up again (the delay when dragging it onto the Desktop).
        if isCurrent(app, info: info, script: script) {
            register(app, force: false)
            return app
        }

        let staging = directory.appendingPathComponent(".\(program.id.uuidString).partial", isDirectory: true)
        try? fm.removeItem(at: staging)
        defer { try? fm.removeItem(at: staging) }
        let contents = staging.appendingPathComponent("Contents", isDirectory: true)
        let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
        let resources = contents.appendingPathComponent("Resources", isDirectory: true)
        try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
        try fm.createDirectory(at: resources, withIntermediateDirectories: true)

        let icon = picture(at: iconSource)
            ?? WindowsIconExtractor.pngIcon(from: iconSource).flatMap(NSImage.init(data:))
            ?? NSWorkspace.shared.icon(forFile: iconSource.path)
        icon.isTemplate = false
        let hasIcon = writeIcon(icon, to: resources.appendingPathComponent("AppIcon.icns"))
        var plist = info
        if hasIcon { plist["CFBundleIconFile"] = "AppIcon" }
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        let launcher = macOS.appendingPathComponent("launch")
        try script.write(to: launcher, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launcher.path)

        try? fm.removeItem(at: app)
        try fm.moveItem(at: staging, to: app)
        // Embed a Finder custom icon as well as the bundle's ICNS resource. This
        // makes Finder copy the same colored artwork instead of using a cached
        // generic/Dock icon for the .app bundle.
        if hasIcon {
            _ = NSWorkspace.shared.setIcon(icon, forFile: app.path, options: [])
            NSWorkspace.shared.noteFileSystemChanged(app.path)
        }
        if legacyApp != app { try? fm.removeItem(at: legacyApp) }
        register(app)
        return app
    }

    /// Tells Launch Services about the launcher and loads its icon into the system icon cache now, so
    /// Finder and the Dock can show it at once (for example while it's being dragged onto the Desktop).
    /// `force` re-reads a rebuilt bundle; an unchanged one is only registered if macOS doesn't know it,
    /// since re-registering makes Finder look its icon up again.
    @MainActor
    static func register(_ app: URL, force: Bool = true) {
        LSRegisterURL(app as CFURL, force)
        warmIcon(app)
    }

    @MainActor private static var warmedIcons: Set<String> = []

    /// Has the system draw the launcher's icon at the sizes Finder and the Dock use, in the background,
    /// so it's already in the shared icon cache when Finder swaps it in under a drag.
    @MainActor
    static func warmIcon(_ app: URL) {
        let attributes = try? FileManager.default.attributesOfItem(atPath: app.path)
        let stamp = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        guard warmedIcons.insert("\(app.path)|\(stamp)").inserted else { return }
        let path = app.path
        DispatchQueue.global(qos: .utility).async {
            let icon = NSWorkspace.shared.icon(forFile: path)
            for side in [16, 32, 64, 128, 256, 512] {
                for scale in [1, 2] {
                    var rect = NSRect(x: 0, y: 0, width: side * scale, height: side * scale)
                    _ = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil)
                }
            }
        }
    }

    /// The launcher already has this Info.plist (apart from its icon entry), this script and an icon.
    private static func isCurrent(_ app: URL, info: [String: Any], script: String) -> Bool {
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        guard FileManager.default.fileExists(atPath: contents.appendingPathComponent("Resources/AppIcon.icns").path),
              (try? String(contentsOf: contents.appendingPathComponent("MacOS/launch"), encoding: .utf8)) == script,
              let data = try? Data(contentsOf: contents.appendingPathComponent("Info.plist")),
              var existing = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
        else { return false }
        existing.removeValue(forKey: "CFBundleIconFile")
        return NSDictionary(dictionary: existing).isEqual(to: info)
    }

    /// Bump when icon extraction improves, so existing launchers pick up better icons.
    static let iconVersion = 2
    /// Bumped whenever the launcher scripts change, so Decanter rebuilds older launchers on start.
    static let scriptVersion = 12
    static var scriptStamp: String { "decanter-launcher-v\(scriptVersion)" }

    private static func infoPlist(program: BottleProgram, bottle: Bottle, iconSource: URL) -> [String: Any] {
        var info: [String: Any] = [
            "CFBundleExecutable": "launch",
            "CFBundleIdentifier": "io.github.decanter.bottle.\(bottle.id.uuidString.lowercased()).\(program.id.uuidString.lowercased())",
            "CFBundleName": program.name,
            "CFBundleDisplayName": program.name,
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
            "LSMinimumSystemVersion": "14.0",
            "NSHighResolutionCapable": true,
            // Where the icon came from: a launcher is rebuilt when this changes (see isCurrent).
            "DecanterIconSource": "\(iconVersion):\(iconSource.path)",
        ]
        // Keep the Steam helper launcher out of Dock and Cmd-Tab. Wine's real
        // Steam windows remain normal desktop windows owned by Wine.
        // Steam games are started by asking Steam, so their launcher has no window of its own either.
        if program.recipeID == Catalog.steamRecipeID || program.steamAppID != nil {
            info["LSUIElement"] = true
        }
        return info
    }

    private static func launchScript(program: BottleProgram, bottle: Bottle, prefix: URL, wine: URL,
                                     executable: URL) -> String {
        let log = Paths.logs.appendingPathComponent("bottle-\(bottle.id.uuidString)-\(program.id.uuidString).log")
        let environment = BottleRuntime.environment(for: bottle, prefix: prefix)
        let isSteam = program.recipeID == Catalog.steamRecipeID
        if bottle.graphics.usesCrossOverEngine,
           let direct = directSteamGameScript(program: program, prefix: prefix, environment: environment, wine: wine,
                                              executable: executable, log: log) { return direct }
        if let steamGame = steamGameScript(program: program, environment: environment, wine: wine,
                                           executable: executable, log: log) { return steamGame }
        let wineServer = Wine.wineserver(for: wine)
        let exports = environment.keys.sorted().map { key in
            "export \(key)=\(environment[key]!.shellQuoted)"
        }.joined(separator: "\n")
        // Older bottles saved Steam with -no-browser and other flags that switch its interface off.
        var launchArguments = isSteam ? Wine.steamFlags : program.arguments
        if !isSteam, program.steamAppID == nil, ApplicationInstaller.isChromiumApp(executable) {
            // Shown with Chromium's software renderer (see ApplicationInstaller.chromiumSwitches).
            launchArguments += ApplicationInstaller.chromiumSwitches.filter { !launchArguments.contains($0) }
        }
        let arguments = launchArguments.map(\.shellQuoted).joined(separator: " ")
        return """
        #!/bin/bash
        # \(BottleLauncher.scriptStamp)
        # Wine refuses to start if its server folder isn't private; fix it if it's ours.
        WS="/tmp/.wine-$(id -u)"; [ -d "$WS" ] && [ ! -L "$WS" ] && [ -O "$WS" ] && chmod 700 "$WS"
        set -o pipefail
        \(exports)
        \(isSteam ? "export STEAM_FRAME_FORCE_CLOSE=1" : "")
        WINE=\(wine.path.shellQuoted)
        EXE=\(executable.path.shellQuoted)
        LOG=\(log.path.shellQuoted)
        WINESERVER=\(wineServer.path.shellQuoted)
        EXIT_STATUS=0
        mkdir -p "$(dirname "$LOG")"
        echo "=== launch $(date) · \(program.name.replacingOccurrences(of: "\n", with: " ")) ===" >>"$LOG"
        \(isSteam ? #"cleanup_steam() { if [ "$EXIT_STATUS" -ne 42 ]; then "$WINESERVER" -k >>"$LOG" 2>&1 || true; fi; }"# : "")
        \(isSteam ? #"trap cleanup_steam EXIT; trap 'EXIT_STATUS=143; exit 143' TERM INT HUP"# : "")
        \(spinnerLine(match: isSteam ? "steamwebhelper.exe" : executable.lastPathComponent, watchLauncher: true))
        cd "$(dirname "$EXE")"
        \(isSteam ? steamStart(arguments: arguments) : #""$WINE" "$EXE" \#(arguments) "$@" >>"$LOG" 2>&1"#)
        status=$?
        EXIT_STATUS=$status
        if [ "$status" -ne 0 ]; then echo "=== exited with status $status ===" >>"$LOG"; fi
        exit "$status"
        """
    }

    /// Steam itself: started with -silent, then its window is opened with steam://open/main. Started
    /// normally, steam.exe shows its "Updating Steam" splash, and Wine gives it a Dock icon of its
    /// own next to the one for Steam's window (steamwebhelper.exe), so you'd see two Steams.
    private static func steamStart(arguments: String) -> String {
        """
        "$WINE" "$EXE" -silent \(arguments) "$@" >>"$LOG" 2>&1 &
        STEAM_PID=$!
        # Open Steam's window once its interface is running (at once if Steam was already open).
        # Steam ignores the request until it has finished starting, so it's asked again shortly after.
        ( for _ in $(seq 1 120); do
            ps -axo command= | grep -q 'steamwebhelper.exe' && break
            sleep 0.5
          done
          for wait in 4 8; do
            sleep "$wait"
            "$WINE" "$EXE" steam://open/main >>"$LOG" 2>&1
          done ) &
        wait "$STEAM_PID"
        """
    }

    /// A Steam game's launcher. It asks Steam to run the game (steam.exe -silent steam://rungameid/…).
    /// If Steam was already open, steam.exe just passes the request on and exits, and so does this.
    /// If this launch started Steam, it waits for the game to start and close, then shuts Steam down
    /// with Steam's own `-shutdown`, so no hidden Steam is left behind in the Dock. If the game never
    /// starts (say, Steam is updating it), Steam is left open.
    private static func steamGameScript(program: BottleProgram, environment: [String: String], wine: URL,
                                        executable: URL, log: URL) -> String? {
        guard program.steamAppID != nil, let installDir = program.steamInstallDir else { return nil }
        let exports = environment.keys.sorted().map { "export \($0)=\(environment[$0]!.shellQuoted)" }.joined(separator: "\n")
        let arguments = program.arguments.map(\.shellQuoted).joined(separator: " ")
        // Wine shows Windows processes by their Windows path: …\steamapps\common\<folder>\game.exe
        let gameFolder = #"steamapps\common\"# + installDir + #"\"#
        return """
        #!/bin/bash
        # \(BottleLauncher.scriptStamp)
        # Wine refuses to start if its server folder isn't private; fix it if it's ours.
        WS="/tmp/.wine-$(id -u)"; [ -d "$WS" ] && [ ! -L "$WS" ] && [ -O "$WS" ] && chmod 700 "$WS"
        \(exports)
        WINE=\(wine.path.shellQuoted)
        EXE=\(executable.path.shellQuoted)
        LOG=\(log.path.shellQuoted)
        GAME_FOLDER=\(gameFolder.shellQuoted)
        WINESERVER=\(Wine.wineserver(for: wine).path.shellQuoted)
        mkdir -p "$(dirname "$LOG")"
        echo "=== launch $(date) · \(program.name.replacingOccurrences(of: "\n", with: " ")) (through Steam) ===" >>"$LOG"
        \(spinnerLine(match: gameFolder, watchLauncher: false))
        SPINNER=$!
        # Whether Steam is already open, asked before starting anything: Steam can restart itself while
        # starting, so how soon the steam.exe started here ends says nothing.
        steam_running() { ps -axo command= | grep -qiE '(^|[\\\\/])steam\\.exe( |$)'; }
        was_open=0; steam_running && was_open=1
        cd "$(dirname "$EXE")"
        "$WINE" "$EXE" \(arguments) "$@" >>"$LOG" 2>&1 &
        STEAM=$!
        steam_open() { kill -0 "$STEAM" 2>/dev/null || steam_running; }
        # Only Wine's Windows processes (C: drive paths and the like), so a shell or tool that mentions the folder doesn't count.
        windows_processes() { ps -axo command= | grep -E '^[A-Za-z]:\\\\'; }
        game_running() { windows_processes | grep -qF -- "$GAME_FOLDER"; }
        # Any Steam game, so closing one game doesn't shut Steam down under another.
        any_game_running() { windows_processes | grep -qF -- 'steamapps\\common\\'; }
        BOOTSTRAP_LOG="$(dirname "$EXE")/logs/bootstrap_log.txt"

        # Steam was already open: it takes the request, and this steam.exe finishes. The spinner
        # keeps going until the game shows up.
        if [ "$was_open" = 1 ]; then
          for _ in $(seq 1 10); do kill -0 "$STEAM" 2>/dev/null || break; sleep 1; done
          exit 0
        fi
        # From here on, whenever this launcher finishes (game closed, Steam closed, launch failed),
        # the spinner goes too.
        trap 'kill "$SPINNER" 2>/dev/null' EXIT

        # This launch started Steam. Wait (up to 10 minutes) for the game, then for every game to close.
        for _ in $(seq 1 300); do
          steam_open || exit 0
          if game_running; then
            while any_game_running; do steam_open || exit 0; sleep 1; done
            echo "=== game closed; shutting Steam down ===" >>"$LOG"
            logged=$(date '+[%Y-%m-%d %H:%M:%S]')
            # In the background: this steam.exe only returns once Steam has fully exited.
            steam_open && "$WINE" "$EXE" -shutdown >>"$LOG" 2>&1 &
            # Steam saves (cloud sync included) and writes "Shutdown" to its log within a couple of seconds;
            # after that only Wine's teardown of its helper processes is left, so end those at once.
            # If Steam never gets there, stop the bottle's programs after 10 seconds anyway.
            # (steam.exe itself exits as soon as it has shut down; its helpers would linger for seconds.)
            for _ in $(seq 1 40); do
              steam_open || break
              awk -v t="$logged" 'substr($0, 1, 21) >= t' "$BOOTSTRAP_LOG" 2>/dev/null | grep -qF '] Shutdown' && break
              sleep 0.25
            done
            sleep 0.5
            # Unless a game was opened again meanwhile.
            any_game_running || "$WINESERVER" -k >>"$LOG" 2>&1
            break
          fi
          sleep 2
        done
        wait "$STEAM"
        """
    }

    /// A Steam game's launcher in a D3DMetal bottle. Steam injects its overlay into games it starts
    /// before they set up Direct3D, and with D3DMetal that early hook leaves the window black. Started
    /// directly while Steam is running, the game's own Steam library loads the overlay later and both
    /// work. So this makes sure Steam is running (starting it in the menu bar if needed and waiting
    /// until it's signed in), then starts the game's .exe with its Steam App ID. When every Steam game
    /// has closed, it shuts down a Steam it started, like the normal game launcher does.
    /// Returns nil (so the game is started through Steam) if the game's .exe isn't known.
    private static func directSteamGameScript(program: BottleProgram, prefix: URL, environment: [String: String],
                                              wine: URL, executable: URL, log: URL) -> String? {
        guard let appID = program.steamAppID, let installDir = program.steamInstallDir,
              let iconPath = program.iconPath, iconPath.lowercased().hasSuffix(".exe"),
              let game = BottleProgram(name: program.name, path: iconPath).executableURL(prefix: prefix)
        else { return nil }
        let exports = environment.keys.sorted().map { "export \($0)=\(environment[$0]!.shellQuoted)" }.joined(separator: "\n")
        let gameFolder = #"steamapps\common\"# + installDir + #"\"#
        return """
        #!/bin/bash
        # \(BottleLauncher.scriptStamp)
        # Wine refuses to start if its server folder isn't private; fix it if it's ours.
        WS="/tmp/.wine-$(id -u)"; [ -d "$WS" ] && [ ! -L "$WS" ] && [ -O "$WS" ] && chmod 700 "$WS"
        \(exports)
        WINE=\(wine.path.shellQuoted)
        EXE=\(executable.path.shellQuoted)
        GAME_EXE=\(game.path.shellQuoted)
        APP_ID=\(appID.shellQuoted)
        LOG=\(log.path.shellQuoted)
        GAME_FOLDER=\(gameFolder.shellQuoted)
        WINESERVER=\(Wine.wineserver(for: wine).path.shellQuoted)
        STEAM_LOGS="$(dirname "$EXE")/logs"
        mkdir -p "$(dirname "$LOG")"
        echo "=== launch $(date) · \(program.name.replacingOccurrences(of: "\n", with: " ")) (directly, with Steam running) ===" >>"$LOG"
        \(spinnerLine(match: gameFolder, watchLauncher: false))
        SPINNER=$!
        trap 'kill "$SPINNER" 2>/dev/null' EXIT
        windows_processes() { ps -axo command= | grep -E '^[A-Za-z]:\\\\'; }
        any_game_running() { windows_processes | grep -qF -- 'steamapps\\common\\'; }

        # Start Steam in the menu bar. If it was already running, this steam.exe hands over and exits.
        # Steam's logs are read by time, not by position: Steam trims them (to about 600 KB) when it starts.
        launch_time=$(date '+[%Y-%m-%d %H:%M:%S]')
        # Whether Steam is already open, asked before starting anything: Steam often restarts itself while
        # starting (to finish an update, say), so how soon the steam.exe started here ends says nothing.
        steam_running() { ps -axo command= | grep -qiE '(^|[\\\\/])steam\\.exe( |$)'; }
        was_open=0; steam_running && was_open=1
        cd "$(dirname "$EXE")"
        "$WINE" "$EXE" -silent >>"$LOG" 2>&1 &
        STEAM=$!
        steam_open() { kill -0 "$STEAM" 2>/dev/null || steam_running; }
        started_steam=0
        if [ "$was_open" = 0 ]; then
          started_steam=1
          # Wait until this Steam has signed in, so the game finds it. A remembered account starts
          # signing in within seconds; if it hasn't, Steam needs you to sign in, so its window is
          # brought forward (it was started hidden) instead of waiting silently.
          new_log() { awk -v t="$launch_time" 'substr($0, 1, 21) >= t' "$STEAM_LOGS/connection_log.txt" 2>/dev/null; }
          asked=0
          for i in $(seq 1 600); do
            steam_open || exit 1
            new_log | grep -qF '[Logged On' && break
            if [ "$asked" = 0 ] && [ "$i" -ge 30 ] && ! new_log | grep -qF 'LogOn() called'; then
              asked=1
              echo "=== Steam isn't signed in; showing its window ===" >>"$LOG"
              "$WINE" "$EXE" steam://open/main >>"$LOG" 2>&1 &
            fi
            sleep 0.5
          done
          new_log | grep -qF '[Logged On' || exit 0          # never signed in: don't start the game half-working
        fi

        # Steam itself starts the game (-applaunch): that's what gives it the Steam overlay
        # (Shift+Tab). Steam stays hidden in the menu bar.
        "$WINE" "$EXE" -applaunch "$APP_ID" "$@" >>"$LOG" 2>&1
        game_seen=0
        for _ in $(seq 1 120); do any_game_running && { game_seen=1; break; }; sleep 1; done
        # Stay open while the game runs, so the Dock and pointer spinner know it's going.
        while any_game_running; do sleep 1; done
        [ "$started_steam" = 1 ] || exit 0
        [ "$game_seen" = 1 ] || exit 0                     # never started (updating, say): leave Steam open

        # This launch started Steam: once every Steam game has closed, shut it down.
        echo "=== game closed; shutting Steam down ===" >>"$LOG"
        logged=$(date '+[%Y-%m-%d %H:%M:%S]')
        steam_open && "$WINE" "$EXE" -shutdown >>"$LOG" 2>&1 &
        for _ in $(seq 1 40); do
          steam_open || break
          awk -v t="$logged" 'substr($0, 1, 21) >= t' "$STEAM_LOGS/bootstrap_log.txt" 2>/dev/null | grep -qF '] Shutdown' && break
          sleep 0.25
        done
        sleep 0.5
        any_game_running || "$WINESERVER" -k >>"$LOG" 2>&1
        wait "$STEAM"
        """
    }

    /// Decanter's pointer spinner (decanter-spinner next to Decanter's own executable), if present.
    static var spinner: URL? {
        guard let url = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("decanter-spinner"),
              FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        return url
    }

    /// Ends the pointer spinner now (for example when the user stops a bottle mid-launch). Only one
    /// runs at a time and it records its PID; the PID is checked to really be a spinner first.
    static func stopSpinner() {
        let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("decanter-spinner.pid")
        guard let text = try? String(contentsOf: file, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0 else { return }
        var size = 0
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0,
              String(decoding: buffer.prefix(size), as: UTF8.self).contains("decanter-spinner") else { return }
        kill(pid, SIGTERM)
    }

    /// Starts the pointer spinner in the background until a window of the program appears. With
    /// `watchLauncher`, it also stops when the launcher exits (the program closed or failed to start).
    /// A Steam game's launcher may finish before the game opens (when Steam was already open), so it
    /// isn't watched. Empty if Decanter's spinner isn't available (tests, or Decanter was moved).
    static func spinnerLine(match: String, watchLauncher: Bool, spinner: URL? = BottleLauncher.spinner) -> String {
        guard let spinner else { return "" }
        return "[ -x \(spinner.path.shellQuoted) ] && \(spinner.path.shellQuoted) \(match.shellQuoted) \(watchLauncher ? "$$" : "0") >/dev/null 2>&1 &"
    }

    /// Deletes .app launchers Decanter generated for this bottle whose program is gone (for example a
    /// game uninstalled in Steam). Only bundles whose identifier says Decanter made them for this bottle
    /// are touched; copies dragged elsewhere and anything else in the folder are left alone.
    static func removeStaleLaunchers(for bottle: Bottle, appsRoot: URL = Paths.appsOut) {
        let fm = FileManager.default
        let folder = appsRoot.appendingPathComponent(bottle.id.uuidString, isDirectory: true)
        let prefix = "io.github.decanter.bottle.\(bottle.id.uuidString.lowercased())."
        let current = Set(bottle.programs.map { $0.id.uuidString.lowercased() })
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasSuffix(".app") {
            let app = folder.appendingPathComponent(name, isDirectory: true)
            guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
                  let identifier = info["CFBundleIdentifier"] as? String,
                  identifier.hasPrefix(prefix),
                  !current.contains(String(identifier.dropFirst(prefix.count))) else { continue }
            try? fm.removeItem(at: app)
        }
    }

    static func applicationURL(program: BottleProgram, bottle: Bottle, appsRoot: URL = Paths.appsOut) -> URL {
        let name = "\(program.name.fileSafe).app"
        return appsRoot.appendingPathComponent(bottle.id.uuidString, isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
    }

    @MainActor
    static func logo(for program: BottleProgram, bottle: Bottle, prefix: URL) -> NSImage? {
        let cached = applicationURL(program: program, bottle: bottle)
            .appendingPathComponent("Contents/Resources/AppIcon.icns")
        if let icon = NSImage(contentsOf: cached) { return icon }
        guard let executable = program.iconURL(prefix: prefix), FileManager.default.fileExists(atPath: executable.path) else { return nil }
        if let picture = picture(at: executable) { return picture }
        if let png = WindowsIconExtractor.pngIcon(from: executable), let icon = NSImage(data: png) { return icon }
        return NSWorkspace.shared.icon(forFile: executable.path)
    }

    /// An image file used directly as an icon (a Steam game's cached .jpg), or nil for programs.
    private static func picture(at url: URL) -> NSImage? {
        ["jpg", "jpeg", "png", "ico"].contains(url.pathExtension.lowercased()) ? NSImage(contentsOf: url) : nil
    }

    @MainActor
    private static func writeIcon(_ image: NSImage, to destination: URL) -> Bool {
        let size = 512
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                            isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return false }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
        NSGraphicsContext.restoreGraphicsState()
        guard let png = bitmap.representation(using: .png, properties: [:]) else { return false }
        let chunk = Data("icns".utf8) + be32(16 + png.count) + Data("ic09".utf8) + be32(8 + png.count) + png
        return (try? chunk.write(to: destination, options: .atomic)) != nil
    }

    private static func be32(_ value: Int) -> Data {
        withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) }
    }
}
