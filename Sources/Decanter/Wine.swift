import AppKit
import Foundation

/// Locates or installs a macOS Wine build and manages independent bottle prefixes.
enum Wine {
    /// The Wine to use when a bottle doesn't name one: the one chosen in Settings, then Decanter's own
    /// download, then a Wine installed some other way (WineHQ's apps, Whisky, Homebrew).
    static func locate() -> URL? {
        let fm = FileManager.default
        let chosen = UserDefaults.standard.string(forKey: "customWine").map { URL(fileURLWithPath: $0) }
        if let chosen, fm.isExecutableFile(atPath: chosen.path) { return chosen }
        if let own = findWineBinary(in: Paths.wineDir) { return own }
        let apps = ["Stable", "Staging", "Devel"].map { "/Applications/Wine \($0).app/Contents/Resources/wine/bin/wine" }
        let whisky = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.isaacmarovitz.Whisky/Libraries/Wine/bin/wine64").path
        let homebrew = ["/opt/homebrew/bin/wine", "/usr/local/bin/wine", "/usr/local/bin/wine64"]
        return (apps + [whisky] + homebrew).lazy.filter(fm.isExecutableFile(atPath:)).first.map { URL(fileURLWithPath: $0) }
    }

    /// The wine program inside an unpacked Wine build: bin/wine64 where a build still splits 32 and
    /// 64-bit, otherwise bin/wine.
    static func findWineBinary(in folder: URL) -> URL? {
        let items = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        let programs = items.filter { $0.deletingLastPathComponent().lastPathComponent == "bin" }
        return programs.first { $0.lastPathComponent == "wine64" } ?? programs.first { $0.lastPathComponent == "wine" }
    }

    static func wineserver(for wine: URL) -> URL {
        wine.deletingLastPathComponent().appendingPathComponent("wineserver")
    }

    /// Whether Intel programs can run. Wine's macOS builds are Intel-only, so on Apple silicon they
    /// need Rosetta 2; an Intel Mac runs them as they are.
    static func rosettaAvailable() async -> Bool {
        #if arch(arm64)
        let (status, _) = await ProcessRunner.capture("/usr/bin/arch", ["-x86_64", "/usr/bin/true"])
        return status == 0
        #else
        return true
        #endif
    }

    /// Installs Rosetta 2 with Apple's own installer. macOS asks for the user's password in its usual
    /// dialog (installing system software needs an administrator). Returns once Rosetta works.
    static func installRosetta(log: @escaping @Sendable (String) -> Void) async throws {
        #if arch(arm64)
        if await rosettaAvailable() { return }
        log("Installing Rosetta 2 (Apple's translator for Intel apps; Wine needs it)…")
        let script = """
        do shell script "/usr/sbin/softwareupdate --install-rosetta --agree-to-license" \
        with prompt "Decanter needs Apple's Rosetta 2 to run Windows apps on this Mac." with administrator privileges
        """
        let (status, output) = await ProcessRunner.capture("/usr/bin/osascript", ["-e", script])
        guard await rosettaAvailable() else {
            if output.contains("-128") { throw DecanterError("Rosetta 2 wasn't installed (cancelled). Windows apps can't run without it.") }
            throw DecanterError("Rosetta 2 couldn't be installed (\(status)). Check your internet connection and try again.")
        }
        log("Rosetta 2 installed.")
        #endif
    }

    /// The Wine release Decanter installs and has tested; Resources/ carries the Rosetta fix built for it.
    static let pinnedVersion = "11.18"

    /// Downloads Gcenx's macOS build of the pinned Wine release (it includes MoltenVK) and makes it
    /// Decanter's Wine. The old Wine is only replaced once the new one has unpacked completely.
    static func install(log: @escaping @Sendable (String) -> Void) async throws {
        try await installRosetta(log: log)
        let release = try await Net.release("Gcenx/macOS_Wine_builds", tag: pinnedVersion)
        let archives = release.assets.filter { $0.name.hasSuffix(".tar.xz") }
        guard let archive = ["wine-staging", "wine-devel", "wine-stable"].lazy
                .compactMap({ kind in archives.first { $0.name.hasPrefix(kind) } }).first else {
            throw DecanterError("Wine \(release.tag) has no macOS build to download.")
        }
        let fm = FileManager.default
        let unpacked = Paths.support.appendingPathComponent("wine-download", isDirectory: true)
        try? fm.removeItem(at: unpacked)
        Paths.ensure(unpacked)
        let file = unpacked.appendingPathComponent(archive.name)
        log("Downloading \(archive.name) (about 190 MB) from github.com/Gcenx/macOS_Wine_builds…")
        try await Net.download(archive.url, to: file)
        log("Unpacking Wine…")
        let status = await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/tar"), ["-xJf", file.path, "-C", unpacked.path], onLine: log)
        try? fm.removeItem(at: file)
        if status != 0 || findWineBinary(in: unpacked) == nil {
            try? fm.removeItem(at: unpacked)
            throw DecanterError("Wine didn't unpack correctly. Try installing it again.")
        }
        try? fm.removeItem(at: Paths.wineDir)
        try fm.moveItem(at: unpacked, to: Paths.wineDir)
        await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/xattr"), ["-dr", "com.apple.quarantine", Paths.wineDir.path])
        log("Wine \(release.tag) installed.")
        applyRosettaFix(log: log)
    }

    /// The version of the Wine app a wine program belongs to ("11.18"), from the nearest enclosing
    /// .app's Info.plist. Nil for a Wine that isn't inside an app.
    static func version(of wine: URL) -> String? {
        let folders = sequence(first: wine.deletingLastPathComponent()) { folder in
            folder.pathComponents.count > 1 ? folder.deletingLastPathComponent() : nil
        }
        guard let app = folders.first(where: { $0.pathExtension == "app" }),
              let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) else { return nil }
        return info["CFBundleShortVersionString"] as? String
    }

    /// Puts the wow64cpu.dll built from WinePatches/wow64cpu-rosetta2-workaround.patch into
    /// Decanter's Wine, so 32-bit games don't crash under Rosetta 2 (WineHQ bug 60494). Only for
    /// the Wine version the DLL was built for; Wine's own DLL is kept beside it as .stock.
    @discardableResult
    static func applyRosettaFix(log: (@Sendable (String) -> Void)? = nil) -> Bool {
        #if arch(arm64)
        guard let wine = findWineBinary(in: Paths.wineDir), let version = version(of: wine),
              let patched = Bundle.main.url(forResource: "wow64cpu-\(version)-rosetta", withExtension: "dll") else { return false }
        let fm = FileManager.default
        let installed = wine.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lib/wine/x86_64-windows/wow64cpu.dll")
        guard fm.fileExists(atPath: installed.path) else { return false }
        guard !fm.contentsEqual(atPath: patched.path, andPath: installed.path) else { return true }
        let original = installed.appendingPathExtension("stock")
        if !fm.fileExists(atPath: original.path) { try? fm.copyItem(at: installed, to: original) }
        do {
            try? fm.removeItem(at: installed)
            try fm.copyItem(at: patched, to: installed)
        } catch {
            log?("Couldn't apply the Rosetta fix: \(error.localizedDescription)")
            return false
        }
        log?("Applied the Rosetta fix for 32-bit games to Wine \(version).")
        return true
        #else
        return false
        #endif
    }

    /// Base environment for running Wine against one prefix.
    /// Wine's server keeps its sockets in /tmp/.wine-<uid> and refuses to start ("must not be
    /// accessible by other users") unless that folder is private. Something can recreate it with
    /// open permissions (after a restart clears /tmp); put them back if the folder is ours.
    static func repairServerFolder() {
        let path = "/tmp/.wine-\(getuid())"
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid(),
              info.st_mode & 0o077 != 0 else { return }
        chmod(path, 0o700)
    }

    static func environment(prefix: URL) -> [String: String] {
        repairServerFolder()
        // MoltenVK otherwise prints every Vulkan extension on each start, burying useful output.
        return ["WINEPREFIX": prefix.path, "WINEDEBUG": "-all", "WINEMSYNC": "1", "WINEESYNC": "1", "MVK_CONFIG_LOG_LEVEL": "1"]
    }

    /// wineboot writes system.reg last, so its presence means initialization finished.
    static func prefixReady(at prefix: URL) -> Bool {
        FileManager.default.fileExists(atPath: prefix.appendingPathComponent("system.reg").path)
    }

    @discardableResult
    static func run(_ wine: URL, _ args: [String], prefix: URL, extraEnv: [String: String] = [:], cwd: URL? = nil,
                    log: @escaping @Sendable (String) -> Void) async -> Int32 {
        await ProcessRunner.run(wine, args, env: environment(prefix: prefix).merging(extraEnv) { _, n in n }, cwd: cwd, onLine: log)
    }

    /// Waits until every Wine process in `prefix` has exited (each prefix has its own wineserver).
    /// True while a wineserver serves this prefix, however its program was started (Decanter, a
    /// launcher .app in Finder or the Dock, Terminal). Wine keeps one folder per prefix,
    /// /tmp/.wine-<uid>/server-<device>-<inode>, and the live server holds a write lock on its `lock`
    /// file. Only a few system calls, so it is cheap enough to poll.
    static func serverRunning(prefix: URL) -> Bool {
        var info = stat()
        guard stat(prefix.path, &info) == 0 else { return false }
        let folder = String(format: "/tmp/.wine-%u/server-%llx-%llx", getuid(),
                            UInt64(UInt32(bitPattern: info.st_dev)), UInt64(info.st_ino))
        let fd = open(folder + "/lock", O_RDWR | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var lock = flock()
        lock.l_type = Int16(F_WRLCK)
        lock.l_whence = Int16(SEEK_SET)
        guard fcntl(fd, F_GETLK, &lock) == 0 else {
            return FileManager.default.fileExists(atPath: folder + "/socket")
        }
        return lock.l_type != Int16(F_UNLCK)
    }


    /// Windows programs running now in one bottle, by process ID, leaving out Wine's own services.
    static func windowsProcesses(prefix: URL) -> Set<Int32> {
        let services = ["services.exe", "winedevice.exe", "plugplay.exe", "svchost.exe", "rpcss.exe",
                        "explorer.exe", "lsass.exe", "conhost.exe", "start.exe", "tabtip.exe", "wineserver"]
        let path = prefix.standardizedFileURL.path
        return Set(WineProcesses.all().filter { process in
            guard process.prefix == path else { return false }
            let program = (WineProcesses.arguments(of: process.pid).first ?? "").lowercased()
            return !services.contains { program.hasSuffix("\\" + $0) || program.hasSuffix("/" + $0) }
        }.map(\.pid))
    }

    /// Waits until the programs that started in this bottle after `before` have all closed (an
    /// installer and anything it launched), leaving programs already running (Steam) alone.
    static func waitForNewPrograms(prefix: URL, since before: Set<Int32>, timeout: TimeInterval = 3600) async {
        let deadline = Date().addingTimeInterval(timeout)
        try? await Task.sleep(for: .seconds(2))
        while Date() < deadline {
            if windowsProcesses(prefix: prefix).subtracting(before).isEmpty { return }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    static func waitForServer(_ wine: URL, prefix: URL, log: @escaping @Sendable (String) -> Void) async {
        await ProcessRunner.run(wineserver(for: wine), ["-w"], env: environment(prefix: prefix), onLine: log)
    }

    static func initPrefix(_ wine: URL, prefix: URL, log: @escaping @Sendable (String) -> Void) async throws {
        Paths.ensure(prefix)
        log("Creating Windows prefix (takes a minute)…")
        // Skip Wine's interactive "install Mono/Gecko?" dialogs; games that need .NET can add it from Setup.
        await run(wine, ["wineboot", "--init"], prefix: prefix, extraEnv: ["WINEDLLOVERRIDES": "mscoree,mshtml="], log: log)
        await waitForServer(wine, prefix: prefix, log: log)
        guard prefixReady(at: prefix) else { throw DecanterError("Prefix creation failed. See Activity for details.") }
        log("Prefix ready.")
    }

    /// Marks a prefix as already set up for `wine`. A prefix records which Wine last set it up (the date
    /// of that Wine's wine.inf, in .update-timestamp); a different Wine rebuilds the prefix's setup when
    /// it first runs. Moving a bottle between Decanter's Wine builds (a graphics switch to or from
    /// D3DMetal or DXMT) doesn't need that: the prefix is already complete, and the rebuild crashes
    /// (rundll32's "Program Error" and the Wine Debugger pop up) between CrossOver's Wine and Decanter's.
    static func markPrefixCurrent(_ prefix: URL, for wine: URL) {
        let inf = wine.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("share/wine/wine.inf")
        let stampFile = prefix.appendingPathComponent(".update-timestamp")
        guard let date = (try? FileManager.default.attributesOfItem(atPath: inf.path))?[.modificationDate] as? Date,
              let current = try? String(contentsOf: stampFile, encoding: .utf8),
              !current.hasPrefix("disable") else { return }       // never set up, or updates turned off by hand
        try? "\(Int(date.timeIntervalSince1970))\n".write(to: stampFile, atomically: true, encoding: .utf8)
    }

    /// Windows' text and interface scaling (dots per inch) with Retina mode on and off.
    static let retinaDPI = 192
    static let standardDPI = 96

    /// Renders programs at full Retina resolution instead of scaled-up points. Windows' scaling goes to
    /// 200% with it, so windows and text keep their size on screen instead of shrinking to half.
    /// Returns false if Wine couldn't write either setting.
    @discardableResult
    static func setRetina(_ wine: URL, prefix: URL, enabled: Bool, log: @escaping @Sendable (String) -> Void) async -> Bool {
        let mode = await run(wine, ["reg", "add", #"HKCU\Software\Wine\Mac Driver"#, "/v", "RetinaMode", "/t", "REG_SZ",
                                    "/d", enabled ? "y" : "n", "/f"], prefix: prefix, log: log)
        let dpi = await run(wine, ["reg", "add", #"HKCU\Control Panel\Desktop"#, "/v", "LogPixels", "/t", "REG_DWORD",
                                   "/d", String(enabled ? retinaDPI : standardDPI), "/f"], prefix: prefix, log: log)
        return mode == 0 && dpi == 0
    }

    // Steam forwards -cef-disable-gpu but drops --single-process, which its window also needs under
    // Wine on macOS. SteamCEFFix adds all of them to steamwebhelper.exe, so Steam gets no flags here.
    static let steamFlags: [String] = []

    // MARK: DXVK (DirectX 9 to 11 through Vulkan, which MoltenVK turns into Metal)

    static let dxvkDLLs = ["d3d9.dll", "d3d10core.dll", "d3d11.dll", "dxgi.dll"]

    static var dxvkInstalled: Bool { dxvkFolder(for: .x64) != nil }

    /// The folder of DXVK's 64-bit (x64) or 32-bit (x32) DLLs in the downloaded release.
    static func dxvkFolder(for arch: PEArch) -> URL? {
        let name = arch == .x64 ? "x64" : "x32"
        let items = FileManager.default.enumerator(at: Paths.dxvkDir, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        return items.first {
            $0.lastPathComponent == name && FileManager.default.fileExists(atPath: $0.appendingPathComponent("d3d11.dll").path)
        }
    }

    /// Downloads Gcenx's newest DXVK for macOS, preferring the build that isn't meant to be built into Wine.
    static func installDXVK(log: @escaping @Sendable (String) -> Void) async throws {
        let release = try await Net.release("Gcenx/DXVK-macOS")
        let archives = release.assets.filter { $0.name.hasSuffix(".tar.gz") }
        guard let archive = archives.first(where: { !$0.name.contains("builtin") }) ?? archives.first else {
            throw DecanterError("DXVK \(release.tag) has no build to download.")
        }
        let fm = FileManager.default
        try? fm.removeItem(at: Paths.dxvkDir)
        Paths.ensure(Paths.dxvkDir)
        let file = Paths.dxvkDir.appendingPathComponent(archive.name)
        log("Downloading \(archive.name)…")
        try await Net.download(archive.url, to: file)
        await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/tar"), ["-xzf", file.path, "-C", Paths.dxvkDir.path], onLine: log)
        try? fm.removeItem(at: file)
        guard dxvkInstalled else { throw DecanterError("DXVK didn't unpack correctly. Try again.") }
        log("DXVK \(release.tag) installed.")
    }
}

/// Whether a Windows program is 64-bit or 32-bit.
enum PEArch: String, Codable {
    case x86, x64, unknown

    /// Reads the machine type from a Windows program's headers: the "MZ" header gives where the
    /// "PE" header starts (a 32-bit little-endian offset at byte 60), and the machine type follows "PE\0\0".
    static func of(_ exe: URL) -> PEArch {
        guard let file = try? FileHandle(forReadingFrom: exe) else { return .unknown }
        defer { try? file.close() }
        func little(_ bytes: Data) -> UInt64 { bytes.reversed().reduce(0) { $0 << 8 | UInt64($1) } }
        guard let header = try? file.read(upToCount: 64), header.count == 64, header.starts(with: [0x4D, 0x5A]),
              (try? file.seek(toOffset: little(header.suffix(4)))) != nil,
              let pe = try? file.read(upToCount: 6), pe.count == 6, pe.starts(with: [0x50, 0x45]) else { return .unknown }
        switch little(pe.suffix(2)) {
        case 0x8664: return .x64
        case 0x14C: return .x86
        default: return .unknown
        }
    }
}
