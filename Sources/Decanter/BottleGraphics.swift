import Foundation

/// Applies a bottle's graphics backend.
///
/// - WineD3D: Wine's own Direct3D (on OpenGL). Most compatible, but on macOS it can't offer the
///   Direct3D 11 feature level many newer games (Unity, Unreal) need.
/// - DXVK: Direct3D 10/11 → Vulkan, which MoltenVK (shipped with Decanter's Wine) runs on Metal.
///   Decanter copies DXVK's d3d11 and d3d10core into the bottle and sets bottle-wide DLL
///   overrides in the registry, so they apply however a game is started (including by Steam).
///   DXVK for macOS ships no dxgi: Wine's own dxgi works with it. Direct3D 9 stays on WineD3D:
///   DXVK's d3d9 is less reliable on MoltenVK.
/// - DXMT: like D3DMetal, but in DXMT's copy of that engine (see DXMTRuntime); DXMT's bridge to
///   Metal (winemetal.dll) also goes into the bottle.
/// - D3DMetal: the bottle runs in the D3DMetal engine (see D3DMetalRuntime), whose own Direct3D DLLs
///   are D3DMetal's. Decanter only removes DXVK's overrides and puts the engine's DLLs in place.
enum BottleGraphics {
    static let dxvkDLLs = ["d3d11", "d3d10core"]
    /// Restored from the bottle's Wine when leaving DXVK (and installed for D3DMetal).
    static let builtinDLLs = ["d3d11", "d3d10core", "d3d10", "d3d12", "d3d12core", "dxgi", "winemetal"]
    static let overridesKey = #"HKCU\Software\Wine\DllOverrides"#

    /// Switches the bottle's DLLs and registry overrides to `graphics`. Downloads DXVK first if needed.
    static func apply(_ graphics: Graphics, prefix: URL, wine: URL, environment: [String: String], hasSteam: Bool,
                      installDXVK: @Sendable (@escaping @Sendable (String) -> Void) async throws -> Void = { try await Wine.installDXVK(log: $0) },
                      log: @escaping @Sendable (String) -> Void) async throws {
        switch graphics {
        case .dxvk:
            if !Wine.dxvkInstalled { try await installDXVK(log) }
            try installFiles(.dxvk, prefix: prefix, wine: wine)
            for dll in dxvkDLLs {
                try await reg(wine, environment, ["add", overridesKey, "/v", dll, "/t", "REG_SZ", "/d", "native,builtin", "/f"])
                // Steam's browser helper draws in software (see SteamCEFFix); keep it on Wine's DLLs.
                if hasSteam {
                    try await reg(wine, environment, ["add", steamHelperKey, "/v", dll, "/t", "REG_SZ", "/d", "builtin", "/f"])
                }
            }
            log("Graphics set to DXVK (DirectX 10/11 → Vulkan → Metal).")
        case .wined3d, .d3dmetal, .dxmt:
            try installFiles(graphics, prefix: prefix, wine: wine)
            for dll in dxvkDLLs {
                // Missing values are fine here: the goal is only that they're gone.
                _ = try? await reg(wine, environment, ["delete", overridesKey, "/v", dll, "/f"])
                if hasSteam { _ = try? await reg(wine, environment, ["delete", steamHelperKey, "/v", dll, "/f"]) }
            }
            switch graphics {
            case .d3dmetal: log("Graphics set to D3DMetal (DirectX 11/12 → Metal).")
            case .dxmt: log("Graphics set to DXMT (DirectX 10/11 → Metal).")
            default: log("Graphics set to WineD3D (Wine's own Direct3D).")
            }
        }
    }

    /// Puts DXVK's DLLs (or the bottle's Wine's own: WineD3D's, or D3DMetal's in the D3DMetal engine)
    /// in system32 and syswow64. Safe to run on every
    /// launch: Wine can put its own DLLs back when it updates a prefix. Returns true if anything changed.
    @discardableResult
    static func installFiles(_ graphics: Graphics, prefix: URL, wine: URL) throws -> Bool {
        let windows = prefix.appendingPathComponent("drive_c/windows", isDirectory: true)
        let wineLib = wine.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/wine", isDirectory: true)
        let targets: [(folder: String, dxvk: URL?, builtin: URL)] = [
            ("system32", Wine.dxvkFolder(for: .x64), wineLib.appendingPathComponent("x86_64-windows")),
            ("syswow64", Wine.dxvkFolder(for: .x86), wineLib.appendingPathComponent("i386-windows")),
        ]
        let fm = FileManager.default
        var changed = false
        for target in targets {
            let folder = windows.appendingPathComponent(target.folder, isDirectory: true)
            guard fm.fileExists(atPath: folder.path) else { continue }   // no 32-bit side in this prefix
            let sourceFolder: URL
            switch graphics {
            case .dxvk:
                guard let dxvk = target.dxvk else { throw DecanterError("DXVK's \(target.folder == "system32" ? "64" : "32")-bit files are missing. Switch Graphics to DXVK again to download them.") }
                sourceFolder = dxvk
            case .wined3d, .d3dmetal, .dxmt:
                sourceFolder = target.builtin
            }
            for dll in graphics == .dxvk ? dxvkDLLs : builtinDLLs {
                let source = sourceFolder.appendingPathComponent("\(dll).dll")
                let destination = folder.appendingPathComponent("\(dll).dll")
                guard fm.fileExists(atPath: source.path) else {
                    if graphics == .dxvk { throw DecanterError("DXVK is missing \(dll).dll.") }
                    continue
                }
                if fm.contentsEqual(atPath: source.path, andPath: destination.path) { continue }
                let staging = folder.appendingPathComponent(".\(dll).dll.decanter-partial")
                try? fm.removeItem(at: staging)
                try fm.copyItem(at: source, to: staging)
                if fm.fileExists(atPath: destination.path) {
                    _ = try fm.replaceItemAt(destination, withItemAt: staging)
                } else {
                    try fm.moveItem(at: staging, to: destination)
                }
                changed = true
            }
        }
        return changed
    }

    private static let steamHelperKey = #"HKCU\Software\Wine\AppDefaults\steamwebhelper.exe\DllOverrides"#

    private static func reg(_ wine: URL, _ environment: [String: String], _ arguments: [String]) async throws {
        let status = await ProcessRunner.run(wine, ["reg"] + arguments, env: environment, onLine: { _ in })
        guard status == 0 else { throw DecanterError("Wine couldn't update the bottle's registry (reg \(arguments.first ?? "") exited \(status)).") }
    }
}
