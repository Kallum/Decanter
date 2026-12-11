import Foundation

enum Graphics: String, Codable, CaseIterable, Identifiable {
    case d3dmetal, dxmt, dxvk, wined3d                // listed in this order: D3DMetal first, WineD3D last
    var id: String { rawValue }
    var label: String {
        switch self {
        case .d3dmetal: "Metal (Apple D3DMetal, DirectX 11–12)"
        case .dxmt: "Metal (DXMT, DirectX 10–11)"
        case .dxvk: "Vulkan/Metal (DXVK, faster for DirectX 10–11)"
        case .wined3d: "OpenGL (WineD3D, most compatible)"
        }
    }
    var shortLabel: String {
        switch self {
        case .d3dmetal: "D3DMetal"
        case .dxmt: "DXMT"
        case .dxvk: "DXVK"
        case .wined3d: "WineD3D"
        }
    }
    /// Shown under the setting.
    var note: String {
        switch self {
        case .d3dmetal: "Apple's DirectX 11 and 12 to Metal. Best for newer games."
        case .dxmt: "Open-source DirectX 10 and 11 to Metal. Try it when a DirectX 11 game misbehaves on D3DMetal. No DirectX 12."
        case .dxvk: "Faster DirectX 10 and 11 through Vulkan and Metal."
        case .wined3d: "Most compatible. Many newer DirectX 11 games run better on D3DMetal or DXVK."
        }
    }
    /// Runs in a copy of the CrossOver-based engine (D3DMetal's, or DXMT's copy of it).
    var usesCrossOverEngine: Bool { self == .d3dmetal || self == .dxmt }
}

/// A cap on games' frame rate, to save power and heat. Applied by D3DMetal (D3DM_MAX_FPS) and
/// DXVK (DXVK_FRAME_RATE); Wine's own WineD3D has no cap.
enum FrameRateLimit: Int, Codable, CaseIterable, Identifiable, Sendable {
    case off = 0, fps30 = 30, fps60 = 60, fps120 = 120
    var id: Int { rawValue }
    var label: String { self == .off ? "Off" : "\(rawValue) fps" }
}

extension Graphics {
    /// Whether this graphics option can cap the frame rate.
    var supportsFrameRateLimit: Bool { self == .d3dmetal || self == .dxvk }
    /// Whether games can use DLSS (through MetalFX) with this graphics option.
    var supportsDLSS: Bool { self == .d3dmetal || self == .dxmt }
}

/// The Windows version Wine reports to programs in a bottle. This only changes what Wine tells
/// applications; it is not a Windows installation and doesn't guarantee compatibility.
enum WindowsVersion: String, Codable, CaseIterable, Identifiable, Sendable {
    case win8, win81, win10, win11

    var id: String { rawValue }

    var label: String {
        switch self {
        case .win8: "Windows 8"
        case .win81: "Windows 8.1"
        case .win10: "Windows 10"
        case .win11: "Windows 11"
        }
    }

    static let `default` = WindowsVersion.win10
}

/// What a bottle was made for. Launcher bottles hold the launcher and every game it installs.
enum BottleKind: Codable, Hashable, Sendable {
    /// An empty, general-purpose environment for any Windows applications.
    case general
    /// Created by an Install-catalogue recipe (e.g. "steam").
    case launcher(recipeID: String)
}

/// Persisted lifecycle state. `creating` means prefix setup hasn't finished (or was interrupted).
enum BottleState: String, Codable, Sendable {
    case creating, ready
}

/// A Windows program Decanter knows how to start in a bottle (a launcher such as Steam, or an app).
struct BottleProgram: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    /// Location inside the bottle's C: drive with forward slashes, e.g. "Program Files (x86)/Steam/steam.exe".
    var path: String
    var arguments: [String] = []
    /// The launcher a catalogue recipe installed (its games belong to this bottle).
    var isLauncher = false
    /// The catalogue recipe that installed it, if any.
    var recipeID: String?
    /// Optional freeform position in the bottle's Finder-like app space.
    var desktopPosition: BottleProgramPosition? = nil
    /// A game found in this bottle's Steam library. It's started through Steam
    /// (steam.exe steam://rungameid/<appid>), never by running its own .exe.
    var steamAppID: String? = nil
    /// The Steam game's folder name under steamapps/common, used to tell when the game has closed.
    var steamInstallDir: String? = nil
    /// Where the tile's icon comes from (inside drive_c), when it isn't the program's own file,
    /// e.g. a Steam game's .exe while the program itself is steam.exe.
    var iconPath: String? = nil

    /// The program's file, or nil if `path` could point outside the bottle's C: drive.
    func executableURL(prefix: URL) -> URL? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !path.hasPrefix("/"), !path.contains("\\"), !parts.isEmpty,
              !parts.contains(where: { $0 == ".." || $0 == "." }) else { return nil }
        return parts.reduce(prefix.appendingPathComponent("drive_c", isDirectory: true)) { $0.appendingPathComponent($1) }
    }

    /// The file the program's icon is taken from: `iconPath` if it's set and exists, else the program.
    func iconURL(prefix: URL) -> URL? {
        if let iconPath, let url = BottleProgram(name: name, path: iconPath).executableURL(prefix: prefix),
           FileManager.default.fileExists(atPath: url.path) { return url }
        return executableURL(prefix: prefix)
    }
}

struct BottleProgramPosition: Codable, Hashable, Sendable {
    var x: Double
    var y: Double
}

/// One independent Wine prefix plus its settings.
///
/// `id` is permanent and names the bottle's folder; `displayName` is only shown to the user, so
/// renaming never moves the prefix or breaks anything installed in it.
struct Bottle: Codable, Identifiable, Hashable, Sendable {
    static let currentSchemaVersion = 1

    var schemaVersion = Bottle.currentSchemaVersion
    let id: UUID
    var displayName: String
    var kind: BottleKind
    var windowsVersion: WindowsVersion
    var state: BottleState
    var graphics: Graphics
    /// Extra environment variables for every program started in this bottle.
    var environment: [String: String]
    /// DLL name → Wine override mode (e.g. "d3d11": "native,builtin").
    var dllOverrides: [String: String]
    /// A specific wine binary for this bottle; nil uses Decanter's Wine.
    var customWinePath: String?
    /// Launchers and applications installed in this bottle that Decanter can start.
    var programs: [BottleProgram] = []
    /// Runtimes installed with Install Dependencies.
    var dependencies: [Dependency] = []
    /// Cap on games' frame rate in this bottle.
    var frameRateLimit: FrameRateLimit = .off
    /// Programs draw at the screen's full Retina resolution (with Windows scaling at 200%) instead of
    /// being drawn at half resolution and scaled up.
    var retinaMode: Bool = false
    /// DLSS in games, run by Apple's MetalFX upscaler (D3DMetal only).
    var dlss: Bool = false
    /// Apple's Metal performance HUD (frame rate, GPU time) over games.
    var metalHUD: Bool = false
    /// Mach-semaphore synchronisation (MSync, with ESync as its fallback): usually faster, lower CPU use.
    var msync: Bool = true
    let createdAt: Date
    var updatedAt: Date

    init(id: UUID = UUID(), displayName: String, kind: BottleKind = .general,
         windowsVersion: WindowsVersion = .default, state: BottleState = .creating,
         graphics: Graphics = .wined3d, environment: [String: String] = [:],
         dllOverrides: [String: String] = [:], customWinePath: String? = nil, now: Date = Date()) {
        self.id = id
        self.displayName = displayName
        self.kind = kind
        self.windowsVersion = windowsVersion
        self.state = state
        self.graphics = graphics
        self.environment = environment
        self.dllOverrides = dllOverrides
        self.customWinePath = customWinePath
        self.createdAt = Bottle.wholeSeconds(now)
        self.updatedAt = Bottle.wholeSeconds(now)
    }

    /// Metadata stores ISO-8601 dates (whole seconds), so keep in-memory values identical to what reloads.
    static func wholeSeconds(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }

    // Optional settings fall back to defaults so files from older versions still load.
    // Identity fields (id, name, kind, Windows version) must be present and valid.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        id = try c.decode(UUID.self, forKey: .id)
        displayName = try c.decode(String.self, forKey: .displayName)
        kind = try c.decode(BottleKind.self, forKey: .kind)
        windowsVersion = try c.decode(WindowsVersion.self, forKey: .windowsVersion)
        state = try c.decodeIfPresent(BottleState.self, forKey: .state) ?? .creating
        graphics = try c.decodeIfPresent(Graphics.self, forKey: .graphics) ?? .wined3d
        environment = try c.decodeIfPresent([String: String].self, forKey: .environment) ?? [:]
        dllOverrides = try c.decodeIfPresent([String: String].self, forKey: .dllOverrides) ?? [:]
        customWinePath = try c.decodeIfPresent(String.self, forKey: .customWinePath)
        programs = try c.decodeIfPresent([BottleProgram].self, forKey: .programs) ?? []
        dependencies = (try? c.decodeIfPresent([Dependency].self, forKey: .dependencies)) ?? []
        frameRateLimit = (try? c.decodeIfPresent(FrameRateLimit.self, forKey: .frameRateLimit)) ?? .off
        retinaMode = (try? c.decodeIfPresent(Bool.self, forKey: .retinaMode)) ?? false
        dlss = (try? c.decodeIfPresent(Bool.self, forKey: .dlss)) ?? false
        metalHUD = (try? c.decodeIfPresent(Bool.self, forKey: .metalHUD)) ?? false
        msync = (try? c.decodeIfPresent(Bool.self, forKey: .msync)) ?? true
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }

    /// Trims and checks a user-typed name. Names are never used in file paths.
    static func validatedName(_ raw: String) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw BottleError.invalidName("Enter a name for the bottle.") }
        guard name.count <= 64 else { throw BottleError.invalidName("Bottle names can be at most 64 characters.") }
        guard !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw BottleError.invalidName("Bottle names can't contain line breaks or control characters.")
        }
        return name
    }
}

enum BottleError: LocalizedError, Equatable {
    case invalidName(String)
    case duplicateName(String)
    case notFound(UUID)
    case damaged(String)
    case invalidSetting(String)
    case busy
    case setupIncomplete
    case wineFailed(String)
    case notInstallable(String)
    case programMissing(String)

    var errorDescription: String? {
        switch self {
        case .invalidName(let why): why
        case .duplicateName(let name): "A bottle named “\(name)” already exists."
        case .notFound: "That bottle no longer exists."
        case .damaged(let why): why
        case .invalidSetting(let why): why
        case .busy: "This bottle is busy with another task. Try again when it finishes."
        case .setupIncomplete: "This bottle hasn't finished setting up. Finish setup first."
        case .wineFailed(let why): why
        case .notInstallable(let name): "\(name) can't be installed by Decanter yet."
        case .programMissing(let name): "\(name) isn't installed in this bottle any more."
        }
    }
}

/// A bottle folder whose metadata couldn't be read. It is reported, never deleted automatically.
struct DamagedBottle: Identifiable, Hashable, Sendable {
    let directory: URL
    let reason: String
    var id: String { directory.lastPathComponent }
}

/// Reads and writes bottle metadata. Layout under `root`:
///
///     <uuid>/bottle.json   metadata (this type)
///     <uuid>/prefix/       the Wine prefix (WINEPREFIX)
///
/// Writes are atomic. Nothing here deletes a prefix.
struct BottleStore: Sendable {
    static let metadataFile = "bottle.json"
    static let prefixFolder = "prefix"

    let root: URL

    static var standard: BottleStore { BottleStore(root: Paths.bottles) }

    struct Listing: Sendable {
        var bottles: [Bottle] = []
        var damaged: [DamagedBottle] = []
    }

    func directory(for id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func prefixURL(for id: UUID) -> URL {
        directory(for: id).appendingPathComponent(Self.prefixFolder, isDirectory: true)
    }

    private func metadataURL(for id: UUID) -> URL {
        directory(for: id).appendingPathComponent(Self.metadataFile)
    }

    /// Every bottle folder under `root`. Folders not named by a UUID are ignored.
    func list() -> Listing {
        let fm = FileManager.default
        var listing = Listing()
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                options: [.skipsHiddenFiles])) ?? []
        for dir in dirs {
            guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                  let id = UUID(uuidString: dir.lastPathComponent) else { continue }
            do {
                listing.bottles.append(try load(id))
            } catch {
                listing.damaged.append(DamagedBottle(directory: dir, reason: error.localizedDescription))
            }
        }
        listing.bottles.sort { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        listing.damaged.sort { $0.id < $1.id }
        return listing
    }

    func load(_ id: UUID) throws -> Bottle {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory(for: id).path) else { throw BottleError.notFound(id) }
        guard let data = fm.contents(atPath: metadataURL(for: id).path) else {
            throw BottleError.damaged("The bottle's settings file (\(Self.metadataFile)) is missing.")
        }
        let bottle: Bottle
        do {
            bottle = try Self.decoder.decode(Bottle.self, from: data)
        } catch {
            throw BottleError.damaged("The bottle's settings file can't be read.")
        }
        guard bottle.id == id else {
            throw BottleError.damaged("The bottle's settings file belongs to a different bottle.")
        }
        guard bottle.schemaVersion <= Bottle.currentSchemaVersion else {
            throw BottleError.damaged("This bottle was made by a newer version of Decanter.")
        }
        return bottle
    }

    /// Creates the bottle's folder and metadata (state `creating`). The prefix itself is set up separately.
    @discardableResult
    func create(name: String, windowsVersion: WindowsVersion = .default, kind: BottleKind = .general,
                customWinePath: String? = nil) throws -> Bottle {
        let name = try Bottle.validatedName(name)
        try ensureUnique(name, except: nil)
        let bottle = Bottle(displayName: name, kind: kind, windowsVersion: windowsVersion, customWinePath: customWinePath)
        let fm = FileManager.default
        let dir = directory(for: bottle.id)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        do {
            try write(bottle)
        } catch {
            // Only undo what this call made: the folder is brand new and still empty.
            if (try? fm.contentsOfDirectory(atPath: dir.path))?.isEmpty == true { try? fm.removeItem(at: dir) }
            throw error
        }
        return bottle
    }

    /// Changes only the display name; the folder and prefix stay where they are.
    @discardableResult
    func rename(_ id: UUID, to newName: String) throws -> Bottle {
        var bottle = try load(id)
        let name = try Bottle.validatedName(newName)
        try ensureUnique(name, except: id)
        bottle.displayName = name
        return try update(bottle)
    }

    /// Saves changed settings for an existing bottle.
    @discardableResult
    func update(_ bottle: Bottle, now: Date = Date()) throws -> Bottle {
        guard FileManager.default.fileExists(atPath: directory(for: bottle.id).path) else {
            throw BottleError.notFound(bottle.id)
        }
        var b = bottle
        b.displayName = try Bottle.validatedName(b.displayName)
        try BottleRuntime.validate(b)
        b.schemaVersion = Bottle.currentSchemaVersion
        b.updatedAt = Bottle.wholeSeconds(now)
        try write(b)
        return b
    }

    /// Permanently removes the bottle folder, including its prefix and all installed programs.
    func delete(_ id: UUID) throws {
        let dir = directory(for: id)
        guard FileManager.default.fileExists(atPath: dir.path) else { throw BottleError.notFound(id) }
        try FileManager.default.removeItem(at: dir)
    }

    private func ensureUnique(_ name: String, except id: UUID?) throws {
        let clash = list().bottles.contains {
            $0.id != id && $0.displayName.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        if clash { throw BottleError.duplicateName(name) }
    }

    private func write(_ bottle: Bottle) throws {
        try Self.encoder.encode(bottle).write(to: metadataURL(for: bottle.id), options: .atomic)
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
