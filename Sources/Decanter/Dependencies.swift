import Foundation

/// Windows runtimes that many apps and games need and that Wine doesn't fully provide, installed
/// into a bottle from Microsoft's own download servers. Games from Steam install their own DirectX
/// and older runtimes on first launch, so those aren't listed here.
enum Dependency: String, CaseIterable, Codable, Identifiable, Sendable {
    // Listed (and installed) in this order.
    case vcRedistX64, vcRedistX86
    case vcRedist2013X64, vcRedist2013X86, vcRedist2012X64, vcRedist2012X86, vcRedist2010X64, vcRedist2010X86
    case directX, dotnet48

    var id: String { rawValue }

    /// Ticked when the Install Dependencies window opens; the older Visual C++ runtimes are left for
    /// when a game needs them.
    static let recommended: Set<Dependency> = [.vcRedistX64, .vcRedistX86, .directX, .dotnet48]

    var name: String {
        switch self {
        case .vcRedistX64: "Visual C++ Redistributable 2015–2022 (64-bit)"
        case .vcRedistX86: "Visual C++ Redistributable 2015–2022 (32-bit)"
        case .vcRedist2013X64: "Visual C++ Redistributable 2013 (64-bit)"
        case .vcRedist2013X86: "Visual C++ Redistributable 2013 (32-bit)"
        case .vcRedist2012X64: "Visual C++ Redistributable 2012 (64-bit)"
        case .vcRedist2012X86: "Visual C++ Redistributable 2012 (32-bit)"
        case .vcRedist2010X64: "Visual C++ Redistributable 2010 (64-bit)"
        case .vcRedist2010X86: "Visual C++ Redistributable 2010 (32-bit)"
        case .directX: "DirectX End-User Runtime (June 2010)"
        case .dotnet48: ".NET Framework 4.8"
        }
    }

    var detail: String {
        switch self {
        case .vcRedistX64, .vcRedistX86: "Needed by most Windows apps and games built with Visual Studio."
        case .vcRedist2013X64, .vcRedist2013X86, .vcRedist2012X64, .vcRedist2012X86, .vcRedist2010X64, .vcRedist2010X86:
            "Needed by older apps and games built with earlier versions of Visual Studio."
        case .directX: "Microsoft's DirectX helper libraries (D3DX, D3DCompiler) that many older games use. Fixes games that crash in d3dx, such as Assetto Corsa."
        case .dotnet48: "Needed by many tools, launchers and mod managers."
        }
    }

    var downloadSize: String {
        switch self {
        case .vcRedistX64: "25 MB"
        case .vcRedistX86: "14 MB"
        case .vcRedist2013X64, .vcRedist2013X86, .vcRedist2012X64: "7 MB"
        case .vcRedist2012X86: "6 MB"
        case .vcRedist2010X64: "10 MB"
        case .vcRedist2010X86: "9 MB"
        case .directX: "96 MB"
        case .dotnet48: "121 MB"
        }
    }

    var url: URL {
        switch self {
        case .vcRedistX64: URL(string: "https://aka.ms/vs/17/release/vc_redist.x64.exe")!
        case .vcRedistX86: URL(string: "https://aka.ms/vs/17/release/vc_redist.x86.exe")!
        case .vcRedist2013X64: URL(string: "https://download.visualstudio.microsoft.com/download/pr/10912041/cee5d6bca2ddbcd039da727bf4acb48a/vcredist_x64.exe")!
        case .vcRedist2013X86: URL(string: "https://download.visualstudio.microsoft.com/download/pr/10912113/5da66ddebb0ad32ebd4b922fd82e8e25/vcredist_x86.exe")!
        case .vcRedist2012X64: URL(string: "https://download.microsoft.com/download/1/6/B/16B06F60-3B20-4FF2-B699-5E9B7962F9AE/VSU_4/vcredist_x64.exe")!
        case .vcRedist2012X86: URL(string: "https://download.microsoft.com/download/1/6/B/16B06F60-3B20-4FF2-B699-5E9B7962F9AE/VSU_4/vcredist_x86.exe")!
        case .vcRedist2010X64: URL(string: "https://download.microsoft.com/download/1/6/5/165255E7-1014-4D0A-B094-B6A430A6BFFC/vcredist_x64.exe")!
        case .vcRedist2010X86: URL(string: "https://download.microsoft.com/download/1/6/5/165255E7-1014-4D0A-B094-B6A430A6BFFC/vcredist_x86.exe")!
        case .directX: URL(string: "https://download.microsoft.com/download/8/4/A/84A35BF1-DAFE-4AE8-82AF-AD2AE20B6B14/directx_Jun2010_redist.exe")!
        case .dotnet48: URL(string: "https://go.microsoft.com/fwlink/?linkid=2088631")!
        }
    }

    /// SHA-256 of Microsoft's file, for downloads whose address doesn't carry one. These releases
    /// never change, so the file is checked against them.
    var sha256: String? {
        switch self {
        case .vcRedist2013X64: "a4bba7701e355ae29c403431f871a537897c363e215cafe706615e270984f17c"
        case .vcRedist2013X86: "53b605d1100ab0a88b867447bbf9274b5938125024ba01f5105a9e178a3dcdbd"
        case .vcRedist2012X64: "681be3e5ba9fd3da02c09d7e565adfa078640ed66a0d58583efad2c1e3cc4064"
        case .vcRedist2012X86: "b924ad8062eaf4e70437c8be50fa612162795ff0839479546ce907ffa8d6e386"
        case .vcRedist2010X64: "f3b7a76d84d23f91957aa18456a14b4e90609e4ce8194c5653384ed38dada6f3"
        case .vcRedist2010X86: "99dce3c841cc6028560830f7866c9ce2928c98cf3256892ef8e6cf755147b0d8"
        case .directX: "053f76dcbb28802e23341b6a787e3b0791c0fa5c8d4d011b1044172dbf89c73b"
        case .vcRedistX64, .vcRedistX86, .dotnet48: nil
        }
    }

    var fileName: String {
        switch self {
        case .vcRedistX64: "vc_redist.x64.exe"
        case .vcRedistX86: "vc_redist.x86.exe"
        case .vcRedist2013X64, .vcRedist2012X64, .vcRedist2010X64: "vcredist_\(year)_x64.exe"
        case .vcRedist2013X86, .vcRedist2012X86, .vcRedist2010X86: "vcredist_\(year)_x86.exe"
        case .directX: "directx_Jun2010_redist.exe"
        case .dotnet48: "ndp48-x86-x64-allos-enu.exe"
        }
    }

    /// The Visual C++ release year of an older redistributable.
    private var year: Int {
        switch self {
        case .vcRedist2013X64, .vcRedist2013X86: 2013
        case .vcRedist2012X64, .vcRedist2012X86: 2012
        case .vcRedist2010X64, .vcRedist2010X86: 2010
        default: 0
        }
    }

    /// Microsoft's switches for an install that shows its progress window but needs no clicks.
    /// (DirectX is unpacked and its setup run separately: see BottleManager.installDependencies.)
    var installerArguments: [String] {
        switch self {
        case .vcRedistX64, .vcRedistX86, .vcRedist2013X64, .vcRedist2013X86, .vcRedist2012X64, .vcRedist2012X86:
            ["/install", "/passive", "/norestart"]
        case .vcRedist2010X64, .vcRedist2010X86, .dotnet48: ["/passive", "/norestart"]
        case .directX: ["/Q"]
        }
    }

    /// Whether the real runtime is in the bottle, judged by its files: Microsoft's DLLs, not Wine's
    /// stand-ins (Wine and CrossOver's engine ship placeholders and registry entries that claim a
    /// runtime is there; apps that check for the real files aren't fooled).
    func isPresent(prefix: URL) -> Bool {
        let windows = prefix.appendingPathComponent("drive_c/windows", isDirectory: true)
        let microsoft = { (path: String) in Self.isMicrosoftDLL(windows.appendingPathComponent(path)) }
        switch self {
        case .vcRedistX64: return microsoft("system32/vcruntime140.dll")
        case .vcRedistX86: return microsoft("syswow64/vcruntime140.dll")
        case .vcRedist2013X64: return microsoft("system32/msvcr120.dll")
        case .vcRedist2013X86: return microsoft("syswow64/msvcr120.dll")
        case .vcRedist2012X64: return microsoft("system32/msvcr110.dll")
        case .vcRedist2012X86: return microsoft("syswow64/msvcr110.dll")
        case .vcRedist2010X64: return microsoft("system32/msvcr100.dll")
        case .vcRedist2010X86: return microsoft("syswow64/msvcr100.dll")
        case .directX:
            // The newest 64-bit and 32-bit D3DX (a bottle without a 32-bit side only needs the first).
            let has32 = FileManager.default.fileExists(atPath: windows.appendingPathComponent("syswow64").path)
            return microsoft("system32/d3dx11_43.dll") && microsoft("system32/d3dcompiler_43.dll")
                && (!has32 || microsoft("syswow64/d3dx9_43.dll"))
        case .dotnet48:
            // The runtime, and Microsoft's loader that starts .NET programs (mscoree.dll).
            return ["Framework64", "Framework"].contains {
                FileManager.default.fileExists(atPath: windows.appendingPathComponent("Microsoft.NET/\($0)/v4.0.30319/clr.dll").path)
            } && microsoft("system32/mscoree.dll")
        }
    }

    /// An older Visual C++ runtime's DLLs that Wine also has stand-ins for. Microsoft's installer skips
    /// a file whose stand-in claims a newer version, so the stand-ins are cleared first and the bottle
    /// told to use Microsoft's (as winetricks does).
    var replacedDLLs: [String] {
        switch self {
        case .vcRedist2013X64, .vcRedist2013X86: ["msvcr120", "msvcp120", "vcomp120", "atl120"]
        case .vcRedist2012X64, .vcRedist2012X86: ["msvcr110", "msvcp110", "vcomp110", "atl110"]
        case .vcRedist2010X64, .vcRedist2010X86: ["msvcr100", "msvcp100", "vcomp100", "atl100"]
        default: []
        }
    }

    /// The Windows folder (system32 or syswow64) a dependency's files go into.
    var systemFolder: String {
        switch self {
        case .vcRedistX86, .vcRedist2013X86, .vcRedist2012X86, .vcRedist2010X86: "syswow64"
        default: "system32"
        }
    }

    /// DirectX helper libraries Wine also implements itself: after Microsoft's are installed, the
    /// bottle is told to use Microsoft's (Wine's are incomplete; Assetto Corsa crashes in d3dx11_43).
    /// Audio (XAudio, XACT) and controller (XInput) libraries stay Wine's, which work better on a Mac.
    static func directXHelperNames(inSystem32 folder: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { name in
            let lower = name.lowercased()
            guard lower.hasSuffix(".dll") else { return false }
            let base = String(lower.dropLast(4))
            let isHelper = base.hasPrefix("d3dx9_") || base.hasPrefix("d3dx10_") || base.hasPrefix("d3dx11_")
                || (base.hasPrefix("d3dcompiler_") && (Int(base.dropFirst("d3dcompiler_".count)) ?? 99) <= 43)
            return isHelper && isMicrosoftDLL(folder.appendingPathComponent(name))
        }.map { String($0.lowercased().dropLast(4)) }.sorted()
    }

    /// Copies the D3DX and D3DCompiler DLLs out of an unpacked DirectX package's CAB files: 64-bit ones
    /// into system32, 32-bit ones into syswow64 (when the bottle has a 32-bit side). Returns how many.
    static func installDirectXHelpers(from unpacked: URL, windows: URL) async throws -> Int {
        let fm = FileManager.default
        let cabs = ((try? fm.contentsOfDirectory(atPath: unpacked.path)) ?? []).filter { name in
            let lower = name.lowercased()
            return lower.hasSuffix(".cab") && ["d3dx9_", "d3dx10_", "d3dx11_", "d3dcompiler_"].contains { lower.contains($0) }
        }
        let work = unpacked.appendingPathComponent(".cab", isDirectory: true)
        defer { try? fm.removeItem(at: work) }
        var copied = 0
        for cab in cabs.sorted() {
            let target = windows.appendingPathComponent(cab.lowercased().contains("_x64") ? "system32" : "syswow64", isDirectory: true)
            guard fm.fileExists(atPath: target.path) else { continue }
            try? fm.removeItem(at: work)
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            _ = await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/tar"),
                                        ["-xf", unpacked.appendingPathComponent(cab).path, "-C", work.path],
                                        env: [:], onLine: { _ in })
            for name in (try? fm.contentsOfDirectory(atPath: work.path)) ?? [] where name.lowercased().hasSuffix(".dll") {
                let source = work.appendingPathComponent(name)
                guard isMicrosoftDLL(source) else { continue }
                let destination = target.appendingPathComponent(name.lowercased())
                try? fm.removeItem(at: destination)
                try fm.copyItem(at: source, to: destination)
                copied += 1
            }
        }
        return copied
    }

    /// A .reg file that makes Wine load Microsoft's copies of `names` first.
    static func nativeOverridesRegistry(_ names: [String]) -> String {
        (["Windows Registry Editor Version 5.00", "", #"[HKEY_CURRENT_USER\Software\Wine\DllOverrides]"#]
            + names.map { "\"\($0)\"=\"native,builtin\"" }).joined(separator: "\r\n") + "\r\n"
    }

    /// A DLL that's there and isn't one of Wine's own ("Wine builtin DLL" in its header).
    static func isMicrosoftDLL(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 2048)) ?? Data()
        return head.starts(with: Data("MZ".utf8)) && head.range(of: Data("Wine builtin DLL".utf8)) == nil
    }

    /// .NET 4.8's installer doesn't include mscoree.dll, the loader every .NET program starts through:
    /// on Windows 7 it comes from an update (KB958488) inside the .NET 4.0 package. This is that
    /// package, from Microsoft, with its SHA-256 (the same one winetricks checks).
    static let dotnet40URL = URL(string: "https://download.microsoft.com/download/9/5/A/95A9616B-7A37-4AF6-BC36-D6EA96C8DAAE/dotNetFx40_Full_x86_x64.exe")!
    static let dotnet40SHA256 = "65e064258f2e418816b304f646ff9e87af101e4c9552ab064bb74d281c38659f"
    static let loaderUpdate = "Windows6.1-KB958488-v6001-x64.msu"

    static func downloadDotnet40(to folder: URL) async throws -> URL {
        var request = URLRequest(url: dotnet40URL)
        request.setValue("Decanter", forHTTPHeaderField: "User-Agent")
        let (temporary, response) = try await URLSession.shared.download(for: request)
        guard isMicrosoftHost(response.url?.host),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false else {
            throw DecanterError("Couldn't download .NET's loader from Microsoft.")
        }
        let file = folder.appendingPathComponent("dotNetFx40_Full_x86_x64.exe")
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: temporary, to: file)
        guard try D3DMetalRuntime.sha256(of: file) == dotnet40SHA256 else {
            try? FileManager.default.removeItem(at: file)
            throw DecanterError(".NET's loader package didn't match Microsoft's checksum, so it wasn't used.")
        }
        return file
    }

    /// Downloads only ever come from Microsoft.
    static func isMicrosoftHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return ["microsoft.com", "visualstudio.microsoft.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// A 64-hex-digit checksum in a download address, as Microsoft's Visual C++ links carry.
    static func checksum(inPath url: URL) -> String? {
        url.pathComponents.first { $0.count == 64 && $0.allSatisfy(\.isHexDigit) }?.lowercased()
    }

    /// Downloads the installer to `folder`, refusing anything that isn't from Microsoft, isn't a
    /// Windows program, or doesn't match its checksum.
    func download(to folder: URL) async throws -> URL {
        var request = URLRequest(url: url)
        request.setValue("Decanter", forHTTPHeaderField: "User-Agent")
        let (temporary, response) = try await URLSession.shared.download(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw DecanterError("Couldn't download \(name) (HTTP \(http.statusCode)).")
        }
        guard Self.isMicrosoftHost(response.url?.host) else {
            throw DecanterError("\(name) didn't come from Microsoft's servers, so it wasn't used.")
        }
        let file = folder.appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: temporary, to: file)
        // Microsoft's Visual C++ links name each file's SHA-256; .NET comes from Microsoft's server
        // over HTTPS (Microsoft re-releases it, so a pinned checksum would go stale).
        if let expected = sha256 ?? response.url.flatMap(Self.checksum(inPath:)), try D3DMetalRuntime.sha256(of: file) != expected {
            try? FileManager.default.removeItem(at: file)
            throw DecanterError("\(name) didn't match Microsoft's checksum, so it wasn't installed.")
        }
        guard BottleManager.isWindowsExecutable(file) else {
            try? FileManager.default.removeItem(at: file)
            throw DecanterError("\(name)'s download isn't a Windows program.")
        }
        return file
    }
}
