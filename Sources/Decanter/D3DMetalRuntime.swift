import CryptoKit
import Foundation

/// The runtime for the D3DMetal graphics option: Apple's D3DMetal (DirectX 11/12 → Metal, part of
/// the Game Porting Toolkit) running inside a CrossOver-patched Wine.
///
/// Why a second Wine: D3DMetal is built for CodeWeavers' Wine. It looks up a `macdrv_functions`
/// table in Wine's Mac driver, and it expects %gs to keep pointing at macOS's own thread data while
/// Windows code runs (CrossOver's model). Stock Wine has neither, and D3DMetal crashes in its first
/// pthread call. Decanter uses the engine the Whisky project publishes: Wine with CrossOver's macOS
/// patches, open source under the LGPL, pinned to one tested release and checked by SHA-256.
///
/// D3DMetal itself is Apple software that may only be redistributed non-commercially, so Decanter
/// never ships or downloads it: the user imports it from their own Game Porting Toolkit download
/// (developer.apple.com, free with an Apple account), and Decanter installs it into the engine the
/// way Apple's Read Me and the engine's lib/external/README describe.
enum D3DMetalRuntime {
    static let engineVersion = "4.8.7"
    static let engineURL = URL(string: "https://github.com/frankea/Whisky/releases/download/v4.8.7/Libraries.tar.gz")!
    static let engineSHA256 = "c0255fda329db7feaf5e6bf1bca4a80236a2f12cd8a48f470517c4162114c372"
    static let engineDownloadSize = "479 MB"

    /// D3DMetal's Windows DLLs, each with a Unix side that is a link to libd3dshared.dylib.
    static let graphicsDLLs = ["d3d10", "d3d11", "d3d12", "d3d12core", "dxgi", "nvapi64", "nvngx"]
    /// Where each DLL is in Apple's redist when its name there differs: DLSS on MetalFX is nvngx.dll.
    static let redistNames = ["nvngx": "nvngx-on-metalfx"]

    static var root: URL { Paths.support.appendingPathComponent("d3dmetal", isDirectory: true) }
    /// The engine's Wine folder (bin/, lib/, share/), with D3DMetal installed into lib/.
    static var engine: URL { root.appendingPathComponent("engine", isDirectory: true) }
    /// The user's imported D3DMetal files (external/, wine/x86_64-windows/), kept so the engine can be
    /// reinstalled or updated without importing again.
    static var imported: URL { root.appendingPathComponent("imported", isDirectory: true) }

    static var wine: URL { engine.appendingPathComponent("bin/wine") }
    /// The engine's Wine version ("11.19"), read from its ntdll; cached.
    nonisolated(unsafe) private static var cachedWineVersion: (URL, String?)?
    static var engineWineVersion: String? {
        if let cached = cachedWineVersion, cached.0 == engine { return cached.1 }
        var version: String?
        if let data = try? Data(contentsOf: engine.appendingPathComponent("lib/wine/x86_64-unix/ntdll.so"), options: .mappedIfSafe),
           let range = data.range(of: Data("wine-1".utf8)) {
            let tail = data[(range.lowerBound + 5)..<min(range.lowerBound + 20, data.count)]
            let text = String(decoding: tail.prefix { $0 == 0x2e || (0x30...0x39).contains($0) }, as: UTF8.self)
            version = text.isEmpty ? nil : text
        }
        cachedWineVersion = (engine, version)
        return version
    }
    /// Which engine release is installed (written when installing; older installs are the pinned one).
    static var installedEngineVersion: String? {
        guard isEngineInstalled else { return nil }
        let marker = try? String(contentsOf: engineMarker(in: engine), encoding: .utf8)
        return marker?.trimmingCharacters(in: .whitespacesAndNewlines) ?? engineVersion
    }
    static func engineMarker(in engine: URL) -> URL { engine.appendingPathComponent(".decanter-engine-version") }
    /// False when this Decanter pins a newer engine than the installed one (never downgrades).
    static var isEngineCurrent: Bool {
        guard let installed = installedEngineVersion else { return false }
        return !Updater.isNewer(engineVersion, than: installed)
    }
    static var isEngineInstalled: Bool { FileManager.default.isExecutableFile(atPath: wine.path) }
    static var isImported: Bool {
        FileManager.default.fileExists(atPath: imported.appendingPathComponent("external/D3DMetal.framework").path)
    }
    static var isReady: Bool {
        isEngineInstalled && FileManager.default.fileExists(
            atPath: engine.appendingPathComponent("lib/external/D3DMetal.framework").path)
    }
    /// "3.0", "4.0", … from the imported framework, if any.
    static var importedVersion: String? { version(ofFramework: imported.appendingPathComponent("external/D3DMetal.framework")) }

    static func version(ofFramework framework: URL) -> String? {
        for plist in ["Resources/Info.plist", "Versions/A/Resources/Info.plist"] {
            if let info = NSDictionary(contentsOf: framework.appendingPathComponent(plist)),
               let version = info["CFBundleShortVersionString"] as? String { return version }
        }
        return nil
    }

    // MARK: Engine

    /// Downloads, verifies and installs the engine, then installs D3DMetal into it if imported.
    static func installEngine(log: @escaping @Sendable (String) -> Void) async throws {
        let fm = FileManager.default
        let staging = root.appendingPathComponent(".engine-download", isDirectory: true)
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        let archive = staging.appendingPathComponent("Libraries.tar.gz")
        log("Downloading the D3DMetal Wine engine \(engineVersion) (\(engineDownloadSize)) from github.com/frankea/Whisky…")
        try await Net.download(engineURL, to: archive)
        log("Checking the download…")
        guard try sha256(of: archive) == engineSHA256 else {
            throw DecanterError("The downloaded engine doesn't match its published checksum, so it wasn't installed.")
        }
        log("Unpacking…")
        let status = await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/tar"), ["-xzf", archive.path, "-C", staging.path],
                                             onLine: { _ in })
        let unpacked = staging.appendingPathComponent("Libraries/Wine", isDirectory: true)
        guard status == 0, fm.isExecutableFile(atPath: unpacked.appendingPathComponent("bin/wine").path) else {
            throw DecanterError("The engine archive didn't contain a Wine build.")
        }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        if fm.fileExists(atPath: engine.path) {
            _ = try fm.replaceItemAt(engine, withItemAt: unpacked)
        } else {
            try fm.moveItem(at: unpacked, to: engine)
        }
        try? engineVersion.write(to: engineMarker(in: engine), atomically: true, encoding: .utf8)
        if isImported { try assemble() }
        log("D3DMetal Wine engine \(engineVersion) installed.")
    }

    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Importing D3DMetal

    /// Imports D3DMetal from a Game Porting Toolkit .dmg (the download, or the "Evaluation environment"
    /// image inside it), a Game Porting Toolkit / Wine .app, or a folder. Returns the D3DMetal version.
    @discardableResult
    static func importD3DMetal(from source: URL, log: @escaping @Sendable (String) -> Void) async throws -> String {
        var mounted: [URL] = []
        defer { for point in mounted.reversed() { detach(point) } }

        var searchRoot = source
        if source.pathExtension.lowercased() == "dmg" {
            log("Opening \(source.lastPathComponent)…")
            searchRoot = try await attach(source)
            mounted.append(searchRoot)
            // Apple's download wraps the redistributable files in a second disk image.
            if findRedist(in: searchRoot) == nil, let inner = findInnerImage(in: searchRoot) {
                log("Opening \(inner.lastPathComponent)…")
                searchRoot = try await attach(inner)
                mounted.append(searchRoot)
            }
        }
        guard let redist = findRedist(in: searchRoot) else {
            throw DecanterError("Couldn't find D3DMetal in \(source.lastPathComponent). Choose the Game Porting Toolkit download from Apple (a .dmg), or a Game Porting Toolkit app.")
        }
        try copyRedist(from: redist, licence: findLicence(near: redist, upTo: searchRoot))
        let version = importedVersion ?? "unknown version"
        if isEngineInstalled { try assemble() }
        log("Imported D3DMetal \(version).")
        return version
    }

    /// A folder `lib` with lib/external/D3DMetal.framework and lib/wine/x86_64-windows/d3d11.dll.
    static func findRedist(in folder: URL) -> URL? {
        func isRedist(_ url: URL) -> Bool {
            let fm = FileManager.default
            return fm.fileExists(atPath: url.appendingPathComponent("external/D3DMetal.framework").path)
                && fm.fileExists(atPath: url.appendingPathComponent("wine/x86_64-windows/d3d11.dll").path)
        }
        if isRedist(folder) { return folder }
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                          options: [.skipsHiddenFiles]) else { return nil }
        for case let url as URL in walker {
            if walker.level > 6 || url.pathExtension == "framework" { walker.skipDescendants(); continue }
            if url.lastPathComponent == "lib" || url.lastPathComponent == "redist", isRedist(url) { return url }
            if isRedist(url.appendingPathComponent("lib")) { return url.appendingPathComponent("lib") }
        }
        return nil
    }

    private static func findInnerImage(in folder: URL) -> URL? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.lowercased().hasSuffix(".dmg") }
            .sorted { $0.localizedCaseInsensitiveContains("evaluation") && !$1.localizedCaseInsensitiveContains("evaluation") }
            .first.map { folder.appendingPathComponent($0) }
    }

    /// Apple's licence (License.rtf) in the redist folder or any folder above it, up to the search root.
    static func findLicence(near redist: URL, upTo top: URL) -> URL? {
        let fm = FileManager.default
        let topPath = top.standardizedFileURL.path
        var folder = redist.standardizedFileURL
        while true {
            let names = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
            if let name = names.first(where: { $0.lowercased().hasPrefix("license") && !$0.hasPrefix(".") }) {
                return folder.appendingPathComponent(name)
            }
            if folder.path == topPath || !folder.path.hasPrefix(topPath) || folder.path == "/" { return nil }
            folder.deleteLastPathComponent()
        }
    }

    /// Copies D3DMetal's files (and Apple's licence, if found) from a redist `lib` folder into
    /// Decanter's imported folder.
    static func copyRedist(from lib: URL, licence: URL? = nil) throws {
        let fm = FileManager.default
        let staging = root.appendingPathComponent(".import", isDirectory: true)
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging.appendingPathComponent("wine/x86_64-windows"), withIntermediateDirectories: true)
        try fm.createDirectory(at: staging.appendingPathComponent("external"), withIntermediateDirectories: true)
        for item in ["D3DMetal.framework", "libd3dshared.dylib"] {
            let source = lib.appendingPathComponent("external/\(item)")
            guard fm.fileExists(atPath: source.path) else { throw DecanterError("This Game Porting Toolkit is missing \(item).") }
            try fm.copyItem(at: source, to: staging.appendingPathComponent("external/\(item)"))
        }
        for dll in graphicsDLLs {
            var source = lib.appendingPathComponent("wine/x86_64-windows/\(dll).dll")
            if !fm.fileExists(atPath: source.path), let other = redistNames[dll] {
                source = lib.appendingPathComponent("wine/x86_64-windows/\(other).dll")
            }
            if fm.fileExists(atPath: source.path) {
                try fm.copyItem(at: source, to: staging.appendingPathComponent("wine/x86_64-windows/\(dll).dll"))
            }
        }
        if let licence {
            let ext = licence.pathExtension.isEmpty ? "txt" : licence.pathExtension
            try? fm.copyItem(at: licence, to: staging.appendingPathComponent("License.\(ext)"))
        }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        if fm.fileExists(atPath: imported.path) {
            _ = try fm.replaceItemAt(imported, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: imported)
        }
    }

    /// Installs the imported D3DMetal into the engine: external/ as copies, each graphics DLL's Unix
    /// side as a link to ../../external/libd3dshared.dylib (a copy would move @loader_path away from
    /// the framework), and D3DMetal's Windows DLLs in place of Wine's.
    static func assemble(engine: URL = D3DMetalRuntime.engine, imported: URL = D3DMetalRuntime.imported) throws {
        let fm = FileManager.default
        let lib = engine.appendingPathComponent("lib", isDirectory: true)
        let external = lib.appendingPathComponent("external", isDirectory: true)
        try fm.createDirectory(at: external, withIntermediateDirectories: true)
        for item in ["D3DMetal.framework", "libd3dshared.dylib"] {
            let destination = external.appendingPathComponent(item)
            try? fm.removeItem(at: destination)
            try fm.copyItem(at: imported.appendingPathComponent("external/\(item)"), to: destination)
        }
        let windows = lib.appendingPathComponent("wine/x86_64-windows", isDirectory: true)
        let unix = lib.appendingPathComponent("wine/x86_64-unix", isDirectory: true)
        try fm.createDirectory(at: windows, withIntermediateDirectories: true)
        try fm.createDirectory(at: unix, withIntermediateDirectories: true)
        for dll in graphicsDLLs {
            let source = imported.appendingPathComponent("wine/x86_64-windows/\(dll).dll")
            guard fm.fileExists(atPath: source.path) else { continue }
            let destination = windows.appendingPathComponent("\(dll).dll")
            try? fm.removeItem(at: destination)
            try fm.copyItem(at: source, to: destination)
            let link = unix.appendingPathComponent("\(dll).so")
            try? fm.removeItem(at: link)
            try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "../../external/libd3dshared.dylib")
        }
        try? patchProfileName(engine: engine)
    }

    // MARK: Windows user name

    /// CrossOver's shell32 builds every Windows profile path as C:\\users\\crossover (a hard-coded
    /// name, so a bottle looks the same for every Mac user). Wine itself uses the Mac user name, so a
    /// bottle ends up with two profiles and programs lose settings and sign-ins. Decanter writes the
    /// Mac user name into that string in the engine's 64- and 32-bit shell32. The 32-bit copy has room
    /// for 9 characters; longer names keep the hard-coded one (BottleFolders then links the folders).
    static let profileNameSlot = 10                                   // UTF-16 units, including the NUL
    static let profileNameArchs = ["x86_64-windows", "i386-windows"]

    struct ProfileNamePatch: Codable, Equatable {
        static let fileName = ".decanter-profile-name.json"
        var user: String
        var offsets: [String: Int]
    }

    static func canUseProfileName(_ user: String) -> Bool {
        !user.isEmpty && user.count < profileNameSlot && user.lowercased() != "crossover"
            && user.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
    }

    /// True when this engine's shell32 already uses `user` as the profile name.
    static func usesProfileName(_ user: String = NSUserName(), engine: URL = D3DMetalRuntime.engine) -> Bool {
        let marker = engine.appendingPathComponent(ProfileNamePatch.fileName)
        guard let data = try? Data(contentsOf: marker),
              let patch = try? JSONDecoder().decode(ProfileNamePatch.self, from: data) else { return false }
        return patch.user == user
    }

    /// Writes `user` into shell32's profile name. Returns true if it changed the engine.
    @discardableResult
    static func patchProfileName(_ user: String = NSUserName(), engine: URL = D3DMetalRuntime.engine) throws -> Bool {
        guard canUseProfileName(user), !usesProfileName(user, engine: engine) else { return false }
        let fm = FileManager.default
        let marker = engine.appendingPathComponent(ProfileNamePatch.fileName)
        let previous = (try? Data(contentsOf: marker)).flatMap { try? JSONDecoder().decode(ProfileNamePatch.self, from: $0) }
        func slot(_ name: String) -> Data {
            var data = Data(name.utf16.flatMap { [UInt8($0 & 0xff), UInt8($0 >> 8)] })
            data.append(Data(count: profileNameSlot * 2 - data.count))
            return data
        }
        var offsets: [String: Int] = [:]
        var files: [(URL, Data)] = []
        for arch in profileNameArchs {
            let file = engine.appendingPathComponent("lib/wine/\(arch)/shell32.dll")
            guard var data = try? Data(contentsOf: file) else { continue }
            var offset: Int?
            if let known = previous?.offsets[arch], known + profileNameSlot * 2 <= data.count,
               data.subdata(in: known..<known + profileNameSlot * 2) == slot(previous!.user) {
                offset = known
            } else {
                let original = slot("crossover")
                var found: [Int] = []
                var start = data.startIndex
                while let range = data.range(of: original, in: start..<data.endIndex) {
                    if range.lowerBound % 2 == 0 { found.append(range.lowerBound) }
                    start = range.lowerBound + 2
                }
                guard found.count == 1 else {
                    throw DecanterError("Couldn't find the Windows user name in the engine's \(arch) shell32.")
                }
                offset = found[0]
            }
            data.replaceSubrange(offset!..<offset! + profileNameSlot * 2, with: slot(user))
            offsets[arch] = offset!
            files.append((file, data))
        }
        guard !files.isEmpty else { return false }
        for (file, data) in files { try data.write(to: file, options: .atomic) }
        try JSONEncoder().encode(ProfileNamePatch(user: user, offsets: offsets)).write(to: marker)
        _ = fm
        return true
    }

    // MARK: Built into the app

    /// D3DMetal shipped inside Decanter.app (Contents/Resources/D3DMetal), when the build included it.
    static var bundled: URL? {
        guard let resources = Bundle.main.resourceURL else { return nil }
        let folder = resources.appendingPathComponent("D3DMetal", isDirectory: true)
        return findRedist(in: folder) == nil ? nil : folder
    }
    static var bundledVersion: String? { bundled.flatMap { version(ofFramework: $0.appendingPathComponent("external/D3DMetal.framework")) } }

    /// Installs the built-in D3DMetal when none was imported yet (or the app carries a different
    /// version), so the only step left is the engine. Returns true if it changed anything.
    @discardableResult
    static func installBundled(from source: URL? = D3DMetalRuntime.bundled, engine: URL = D3DMetalRuntime.engine,
                               imported: URL = D3DMetalRuntime.imported) throws -> Bool {
        let fm = FileManager.default
        guard let source else { return false }
        let framework = "external/D3DMetal.framework"
        let have = version(ofFramework: imported.appendingPathComponent(framework))
        // Also when the app carries a file the imported copy lacks (e.g. DLSS's nvngx.dll, added later).
        let missing = graphicsDLLs.contains { dll in
            let path = "wine/x86_64-windows/\(dll).dll"
            return fm.fileExists(atPath: source.appendingPathComponent(path).path)
                && !fm.fileExists(atPath: imported.appendingPathComponent(path).path)
        }
        guard !fm.fileExists(atPath: imported.appendingPathComponent(framework).path) || missing
                || have != version(ofFramework: source.appendingPathComponent(framework)) else { return false }
        let staging = imported.deletingLastPathComponent().appendingPathComponent(".bundled", isDirectory: true)
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: source, to: staging)
        if fm.fileExists(atPath: imported.path) {
            _ = try fm.replaceItemAt(imported, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: imported)
        }
        if fm.isExecutableFile(atPath: engine.appendingPathComponent("bin/wine").path) {
            try assemble(engine: engine, imported: imported)
        }
        return true
    }

    /// Everything one click needs: the built-in D3DMetal, then the engine if it's missing.
    static func setUp(log: @escaping @Sendable (String) -> Void) async throws {
        if try installBundled() { log("Installed the built-in D3DMetal \(bundledVersion ?? "").") }
        guard isImported else {
            throw DecanterError("This copy of Decanter doesn't include D3DMetal. Choose the Game Porting Toolkit from Apple, or import a setup from a friend.")
        }
        if !isEngineInstalled || !isEngineCurrent { try await installEngine(log: log) }
        if !isReady { try assemble() }
    }

    // MARK: Sharing a setup

    /// What a shared setup contains, written next to engine/ and imported/ in the archive.
    struct SharedSetup: Codable, Equatable {
        static let fileName = "decanter-d3dmetal.json"
        static let currentFormat = 1
        var format = SharedSetup.currentFormat
        var engineVersion: String
        var d3dmetalVersion: String?
    }

    static let sharedFolderName = "Decanter D3DMetal Setup"
    static var canExport: Bool { isReady && isImported }

    /// Writes a zip that another Mac's Decanter can import instead of both setup steps: the engine and
    /// the imported D3DMetal with Apple's licence. Never bottles, accounts or games. Apple's licence
    /// allows sharing D3DMetal non-commercially only, and the Read Me inside says so.
    static func exportSetup(to zip: URL, engine: URL = D3DMetalRuntime.engine, imported: URL = D3DMetalRuntime.imported,
                            work: URL = D3DMetalRuntime.root.appendingPathComponent(".export", isDirectory: true),
                            log: @escaping @Sendable (String) -> Void) async throws {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: engine.appendingPathComponent("bin/wine").path),
              fm.fileExists(atPath: imported.appendingPathComponent("external/D3DMetal.framework").path)
        else { throw DecanterError("D3DMetal isn't fully set up on this Mac, so there's nothing to export yet.") }

        try? fm.removeItem(at: work)
        defer { try? fm.removeItem(at: work) }
        let folder = work.appendingPathComponent(sharedFolderName, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        log("Collecting the engine and D3DMetal…")
        // Copies on the same volume are clones, so this costs no extra space.
        try fm.copyItem(at: engine, to: folder.appendingPathComponent("engine"))
        // D3DMetal travels once, in imported/; the importing Mac installs it into the engine again.
        try? fm.removeItem(at: folder.appendingPathComponent("engine/lib/external/D3DMetal.framework"))
        try? fm.removeItem(at: folder.appendingPathComponent("engine/lib/external/libd3dshared.dylib"))
        try fm.copyItem(at: imported, to: folder.appendingPathComponent("imported"))

        let exportedEngine = (try? String(contentsOf: engineMarker(in: engine), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? engineVersion
        let manifest = SharedSetup(engineVersion: exportedEngine,
                                   d3dmetalVersion: version(ofFramework: imported.appendingPathComponent("external/D3DMetal.framework")))
        try JSONEncoder().encode(manifest).write(to: folder.appendingPathComponent(SharedSetup.fileName))
        try sharedReadMe.write(to: folder.appendingPathComponent("Read Me.txt"), atomically: true, encoding: .utf8)

        log("Compressing (this takes a minute or two)…")
        let partial = work.appendingPathComponent("setup.zip")
        let status = await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/ditto"),
                                             ["-c", "-k", "--sequesterRsrc", "--keepParent", folder.path, partial.path])
        guard status == 0 else { throw DecanterError("Couldn't create the archive.") }
        if fm.fileExists(atPath: zip.path) { try fm.removeItem(at: zip) }
        try fm.moveItem(at: partial, to: zip)
        log("Exported the D3DMetal setup to \(zip.lastPathComponent).")
    }

    /// Imports a setup exported by another Decanter, replacing this Mac's engine and D3DMetal.
    @discardableResult
    static func importSetup(from zip: URL, root: URL = D3DMetalRuntime.root,
                            log: @escaping @Sendable (String) -> Void) async throws -> SharedSetup {
        let fm = FileManager.default
        let work = root.appendingPathComponent(".shared-import", isDirectory: true)
        try? fm.removeItem(at: work)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        log("Unpacking \(zip.lastPathComponent)…")
        let status = await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-x", "-k", zip.path, work.path])
        let folder = work.appendingPathComponent(sharedFolderName, isDirectory: true)
        guard status == 0,
              let data = try? Data(contentsOf: folder.appendingPathComponent(SharedSetup.fileName)),
              let manifest = try? JSONDecoder().decode(SharedSetup.self, from: data)
        else { throw DecanterError("\(zip.lastPathComponent) isn't a D3DMetal setup exported by Decanter.") }
        guard manifest.format <= SharedSetup.currentFormat else {
            throw DecanterError("This D3DMetal setup was made by a newer Decanter. Update Decanter and try again.")
        }

        let engine = folder.appendingPathComponent("engine", isDirectory: true)
        let imported = folder.appendingPathComponent("imported", isDirectory: true)
        // Only real folders: a link here could make installing write outside Decanter's folder.
        for item in [engine, imported, engine.appendingPathComponent("bin"), engine.appendingPathComponent("lib"),
                     engine.appendingPathComponent("lib/wine"), imported.appendingPathComponent("external")] {
            let type = (try? fm.attributesOfItem(atPath: item.path))?[.type] as? FileAttributeType
            guard type == .typeDirectory else { throw DecanterError("This D3DMetal setup is incomplete or damaged.") }
        }
        guard fm.isExecutableFile(atPath: engine.appendingPathComponent("bin/wine").path),
              findRedist(in: imported) != nil
        else { throw DecanterError("This D3DMetal setup is incomplete or damaged.") }

        // The person chose this file themselves; without this, macOS refuses to load the engine's
        // libraries because the zip came from another Mac.
        _ = await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/xattr"), ["-dr", "com.apple.quarantine", folder.path])

        log("Installing…")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        for (source, name) in [(engine, "engine"), (imported, "imported")] {
            let destination = root.appendingPathComponent(name, isDirectory: true)
            if fm.fileExists(atPath: destination.path) {
                _ = try fm.replaceItemAt(destination, withItemAt: source)
            } else {
                try fm.moveItem(at: source, to: destination)
            }
        }
        try? manifest.engineVersion.write(to: engineMarker(in: root.appendingPathComponent("engine", isDirectory: true)),
                                          atomically: true, encoding: .utf8)
        try assemble(engine: root.appendingPathComponent("engine", isDirectory: true),
                     imported: root.appendingPathComponent("imported", isDirectory: true))
        log("Imported the D3DMetal setup (D3DMetal \(manifest.d3dmetalVersion ?? "unknown version"), engine \(manifest.engineVersion)).")
        return manifest
    }

    static let sharedReadMe = """
    Decanter D3DMetal Setup

    Import this in Decanter: open a bottle's settings, choose Metal (Apple D3DMetal) under Graphics, \
    and click "Import a Setup…" in the setup window. It replaces both setup steps.

    What's inside
    - engine: Wine with CrossOver's macOS patches, from the Whisky project (open source, LGPL).
    - imported: Apple's D3DMetal from the Game Porting Toolkit, with Apple's licence (License.rtf) when the \
    toolkit included it.

    No bottles, Steam accounts, games or personal files are included.

    D3DMetal is Apple software. Its licence allows sharing it for non-commercial purposes only, on \
    Apple-branded devices, with Apple's notices kept. Don't sell it or charge for it. You can also get \
    your own copy free from https://developer.apple.com/games/game-porting-toolkit/
    """

    // MARK: Disk images

    private static func attach(_ image: URL) async throws -> URL {
        let (status, output) = await ProcessRunner.capture("/usr/bin/hdiutil",
                                                           ["attach", "-readonly", "-nobrowse", "-noautoopen", "-plist", image.path])
        guard status == 0, let data = output.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]],
              let point = entities.compactMap({ $0["mount-point"] as? String }).first
        else { throw DecanterError("Couldn't open \(image.lastPathComponent).") }
        return URL(fileURLWithPath: point, isDirectory: true)
    }

    private static func detach(_ point: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = ["detach", point.path, "-quiet"]
        try? process.run()
        process.waitUntilExit()
    }
}
