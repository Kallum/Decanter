import AppKit
import Darwin

// decanter-spinner <match> <launcher-pid> [timeout-seconds]
//
// Shows a small spinning wheel next to the pointer while a Windows program opens, because macOS
// doesn't let one app change the pointer over other apps. Decanter's .app launchers start it in the
// background. It goes away as soon as a new Wine program shows up in the Dock (the first "wine"
// app that wasn't running when the spinner started), when a window appears whose process's command
// line contains <match> (for example `steamapps\common\Pummel Party\`, compared case-insensitively),
// when <launcher-pid> exits (0 = don't watch it), or after the timeout (default and most 30 s).
//
// It must never get stuck on screen, so beyond those checks:
// - the timeout is capped at 30 s, and a kernel alarm ends the process 2 s after it no matter what
//   state the app is in (even if its run loop were blocked);
// - only one spinner runs at a time: a new one ends the previous one, and a replaced one exits;
// - bad arguments mean no spinner at all.

let maximumTimeout: TimeInterval = 30
let arguments = CommandLine.arguments
let launcherPID: pid_t = {
    guard arguments.count >= 3, !arguments[1].isEmpty, let pid = pid_t(arguments[2]), pid >= 0 else {
        FileHandle.standardError.write(Data("usage: decanter-spinner <match> <launcher-pid> [timeout-seconds]\n".utf8))
        exit(64)
    }
    return pid
}()
let match = arguments[1].lowercased()
let timeout = min(max(arguments.count > 3 ? (TimeInterval(arguments[3]) ?? maximumTimeout) : maximumTimeout, 1), maximumTimeout)

// The last resort: SIGALRM's default action ends the process, with no help from this code.
signal(SIGALRM, SIG_DFL)
alarm(UInt32(timeout) + 2)

// One spinner at a time. The file holds the current spinner's PID.
let ownerFile = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("decanter-spinner.pid")
if let text = try? String(contentsOf: ownerFile, encoding: .utf8), let previous = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)),
   previous > 0, previous != getpid(), commandLine(of: previous)?.contains("decanter-spinner") == true {
    kill(previous, SIGTERM)
}
try? String(getpid()).write(to: ownerFile, atomically: true, encoding: .utf8)
/// False once a newer spinner has taken over.
func isCurrentSpinner() -> Bool {
    (try? String(contentsOf: ownerFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) == String(getpid())
}

/// A process's arguments (KERN_PROCARGS2), joined with spaces. Wine shows Windows programs by their
/// Windows path, e.g. "C:\Program Files (x86)\Steam\steamapps\common\Game\Game.exe".
func commandLine(of pid: pid_t) -> String? {
    var size = 0
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
    var buffer = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
    let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
    var index = MemoryLayout<Int32>.size
    while index < size && buffer[index] != 0 { index += 1 }      // executable path
    while index < size && buffer[index] == 0 { index += 1 }      // padding
    var parts: [String] = []
    while parts.count < argc && index < size {
        let start = index
        while index < size && buffer[index] != 0 { index += 1 }
        parts.append(String(decoding: buffer[start..<index], as: UTF8.self))
        index += 1
    }
    return parts.joined(separator: " ")
}

@MainActor
final class PointerSpinner {
    private let side: CGFloat = 30
    private let panel: NSPanel
    private let started = Date()
    private var matches: [pid_t: Bool] = [:]
    private var timers: [Timer] = []
    /// Wine programs already in the Dock when the spinner started (say, Steam when a game opens).
    private let wineAppsAtStart = PointerSpinner.wineAppPIDs()

    /// Running Wine programs macOS shows in the Dock. Their executable is Wine's loader (…/wine).
    static func wineAppPIDs() -> Set<pid_t> {
        Set(NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, app.executableURL?.lastPathComponent == "wine" else { return nil }
            return app.processIdentifier
        })
    }

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: side, height: side),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]

        let background = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: side, height: side))
        background.material = .hudWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = side / 2
        background.layer?.masksToBounds = true
        let wheel = NSProgressIndicator(frame: NSRect(x: (side - 18) / 2, y: (side - 18) / 2, width: 18, height: 18))
        wheel.style = .spinning
        wheel.controlSize = .small
        wheel.isIndeterminate = true
        wheel.startAnimation(nil)
        background.addSubview(wheel)
        panel.contentView = background
    }

    func start() {
        follow()
        panel.orderFrontRegardless()
        timers.append(Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { _ in
            MainActor.assumeIsolated { self.follow() }
        })
        timers.append(Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { _ in
            MainActor.assumeIsolated { self.check() }
        })
    }

    /// Sits just below and to the right of the pointer, like the system's busy badge.
    private func follow() {
        let pointer = NSEvent.mouseLocation
        panel.setFrameOrigin(NSPoint(x: pointer.x + 12, y: pointer.y - 12 - side))
    }

    private func check() {
        if Date().timeIntervalSince(started) > timeout { finish() }
        if !isCurrentSpinner() { finish() }
        if launcherPID > 0, kill(launcherPID, 0) != 0, errno == ESRCH { finish() }   // launch ended
        if !PointerSpinner.wineAppPIDs().subtracting(wineAppsAtStart).isEmpty { finish() }   // first Wine app is up
        if programHasWindow() { finish() }
    }

    private func programHasWindow() -> Bool {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return false }
        for window in windows {
            guard (window[kCGWindowLayer as String] as? Int) == 0,
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: Double],
                  (bounds["Width"] ?? 0) >= 64, (bounds["Height"] ?? 0) >= 64 else { continue }
            if let known = matches[pid] {
                if known { return true }
                continue
            }
            let isProgram = commandLine(of: pid)?.lowercased().contains(match) == true
            matches[pid] = isProgram
            if isProgram { return true }
        }
        return false
    }

    private func finish() {
        timers.forEach { $0.invalidate() }
        panel.orderOut(nil)
        if isCurrentSpinner() { try? FileManager.default.removeItem(at: ownerFile) }
        exit(0)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)   // no Dock icon, no menu bar, never takes focus
MainActor.assumeIsolated {
    let spinner = PointerSpinner()
    spinner.start()
    withExtendedLifetime(spinner) { app.run() }
}
