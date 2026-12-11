import Foundation

/// Installing your own Windows applications (an .exe or .msi installer) into a bottle, and finding
/// what they installed so each app gets a tile.
enum ApplicationInstaller {
    enum Kind: Equatable {
        case exe, msi
    }

    static let fileExtensions = ["exe", "msi"]

    /// What kind of installer a file is, checked by its extension and its first bytes (an .exe must be
    /// a Windows program, an .msi a Windows Installer package). Nil for anything else.
    static func kind(of file: URL) -> Kind? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 8)) ?? Data()
        switch file.pathExtension.lowercased() {
        case "exe": return head.starts(with: Data("MZ".utf8)) ? .exe : nil
        case "msi": return head.starts(with: Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1])) ? .msi : nil
        default: return nil
        }
    }

    /// Wine's command for running an installer that's at `staged`.
    static func command(for kind: Kind, staged: URL) -> [String] {
        switch kind {
        case .exe: [staged.path]
        case .msi: ["msiexec", "/i", staged.path]
        }
    }

    /// A readable name for a new bottle from an installer's file name: "VLC" from
    /// "vlc-3.0.21-win64-setup.exe", "Notepad++ Installer x64.exe" → "Notepad++".
    static func suggestedName(for file: URL) -> String {
        let noise: Set<String> = ["setup", "installer", "install", "win64", "win32", "x64", "x86", "64bit", "32bit",
                                  "amd64", "windows", "win", "full", "offline", "online", "web", "release", "latest"]
        let words = file.deletingPathExtension().lastPathComponent
            .split(whereSeparator: { $0 == "-" || $0 == "_" || $0 == " " || $0 == "." })
            .map(String.init)
            .filter { word in
                !noise.contains(word.lowercased())
                    && !(word.first?.isNumber ?? false)                          // versions like 3.0.21
                    && !(word.lowercased().hasPrefix("v") && word.dropFirst().first?.isNumber == true)
            }
        let name = words.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard let first = name.first else { return "My App" }
        return first.uppercased() + name.dropFirst()
    }

    // MARK: Chromium-based apps

    /// Chromium-based apps (Electron and CEF apps) draw through a separate graphics
    /// process whose picture Wine's macOS driver can't show: a black or white window. Drawn with
    /// Chromium's own software renderer inside the main process, they show normally.
    static let chromiumSwitches = ["--use-angle=swiftshader", "--in-process-gpu", "--no-sandbox", "--disable-gpu-compositing"]

    /// True for an Electron or CEF app: resources/app.asar or Chromium's .pak files next to the
    /// program, or in an app-<version> folder beside it (apps that update themselves with Squirrel).
    static func isChromiumApp(_ executable: URL) -> Bool {
        let fm = FileManager.default
        let folder = executable.deletingLastPathComponent()
        func looksLikeChromium(_ dir: URL) -> Bool {
            fm.fileExists(atPath: dir.appendingPathComponent("resources/app.asar").path)
                || fm.fileExists(atPath: dir.appendingPathComponent("chrome_100_percent.pak").path)
                || fm.fileExists(atPath: dir.appendingPathComponent("libcef.dll").path)
        }
        if looksLikeChromium(folder) { return true }
        let versions = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix("app-") }
        return versions.contains { looksLikeChromium(folder.appendingPathComponent($0)) }
    }

    // MARK: Finding what was installed

    /// Everything that could identify an installed app, taken before and after an installer runs.
    struct Snapshot: Equatable {
        var shortcuts: Set<String>    // .lnk files, relative to drive_c
        var programs: Set<String>     // .exe files in Program Files, relative to drive_c
    }

    static func snapshot(prefix: URL) -> Snapshot {
        let driveC = prefix.appendingPathComponent("drive_c", isDirectory: true)
        return Snapshot(shortcuts: Set(shortcutFolders(driveC: driveC).flatMap { files(in: $0, ext: "lnk", depth: 4) }
                                        .map { relative($0, to: driveC) }),
                        programs: Set(programFolders(driveC: driveC).flatMap { files(in: $0, ext: "exe", depth: 4) }
                                        .map { relative($0, to: driveC) }))
    }

    /// The apps an installer added: from its new Start Menu and desktop shortcuts, or if it made none,
    /// from new programs in Program Files. Paths are relative to drive_c, like BottleProgram.path.
    static func newPrograms(prefix: URL, before: Snapshot) -> [(name: String, path: String)] {
        let driveC = prefix.appendingPathComponent("drive_c", isDirectory: true)
        let after = snapshot(prefix: prefix)
        var found: [(name: String, path: String)] = []
        func add(_ name: String, _ path: String) {
            guard !found.contains(where: { $0.path.lowercased() == path.lowercased() }),
                  !isHelper(path), FileManager.default.fileExists(atPath: driveC.appendingPathComponent(path).path)
            else { return }
            found.append((name, path))
        }
        for shortcut in after.shortcuts.subtracting(before.shortcuts).sorted() {
            guard let target = shortcutTarget(driveC.appendingPathComponent(shortcut)),
                  let path = driveCPath(fromWindows: target), path.lowercased().hasSuffix(".exe") else { continue }
            add((shortcut as NSString).lastPathComponent.replacingOccurrences(of: ".lnk", with: "", options: [.caseInsensitive]), path)
        }
        if found.isEmpty {
            // No shortcuts: the shallowest new programs, which is where an app's main .exe usually is.
            let added = after.programs.subtracting(before.programs)
            let shallowest = added.map { $0.split(separator: "/").count }.min()
            for path in added.sorted() where path.split(separator: "/").count == shallowest {
                add(((path as NSString).lastPathComponent as NSString).deletingPathExtension, path)
            }
        }
        return found
    }

    /// Uninstallers, updaters and crash reporters get no tile.
    static func isHelper(_ path: String) -> Bool {
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
        return ["unins", "uninst", "uninstall", "setup", "update", "updater", "crash", "report", "helper", "vc_redist", "dxsetup"]
            .contains { name.hasPrefix($0) || name.hasSuffix($0) }
    }

    /// "C:\Program Files\VLC\vlc.exe" → "Program Files/VLC/vlc.exe". Nil for other drives.
    static func driveCPath(fromWindows path: String) -> String? {
        let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "\" ").union(.whitespaces))
        guard trimmed.count > 3, trimmed.lowercased().hasPrefix("c:\\") else { return nil }
        let parts = trimmed.dropFirst(3).split(separator: "\\").map(String.init)
        guard !parts.isEmpty, !parts.contains("..") else { return nil }
        return parts.joined(separator: "/")
    }

    /// The program a Windows shortcut (.lnk, MS-SHLLINK) points at, from its LinkInfo local path.
    static func shortcutTarget(_ file: URL) -> String? {
        guard let data = try? Data(contentsOf: file), data.count >= 0x4C,
              data.u32(at: 0) == 0x4C else { return nil }
        let flags = data.u32(at: 0x14)
        var offset = 0x4C
        if flags & 0x1 != 0 {                                         // HasLinkTargetIDList
            offset += 2 + Int(data.u16(at: offset))
        }
        guard flags & 0x2 != 0, offset + 0x1C <= data.count else { return nil }   // HasLinkInfo
        let info = offset
        let headerSize = Int(data.u32(at: info + 4))
        let infoFlags = data.u32(at: info + 8)
        guard infoFlags & 0x1 != 0 else { return nil }                // VolumeIDAndLocalBasePath
        var base: String?
        if headerSize >= 0x24, info + 0x24 <= data.count {
            let unicodeOffset = Int(data.u32(at: info + 0x1C))
            if unicodeOffset > 0 { base = data.utf16String(at: info + unicodeOffset) }
        }
        if base == nil { base = data.cString(at: info + Int(data.u32(at: info + 0x10))) }
        let suffix = data.cString(at: info + Int(data.u32(at: info + 0x18))) ?? ""
        guard let local = base, !local.isEmpty else { return nil }
        return suffix.isEmpty ? local : (local.hasSuffix("\\") ? local : local + "\\") + suffix
    }

    // MARK: Helpers

    private static func shortcutFolders(driveC: URL) -> [URL] {
        var folders = [driveC.appendingPathComponent("ProgramData/Microsoft/Windows/Start Menu/Programs")]
        let users = driveC.appendingPathComponent("users")
        for user in (try? FileManager.default.contentsOfDirectory(atPath: users.path)) ?? [] where !user.hasPrefix(".") {
            folders.append(users.appendingPathComponent(user).appendingPathComponent("AppData/Roaming/Microsoft/Windows/Start Menu/Programs"))
            folders.append(users.appendingPathComponent(user).appendingPathComponent("Desktop"))
        }
        return folders
    }

    private static func programFolders(driveC: URL) -> [URL] {
        ["Program Files", "Program Files (x86)"].map { driveC.appendingPathComponent($0) }
    }

    private static func files(in folder: URL, ext: String, depth: Int) -> [URL] {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey],
                                                          options: [.skipsHiddenFiles]) else { return [] }
        var found: [URL] = []
        for case let url as URL in walker {
            if walker.level > depth { walker.skipDescendants(); continue }
            // Don't follow links (Wine links some folders out to the Mac).
            if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { walker.skipDescendants(); continue }
            if url.pathExtension.lowercased() == ext { found.append(url) }
        }
        return found
    }

    private static func relative(_ url: URL, to root: URL) -> String {
        String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1))
    }
}

private extension Data {
    func u16(at offset: Int) -> UInt16 {
        guard offset >= 0, offset + 2 <= count else { return 0 }
        return UInt16(self[startIndex + offset]) | UInt16(self[startIndex + offset + 1]) << 8
    }
    func u32(at offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= count else { return 0 }
        return (0..<4).reduce(UInt32(0)) { $0 | UInt32(self[startIndex + offset + $1]) << (8 * UInt32($1)) }
    }
    func cString(at offset: Int) -> String? {
        guard offset > 0, offset < count else { return nil }
        let bytes = self[(startIndex + offset)...].prefix { $0 != 0 }
        return String(decoding: bytes, as: UTF8.self)
    }
    func utf16String(at offset: Int) -> String? {
        guard offset > 0, offset < count else { return nil }
        var units: [UInt16] = []
        var at = offset
        while at + 1 < count { let unit = u16(at: at); if unit == 0 { break }; units.append(unit); at += 2 }
        return String(decoding: units, as: UTF16.self)
    }
}
