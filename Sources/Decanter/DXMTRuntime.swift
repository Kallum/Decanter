import Foundation

/// DXMT (github.com/3Shain/dxmt): Direct3D 10 and 11 on Metal, an open-source alternative to D3DMetal.
///
/// DXMT needs a CrossOver-based Wine, which is what the D3DMetal engine is. Its DLLs replace the
/// engine's own d3d11/dxgi, so DXMT bottles run in a copy of that engine (`engine` here), never the
/// D3DMetal engine itself. On APFS the copy is a clone, so it costs almost no disk space.
enum DXMTRuntime {
    static let version = "v0.80"
    static let downloadURL = URL(string: "https://github.com/3Shain/dxmt/releases/download/v0.80/dxmt-v0.80-builtin.tar.gz")!
    static let downloadSHA256 = "8f260e36b5739e68f3bad613381441385c4dc7b85b78ba8de653d5a6a264529d"
    static let downloadSize = "19 MB"

    /// DXMT's DLLs: Direct3D 10/11 and DXGI, NVIDIA's extensions (DLSS through MetalFX), and the bridge
    /// to Metal. Each replaces the engine's builtin of the same name.
    static let windowsDLLs = ["d3d11", "dxgi", "d3d10core", "nvapi64", "nvngx", "winemetal"]
    /// DXMT's Unix side; the engine's links from these DLLs to D3DMetal's library are removed.
    static let unixLibrary = "winemetal.so"

    static var root: URL { Paths.support.appendingPathComponent("dxmt", isDirectory: true) }
    static var engine: URL { root.appendingPathComponent("engine", isDirectory: true) }
    static var wine: URL { engine.appendingPathComponent("bin/wine") }
    private static var marker: URL { engine.appendingPathComponent(".decanter-dxmt") }

    /// What the copy was built from: DXMT's version and the D3DMetal engine's Wine version. When
    /// either changes the copy is rebuilt.
    static var expectedMarker: String { "\(version) on wine \(D3DMetalRuntime.engineWineVersion ?? "?")" }

    static var isReady: Bool {
        FileManager.default.isExecutableFile(atPath: wine.path)
            && FileManager.default.fileExists(atPath: engine.appendingPathComponent("lib/wine/x86_64-unix/\(unixLibrary)").path)
            && (try? String(contentsOf: marker, encoding: .utf8)) == expectedMarker
    }

    /// Sets DXMT up: the D3DMetal engine first if needed, then DXMT's download and the engine copy.
    static func setUp(log: @escaping @Sendable (String) -> Void) async throws {
        if isReady { return }
        if !D3DMetalRuntime.isEngineInstalled || !D3DMetalRuntime.isEngineCurrent {
            log("DXMT runs on the same Wine as D3DMetal; setting that up first…")
            try await D3DMetalRuntime.setUp(log: log)
        }
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let archive = root.appendingPathComponent("dxmt-\(version).tar.gz")
        defer { try? fm.removeItem(at: archive) }
        log("Downloading DXMT \(version) from GitHub (\(downloadSize))…")
        try await Net.download(downloadURL, to: archive)
        guard try D3DMetalRuntime.sha256(of: archive) == downloadSHA256 else {
            throw DecanterError("The DXMT download didn't match its checksum, so it wasn't installed. Try again later.")
        }
        let unpacked = root.appendingPathComponent(".unpacked", isDirectory: true)
        try? fm.removeItem(at: unpacked)
        try fm.createDirectory(at: unpacked, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: unpacked) }
        let status = await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/tar"), ["-xzf", archive.path, "-C", unpacked.path],
                                             env: [:], onLine: { _ in })
        guard status == 0 else { throw DecanterError("Couldn't unpack DXMT (tar exited \(status)).") }
        guard let files = folder(containing: "x86_64-windows", in: unpacked) else {
            throw DecanterError("The DXMT download doesn't contain its Windows files.")
        }
        log("Setting up DXMT…")
        try build(from: files)
        log("✓ DXMT \(version) is ready.")
    }

    /// Makes the engine copy and puts DXMT's files into it. `files` holds x86_64-windows,
    /// i386-windows and x86_64-unix, as in DXMT's release.
    static func build(from files: URL, source: URL = D3DMetalRuntime.engine, destination: URL = DXMTRuntime.engine) throws {
        let fm = FileManager.default
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".engine-partial", isDirectory: true)
        try? fm.removeItem(at: staging)
        try fm.copyItem(at: source, to: staging)              // a clone on APFS
        let lib = staging.appendingPathComponent("lib/wine", isDirectory: true)
        for arch in ["x86_64-windows", "i386-windows"] {
            for dll in windowsDLLs {
                let file = files.appendingPathComponent("\(arch)/\(dll).dll")
                guard fm.fileExists(atPath: file.path) else { continue }
                let target = lib.appendingPathComponent("\(arch)/\(dll).dll")
                try? fm.removeItem(at: target)
                try fm.copyItem(at: file, to: target)
            }
        }
        let unix = lib.appendingPathComponent("x86_64-unix", isDirectory: true)
        // The D3DMetal engine links these DLLs' Unix side to D3DMetal; DXMT's go through winemetal instead.
        for dll in windowsDLLs where dll != "winemetal" {
            try? fm.removeItem(at: unix.appendingPathComponent("\(dll).so"))
        }
        let library = files.appendingPathComponent("x86_64-unix/\(unixLibrary)")
        guard fm.fileExists(atPath: library.path) else { throw DecanterError("The DXMT download is missing \(unixLibrary).") }
        try? fm.removeItem(at: unix.appendingPathComponent(unixLibrary))
        try fm.copyItem(at: library, to: unix.appendingPathComponent(unixLibrary))
        try expectedMarker.write(to: staging.appendingPathComponent(".decanter-dxmt"), atomically: true, encoding: .utf8)
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: destination)
        }
    }

    /// The folder in an unpacked release that holds `name` (releases put everything under v0.80/).
    static func folder(containing name: String, in root: URL) -> URL? {
        let fm = FileManager.default
        if fm.fileExists(atPath: root.appendingPathComponent(name).path) { return root }
        for item in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            if fm.fileExists(atPath: item.appendingPathComponent(name).path) { return item }
        }
        return nil
    }
}
