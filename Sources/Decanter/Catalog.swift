import Foundation

/// One entry in the Install catalogue. Adding a launcher means adding data here; the UI doesn't change.
struct InstallerRecipe: Identifiable, Hashable, Sendable {
    enum Category: String, CaseIterable, Sendable {
        case gameStore, publisher, gameLauncher, libraryManager

        var title: String {
            switch self {
            case .gameStore: "Game Stores"
            case .publisher: "Publisher Launchers"
            case .gameLauncher: "Game Launchers"
            case .libraryManager: "Library Managers"
            }
        }
    }

    /// How far Decanter's support goes. Only `available` means implemented *and* tested on Apple Silicon.
    enum Support: Int, Comparable, Sendable {
        case available, experimental, planned, unsupported

        static func < (a: Support, b: Support) -> Bool { a.rawValue < b.rawValue }

        var label: String {
            switch self {
            case .available: "Available"
            case .experimental: "Experimental"
            case .planned: "Planned"
            case .unsupported: "Unsupported"
            }
        }

        var canInstall: Bool { self == .available || self == .experimental }

        /// Stars on the Install page, from how far Decanter's support goes (not user reviews).
        var stars: Int {
            switch self {
            case .available: 4
            case .experimental: 3
            case .planned: 0
            case .unsupported: 1
            }
        }

        /// The words beside the stars.
        var rating: String {
            switch self {
            case .available: "Runs Well"
            case .experimental: "Experimental"
            case .planned: "Coming Later"
            case .unsupported: "Won't Run"
            }
        }
    }

    /// Everything needed to install a launcher into its own bottle and start it afterwards.
    struct InstallPlan: Hashable, Sendable {
        /// Official download, always HTTPS.
        let installerURL: URL
        let installerFileName: String
        /// Switches for the installer. Empty runs the publisher's own setup window, which you click through.
        let installerArguments: [String]
        /// Lowest version the launcher supports; new bottles are created with it.
        let windowsVersion: WindowsVersion
        /// Where the launcher ends up, inside the bottle's C: drive.
        let launcherPath: String
        let launchArguments: [String]
        /// Extra Windows components to install first (none needed so far).
        let dependencies: [String]
        /// Name for the new bottle (a number is added if it's taken).
        let bottleName: String
        /// Graphics backend the bottle switches to once the launcher is installed.
        var graphics: Graphics = .wined3d
    }

    let id: String
    let name: String
    let category: Category
    let support: Support
    /// One line shown in the list.
    let summary: String
    /// What works, what doesn't and why.
    let compatibilityNote: String
    /// Games this launcher sells or runs, for search. Not a claim that they work under Wine.
    let games: [String]
    /// Short text for the generated icon tile (Decanter doesn't ship other companies' logos).
    let monogram: String
    /// Icon tile hue, 0–1.
    let hue: Double
    let install: InstallPlan?

    /// Every launcher bottle keeps its launcher and the games it installs together.
    var bottleBehaviour: String {
        "Creates its own bottle. \(name) and every game you install through it stay in that bottle."
    }
}

enum Catalog {
    static let steamRecipeID = "steam"

    static let recipes: [InstallerRecipe] = [
        // MARK: Game stores
        .init(id: steamRecipeID, name: "Steam", category: .gameStore, support: .experimental,
              summary: "Valve's PC game store and launcher.",
              compatibilityNote: "Decanter installs Windows Steam into its own bottle and opens Steam windows directly on the macOS desktop. A helper shim configures Steam's Chromium UI for software rendering and single-process mode to avoid Wine's black-window issue. Steam sign-in and game downloads still need verification on the target Mac. Games with kernel-level anti-cheat won't run.",
              games: [], monogram: "St", hue: 0.60,
              install: .init(
                  installerURL: URL(string: "https://cdn.cloudflare.steamstatic.com/client/installer/SteamSetup.exe")!,
                  installerFileName: "SteamSetup.exe",
                  installerArguments: [],                   // shows Steam Setup
                  // Steam for Windows has required Windows 10 or later since 2024.
                  windowsVersion: .win10,
                  launcherPath: "Program Files (x86)/Steam/steam.exe",
                  launchArguments: Wine.steamFlags,
                  dependencies: [],
                  bottleName: "Steam",
                  // Most current Steam games are DirectX 11 or 12 (Unity, Unreal): D3DMetal runs both on Metal.
                  graphics: .d3dmetal)),
        .init(id: "epic", name: "Epic Games Store", category: .gameStore, support: .planned,
              summary: "Epic's PC game store and launcher.",
              compatibilityNote: "Not implemented yet. Some Epic games use anti-cheat that blocks Wine.",
              games: ["Fortnite", "Unreal"], monogram: "Ep", hue: 0.0, install: nil),
        .init(id: "gog", name: "GOG Galaxy", category: .gameStore, support: .planned,
              summary: "GOG's launcher for its DRM-free store.",
              compatibilityNote: "Not implemented yet. Many GOG games also have standalone installers that don't need Galaxy.",
              games: ["The Witcher", "Cyberpunk 2077"], monogram: "G", hue: 0.78, install: nil),
        .init(id: "amazon", name: "Amazon Games", category: .gameStore, support: .planned,
              summary: "Launcher for Amazon's PC games and Prime Gaming.",
              compatibilityNote: "Not implemented yet.",
              games: ["Prime Gaming"], monogram: "Am", hue: 0.09, install: nil),
        .init(id: "itch", name: "itch.io", category: .gameStore, support: .planned,
              summary: "The itch.io app for independent games.",
              compatibilityNote: "Not implemented yet. Many itch.io games also offer a macOS version; check the game's page first.",
              games: ["indie"], monogram: "it", hue: 0.97, install: nil),
        .init(id: "msstore", name: "Microsoft Store", category: .gameStore, support: .unsupported,
              summary: "Microsoft's Windows store and Xbox PC app.",
              compatibilityNote: "Store apps (UWP), Gaming Services and Store licensing don't run under Wine, so Decanter doesn't support them.",
              games: ["Game Pass", "Xbox"], monogram: "MS", hue: 0.33, install: nil),

        // MARK: Publisher launchers
        .init(id: "battlenet", name: "Battle.net", category: .publisher, support: .planned,
              summary: "Blizzard's launcher.",
              compatibilityNote: "Not implemented yet.",
              games: ["World of Warcraft", "Diablo", "Overwatch", "Hearthstone", "StarCraft"], monogram: "B", hue: 0.57, install: nil),
        .init(id: "ea", name: "EA app", category: .publisher, support: .planned,
              summary: "Electronic Arts' launcher.",
              compatibilityNote: "Not implemented yet. Some EA games use kernel-level anti-cheat, which can't run under Wine.",
              games: ["The Sims", "EA Sports FC", "Battlefield", "Apex Legends"], monogram: "EA", hue: 0.02, install: nil),
        .init(id: "ubisoft", name: "Ubisoft Connect", category: .publisher, support: .planned,
              summary: "Ubisoft's launcher.",
              compatibilityNote: "Not implemented yet.",
              games: ["Assassin's Creed", "Far Cry", "Rainbow Six"], monogram: "U", hue: 0.62, install: nil),
        .init(id: "rockstar", name: "Rockstar Games Launcher", category: .publisher, support: .planned,
              summary: "Rockstar's launcher.",
              compatibilityNote: "Not implemented yet. GTA Online uses BattlEye anti-cheat, which blocks Wine; single-player modes may still work.",
              games: ["Grand Theft Auto V", "GTA", "Red Dead Redemption 2"], monogram: "R", hue: 0.12, install: nil),
        .init(id: "wargaming", name: "Wargaming Game Center", category: .publisher, support: .planned,
              summary: "Wargaming's launcher.",
              compatibilityNote: "Not implemented yet.",
              games: ["World of Tanks", "World of Warships"], monogram: "W", hue: 0.05, install: nil),
        .init(id: "riot", name: "Riot Client", category: .publisher, support: .unsupported,
              summary: "Riot Games' launcher.",
              compatibilityNote: "League of Legends and VALORANT require Riot Vanguard, a kernel-level anti-cheat driver that can't run under Wine.",
              games: ["League of Legends", "VALORANT"], monogram: "Ri", hue: 0.99, install: nil),

        // MARK: Game launchers
        .init(id: "hoyoplay", name: "HoYoPlay", category: .gameLauncher, support: .planned,
              summary: "HoYoverse's launcher.",
              compatibilityNote: "Not implemented yet. Each HoYoverse game has its own anti-cheat requirements; check the game before installing.",
              games: ["Genshin Impact", "Honkai: Star Rail", "Zenless Zone Zero"], monogram: "H", hue: 0.55, install: nil),
        .init(id: "minecraft", name: "Minecraft Launcher", category: .gameLauncher, support: .unsupported,
              summary: "Launcher for Minecraft.",
              compatibilityNote: "Minecraft: Java Edition has an official macOS launcher; use that instead. Bedrock Edition for Windows comes from the Microsoft Store, which Decanter doesn't support.",
              games: ["Minecraft Java Edition", "Minecraft Bedrock Edition"], monogram: "Mc", hue: 0.30, install: nil),
        // The Bethesda.net launcher was retired in 2022, so it isn't listed.

        // MARK: Library managers
        .init(id: "playnite", name: "Playnite", category: .libraryManager, support: .planned,
              summary: "Open-source game library organiser (not a store).",
              compatibilityNote: "Not implemented yet. Playnite only starts games other launchers installed, so it would share their bottle.",
              games: ["library"], monogram: "P", hue: 0.70, install: nil),
    ]

    static func recipe(_ id: String) -> InstallerRecipe? { recipes.first { $0.id == id } }

    /// Matches name, summary, games and category, ignoring case and accents. Best support first, then by name.
    static func search(_ query: String, in recipes: [InstallerRecipe] = recipes) -> [InstallerRecipe] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return recipes
            .filter { r in
                let haystack = ([r.name, r.summary, r.category.title] + r.games).joined(separator: " ")
                return terms.allSatisfy { haystack.range(of: $0, options: options) != nil }
            }
            .sorted { ($0.support, $0.name.lowercased()) < ($1.support, $1.name.lowercased()) }
    }
}
