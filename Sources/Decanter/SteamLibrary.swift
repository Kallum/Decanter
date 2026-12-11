import Foundation

/// A game Steam has fully installed in a Steam bottle.
struct SteamGame: Equatable, Sendable {
    let appID: String
    let name: String
    /// Folder name under steamapps/common.
    var installDir: String { folder.lastPathComponent }
    /// The game's own folder (…/steamapps/common/<installdir>) on this Mac.
    let folder: URL
}

/// Reads the games a Steam bottle's Steam client has installed, from Steam's own library files
/// (steamapps/libraryfolders.vdf and steamapps/appmanifest_<appid>.acf). Games are launched through
/// Steam (steam://rungameid/<appid>), never by running their .exe directly, so Steam's login, DRM,
/// overlay and Steamworks keep working. Decanter only reads Steam's files; it never changes them.
enum SteamLibrary {
    /// Steam tools that show up as installed apps but aren't games.
    private static let hiddenAppIDs: Set<String> = ["228980"]   // Steamworks Common Redistributables
    private static let hiddenNamePrefixes = ["Steamworks", "Proton", "Steam Linux Runtime"]

    // MARK: Finding games

    /// Fully installed games in every library folder this Steam knows about, sorted by name.
    /// `steamPath` is steam.exe's path inside drive_c ("Program Files (x86)/Steam/steam.exe").
    static func installedGames(prefix: URL, steamPath: String) -> [SteamGame] {
        var seen = Set<String>()
        var games: [SteamGame] = []
        for library in libraryFolders(prefix: prefix, steamPath: steamPath) {
            let steamapps = library.appendingPathComponent("steamapps", isDirectory: true)
            for manifest in manifests(in: steamapps) {
                guard let text = try? String(contentsOf: manifest, encoding: .utf8),
                      let state = VDF.parse(text)?["AppState"]?.object,
                      let appID = state["appid"]?.string, !appID.isEmpty, appID.allSatisfy(\.isNumber),
                      let name = state["name"]?.string, !name.isEmpty,
                      let installDir = state["installdir"]?.string, isSafeFolderName(installDir),
                      let flags = state["StateFlags"]?.string.flatMap({ Int($0) }), flags & 4 != 0,
                      !hiddenAppIDs.contains(appID),
                      !hiddenNamePrefixes.contains(where: { name.hasPrefix($0) }),
                      seen.insert(appID).inserted
                else { continue }
                let folder = steamapps.appendingPathComponent("common", isDirectory: true)
                    .appendingPathComponent(installDir, isDirectory: true)
                games.append(SteamGame(appID: appID, name: name, folder: folder))
            }
        }
        return games.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Steam's own folder plus every library listed in libraryfolders.vdf that exists on this Mac.
    static func libraryFolders(prefix: URL, steamPath: String) -> [URL] {
        guard let steamFolder = steamFolder(prefix: prefix, steamPath: steamPath) else { return [] }
        var folders = [steamFolder]
        let listing = steamFolder.appendingPathComponent("steamapps/libraryfolders.vdf")
        if let text = try? String(contentsOf: listing, encoding: .utf8),
           let libraries = VDF.parse(text)?["libraryfolders"]?.object {
            for key in libraries.keys.sorted() {
                guard let path = libraries[key]?.object?["path"]?.string,
                      let folder = macURL(forWindowsPath: path, prefix: prefix) else { continue }
                if !folders.contains(where: { $0.standardizedFileURL.resolvingSymlinksInPath() == folder.standardizedFileURL.resolvingSymlinksInPath() }) {
                    folders.append(folder)
                }
            }
        }
        return folders.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Changes whenever a game is installed, updated or removed (used to decide when to look again).
    static func signature(prefix: URL, steamPath: String) -> String {
        libraryFolders(prefix: prefix, steamPath: steamPath).map { library in
            manifests(in: library.appendingPathComponent("steamapps", isDirectory: true)).map { manifest in
                let date = (try? manifest.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                return "\(manifest.lastPathComponent)@\(date?.timeIntervalSince1970 ?? 0)"
            }.joined(separator: ",")
        }.joined(separator: ";")
    }

    private static func manifests(in steamapps: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: steamapps.path)) ?? []
        return names.filter { $0.hasPrefix("appmanifest_") && $0.hasSuffix(".acf") }.sorted()
            .map { steamapps.appendingPathComponent($0) }
    }

    private static func steamFolder(prefix: URL, steamPath: String) -> URL? {
        let program = BottleProgram(name: "Steam", path: steamPath)
        return program.executableURL(prefix: prefix)?.deletingLastPathComponent()
    }

    /// "D:\\Games\\SteamLibrary" → <prefix>/dosdevices/d:/Games/SteamLibrary, following Wine's drive links.
    static func macURL(forWindowsPath path: String, prefix: URL) -> URL? {
        let parts = path.split(whereSeparator: { $0 == "\\" || $0 == "/" }).map(String.init)
        guard let drive = parts.first, drive.count == 2, drive.last == ":", drive.first?.isLetter == true,
              !parts.dropFirst().contains(where: { $0 == ".." || $0 == "." }) else { return nil }
        let root = prefix.appendingPathComponent("dosdevices", isDirectory: true)
            .appendingPathComponent(drive.lowercased(), isDirectory: true)
        return parts.dropFirst().reduce(root) { $0.appendingPathComponent($1, isDirectory: true) }.resolvingSymlinksInPath()
    }

    private static func isSafeFolderName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\\")
    }

    // MARK: Icons

    /// The game's main .exe, used only for its icon: one that has an icon, preferring the .exe named
    /// like the game, else the largest (an Unreal game's …/Binaries/Win64/<Name>-Win64-Shipping.exe,
    /// say). Skips crash reporters, installers, redistributables and Unreal's own Engine folder.
    /// Looks up to five folders deep.
    static func iconExecutable(in folder: URL,
                               hasIcon: (URL) -> Bool = { WindowsIconExtractor.pngIcon(from: $0) != nil }) -> URL? {
        let skipNames = ["crash", "unins", "setup", "redist", "vcredist", "vc_", "dxsetup", "prereq", "dotnet",
                         "report", "helper", "easyanticheat", "battleye", "cefprocess", "webhelper", "updater"]
        let skipFolders: Set<String> = ["engine", "_commonredist", "commonredist", "redist", "directx", "support", "__installer"]
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey, .isDirectoryKey],
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return nil }
        var candidates: [(url: URL, size: Int)] = []
        for case let url as URL in walker {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isDirectoryKey])
            if values?.isDirectory == true {
                if walker.level >= 5 || skipFolders.contains(url.lastPathComponent.lowercased()) { walker.skipDescendants() }
                continue
            }
            let name = url.lastPathComponent.lowercased()
            guard name.hasSuffix(".exe"), !skipNames.contains(where: { name.contains($0) }),
                  values?.isRegularFile == true else { continue }
            candidates.append((url, values?.fileSize ?? 0))
        }
        let withIcons = candidates.filter { hasIcon($0.url) }
        let wanted = simplified(folder.lastPathComponent)
        if let named = withIcons.first(where: { simplified($0.url.deletingPathExtension().lastPathComponent) == wanted }) {
            return named.url
        }
        return withIcons.max { $0.size < $1.size }?.url
    }

    /// The small icon Steam itself caches for a game (appcache/librarycache/<appid>/<hash>.jpg), used
    /// when no .exe has one. Returned as a path inside drive_c.
    static func cachedIcon(appID: String, prefix: URL, steamPath: String) -> String? {
        guard let steam = steamFolder(prefix: prefix, steamPath: steamPath) else { return nil }
        let folder = steam.appendingPathComponent("appcache/librarycache/\(appID)", isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        guard let name = names.first(where: { $0.hasSuffix(".jpg") && $0.count == 44 && $0.prefix(40).allSatisfy(\.isHexDigit) })
        else { return nil }
        return drivePath(of: folder.appendingPathComponent(name), prefix: prefix)
    }

    private static func simplified(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    // MARK: Tiles

    /// Updates a bottle's programs to match Steam's installed games: adds a tile for each new game,
    /// refreshes existing ones (keeping their ID and position, so launchers and layout stay put) and
    /// removes tiles for games Steam no longer has. Other programs are left as they are.
    static func merge(_ games: [SteamGame], into programs: [BottleProgram], steamPath: String, prefix: URL) -> [BottleProgram] {
        let installed = Dictionary(uniqueKeysWithValues: games.map { ($0.appID, $0) })
        var result: [BottleProgram] = []
        var placed = Set<String>()
        for program in programs {
            guard let appID = program.steamAppID else { result.append(program); continue }
            guard let game = installed[appID], placed.insert(appID).inserted else { continue }
            result.append(tile(for: game, steamPath: steamPath, prefix: prefix, keeping: program))
        }
        for game in games where placed.insert(game.appID).inserted {
            result.append(tile(for: game, steamPath: steamPath, prefix: prefix, keeping: nil))
        }
        return result
    }

    private static func tile(for game: SteamGame, steamPath: String, prefix: URL, keeping existing: BottleProgram?) -> BottleProgram {
        var program = existing ?? BottleProgram(name: game.name, path: steamPath)
        program.name = game.name
        program.path = steamPath
        // -silent: if Steam isn't open yet, it starts in the menu bar without its window, then runs the game.
        program.arguments = ["-silent", "steam://rungameid/\(game.appID)"]
        program.isLauncher = false
        program.recipeID = nil
        program.steamAppID = game.appID
        program.steamInstallDir = game.installDir
        // Only the icon comes from the game's .exe; the game itself is always started by Steam.
        program.iconPath = iconExecutable(in: game.folder).flatMap { drivePath(of: $0, prefix: prefix) }
            ?? cachedIcon(appID: game.appID, prefix: prefix, steamPath: steamPath)
        return program
    }

    /// A file's path inside drive_c ("Program Files (x86)/…"), or nil if it's elsewhere.
    private static func drivePath(of file: URL, prefix: URL) -> String? {
        let drive = prefix.appendingPathComponent("drive_c", isDirectory: true).resolvingSymlinksInPath().path + "/"
        let path = file.resolvingSymlinksInPath().path
        guard path.hasPrefix(drive) else { return nil }
        return String(path.dropFirst(drive.count))
    }
}

/// Valve's KeyValues text format ("key" "value" / "key" { … }), as used in Steam's .vdf and .acf files.
enum VDF: Equatable, Sendable {
    case string(String)
    case object([String: VDF])

    var string: String? { if case .string(let value) = self { value } else { nil } }
    var object: [String: VDF]? { if case .object(let value) = self { value } else { nil } }

    static func parse(_ text: String) -> [String: VDF]? {
        var tokens = Tokens(Array(text.unicodeScalars))
        return parseObject(&tokens, topLevel: true)
    }

    private static func parseObject(_ tokens: inout Tokens, topLevel: Bool) -> [String: VDF]? {
        var object: [String: VDF] = [:]
        while let token = tokens.next() {
            switch token {
            case .close: return topLevel ? nil : object
            case .open: return nil
            case .text(let key):
                switch tokens.next() {
                case .text(let value)?: object[key] = .string(value)
                case .open?:
                    guard let child = parseObject(&tokens, topLevel: false) else { return nil }
                    object[key] = .object(child)
                default: return nil
                }
            }
        }
        return topLevel ? object : nil
    }

    private enum Token { case text(String), open, close }

    private struct Tokens {
        let scalars: [Unicode.Scalar]
        var index = 0
        init(_ scalars: [Unicode.Scalar]) { self.scalars = scalars }

        mutating func next() -> Token? {
            while index < scalars.count {
                let c = scalars[index]
                if c == "/" && index + 1 < scalars.count && scalars[index + 1] == "/" {      // comment
                    while index < scalars.count && scalars[index] != "\n" { index += 1 }
                } else if CharacterSet.whitespacesAndNewlines.contains(c) {
                    index += 1
                } else { break }
            }
            guard index < scalars.count else { return nil }
            let c = scalars[index]
            index += 1
            if c == "{" { return .open }
            if c == "}" { return .close }
            var text = String.UnicodeScalarView()
            if c == "\"" {
                while index < scalars.count && scalars[index] != "\"" {
                    if scalars[index] == "\\" && index + 1 < scalars.count {
                        index += 1
                        switch scalars[index] {
                        case "n": text.append("\n")
                        case "t": text.append("\t")
                        default: text.append(scalars[index])
                        }
                    } else {
                        text.append(scalars[index])
                    }
                    index += 1
                }
                index += 1   // closing quote
            } else {
                text.append(c)
                while index < scalars.count, !CharacterSet.whitespacesAndNewlines.contains(scalars[index]),
                      scalars[index] != "{", scalars[index] != "}", scalars[index] != "\"" {
                    text.append(scalars[index]); index += 1
                }
            }
            return .text(String(text))
        }
    }
}
