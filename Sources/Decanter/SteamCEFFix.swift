import Foundation

/// Fixes Steam's black window in a Steam bottle without touching Steam's files.
///
/// Decanter's winmm stand-in (WinePatches/steam-cef-fix) goes into the bottle's system32, with an
/// unmodified copy of Wine's own winmm beside it as winmm_orig.dll. A per-program DLL override makes
/// only steamwebhelper.exe load the stand-in; everything else in the bottle keeps Wine's winmm.
/// The stand-in adds the Chromium switches Steam's window needs (see winmm-proxy.c).
enum SteamCEFFix {
    static let proxyResource = "decanter-steam-cef-winmm"
    /// Registry key (HKCU) holding steamwebhelper.exe's DLL override.
    static let overrideKey = #"HKCU\Software\Wine\AppDefaults\steamwebhelper.exe\DllOverrides"#
    /// How the key appears in the prefix's user.reg.
    static let overrideSection = #"[Software\\Wine\\AppDefaults\\steamwebhelper.exe\\DllOverrides]"#

    static var bundledProxy: URL? { Bundle.main.url(forResource: proxyResource, withExtension: "dll") }

    /// Wine's own 64-bit winmm.dll for a wine binary (…/bin/wine → …/lib/wine/x86_64-windows/winmm.dll).
    static func wineWinmm(for wine: URL) -> URL {
        wine.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lib/wine/x86_64-windows/winmm.dll")
    }

    /// Puts the stand-in and Wine's winmm (as winmm_orig.dll) in the bottle's system32, and puts back
    /// Valve's own steamwebhelper.exe if an older Decanter replaced it. Safe to run on every launch:
    /// Wine can reset system32 when it updates a prefix. Returns true if anything changed.
    @discardableResult
    static func installFiles(prefix: URL, wine: URL, proxy: URL?) throws -> Bool {
        let fm = FileManager.default
        guard let proxy, fm.fileExists(atPath: proxy.path) else {
            throw DecanterError("Decanter's Steam window fix is missing from this build. Rebuild Decanter with Scripts/build-steam-cef-fix.sh.")
        }
        let original = wineWinmm(for: wine)
        guard fm.fileExists(atPath: original.path) else {
            throw DecanterError("This bottle's Wine has no 64-bit winmm.dll, so the Steam window fix can't be applied.")
        }
        var changed = false
        let system32 = prefix.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
        try fm.createDirectory(at: system32, withIntermediateDirectories: true)
        for (source, name) in [(proxy, "winmm.dll"), (original, "winmm_orig.dll")] {
            let destination = system32.appendingPathComponent(name)
            if fm.contentsEqual(atPath: source.path, andPath: destination.path) { continue }
            let staging = system32.appendingPathComponent(".\(name).decanter-partial")
            try? fm.removeItem(at: staging)
            try fm.copyItem(at: source, to: staging)
            _ = try fm.replaceItemAt(destination, withItemAt: staging)
            changed = true
        }
        return changed
    }

    /// True if the prefix's user.reg already has `winmm=native,builtin` for steamwebhelper.exe.
    static func overrideIsSet(prefix: URL) -> Bool {
        guard let text = try? String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8),
              let section = text.range(of: overrideSection) else { return false }
        let rest = text[section.upperBound...]
        let body = rest.range(of: "\n[").map { rest[..<$0.lowerBound] } ?? rest
        return body.contains(#""winmm"="native,builtin""#)
    }

    /// Installs the files and the DLL override. Logs and continues on failure: Steam still opens,
    /// just possibly with a black window.
    static func ensure(prefix: URL, wine: URL, environment: [String: String],
                       log: @escaping @Sendable (String) -> Void) async {
        do {
            if try installFiles(prefix: prefix, wine: wine, proxy: bundledProxy) {
                log("Installed Decanter's Steam window fix in this bottle.")
            }
        } catch {
            log("Couldn't apply the Steam window fix: \(error.localizedDescription)")
            return
        }
        guard !overrideIsSet(prefix: prefix) else { return }
        let status = await ProcessRunner.run(wine, ["reg", "add", overrideKey, "/v", "winmm", "/t", "REG_SZ",
                                                    "/d", "native,builtin", "/f"], env: environment, onLine: { _ in })
        if status != 0 { log("Couldn't set the Steam window fix's DLL override (exit \(status)).") }
    }
}
