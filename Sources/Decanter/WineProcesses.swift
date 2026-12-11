import CoreGraphics
import Darwin
import Foundation

/// Which Wine processes are running, which bottle (prefix) each belongs to, and whether any of
/// them is showing something. Used to clear processes that bottles leave behind.
enum WineProcesses {
    struct Process: Equatable {
        let pid: Int32
        /// The WINEPREFIX the process runs in, read from its own environment.
        let prefix: String
    }

    /// Every process of this user that runs in a Wine prefix.
    static func all() -> [Process] {
        var count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(count) + 64)
        count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
        let uid = getuid()
        return pids.prefix(Int(max(count, 0))).compactMap { pid in
            guard pid > 0, owner(of: pid) == uid, let prefix = environment(of: pid)["WINEPREFIX"] else { return nil }
            return Process(pid: pid, prefix: URL(fileURLWithPath: prefix).standardizedFileURL.path)
        }
    }

    /// Processes that have something on screen: a window, or a menu-bar icon (Steam in the menu bar).
    static func showingSomething() -> Set<Int32> {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return Set(windows.compactMap { $0[kCGWindowOwnerPID as String] as? Int32 })
    }

    /// True while a Decanter launcher for this bottle is still running (a game starting, Steam
    /// waiting to sign in): the bottle isn't idle even before anything shows.
    static func launcherRunning(forBottle id: UUID) -> Bool {
        let marker = "Decanter Bottles/\(id.uuidString)/"
        var count = proc_listallpids(nil, 0)
        guard count > 0 else { return false }
        var pids = [Int32](repeating: 0, count: Int(count) + 64)
        count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
        return pids.prefix(Int(max(count, 0))).contains { pid in
            pid > 0 && arguments(of: pid).contains { $0.contains(marker) && $0.hasSuffix("Contents/MacOS/launch") }
        }
    }

    static func terminate(_ pids: [Int32]) {
        for pid in pids { kill(pid, SIGTERM) }
        Thread.sleep(forTimeInterval: 1)
        for pid in pids where kill(pid, 0) == 0 { kill(pid, SIGKILL) }
    }

    // MARK: Reading a process

    private static func owner(of pid: Int32) -> uid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_uid
    }

    /// A process's arguments and environment (KERN_PROCARGS2: argc, executable path, arguments, environment).
    private static func procArgs(of pid: Int32) -> (args: [String], env: [String])? {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return nil }
        let argc = Int(buffer.withUnsafeBytes { $0.load(as: Int32.self) })
        var index = 4
        while index < size, buffer[index] != 0 { index += 1 }           // executable path
        while index < size, buffer[index] == 0 { index += 1 }           // padding
        var strings: [String] = []
        var start = index
        while index < size {
            if buffer[index] == 0 {
                if index > start { strings.append(String(decoding: buffer[start..<index], as: UTF8.self)) }
                else if strings.count >= argc { break }                // end of environment
                start = index + 1
            }
            index += 1
        }
        return (Array(strings.prefix(argc)), Array(strings.dropFirst(argc)))
    }

    static func arguments(of pid: Int32) -> [String] { procArgs(of: pid)?.args ?? [] }

    static func environment(of pid: Int32) -> [String: String] {
        var result: [String: String] = [:]
        for entry in procArgs(of: pid)?.env ?? [] {
            guard let equals = entry.firstIndex(of: "=") else { continue }
            result[String(entry[..<equals])] = String(entry[entry.index(after: equals)...])
        }
        return result
    }
}
