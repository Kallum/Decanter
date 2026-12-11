import AppKit
import Foundation

/// State shared by the bottle library, installer, and activity log.
@MainActor
final class AppModel: ObservableObject {
    @Published var sidebar: SidebarItem? = .pane(.bottles)
    @Published var log: [String] = []
    @Published var errorMessage: String?
    @Published private(set) var installingWine = false
    /// Apple Silicon without Rosetta 2: Wine (an Intel build) can't run until it's installed.
    @Published private(set) var rosettaMissing = false
    @Published private(set) var installingRosetta = false

    let bottles = BottleLibrary()

    /// The selected built-in page, if a page (not a bottle) is selected.
    var pane: Pane? {
        get { if case .pane(let page) = sidebar { page } else { nil } }
        set { sidebar = newValue.map(SidebarItem.pane) }
    }

    init() {
        bottles.onLog = { [weak self] line in self?.append(line) }
        Wine.applyRosettaFix()
        // A fresh Mac has no Rosetta 2: offer Apple's installer straight away.
        Task {
            if await !Wine.rosettaAvailable() {
                rosettaMissing = true
                installRosetta()
            }
        }
    }

    func installRosetta() {
        guard !installingRosetta else { return }
        installingRosetta = true
        Task {
            defer { installingRosetta = false }
            do {
                try await Wine.installRosetta { line in Task { @MainActor in self.append(line) } }
                rosettaMissing = false
            } catch {
                append("✖︎ \(error.localizedDescription)")
            }
        }
    }

    /// Adds a line to Activity, which keeps the newest 5,000.
    func append(_ line: String) {
        log.append(line)
        let excess = log.count - 5_000
        if excess > 0 { log.removeFirst(excess) }
    }

    func refresh() {
        bottles.reload()
    }

    func installWine() {
        guard !installingWine, bottles.defaultWine == nil else { return }
        installingWine = true
        append("▶︎ Installing Wine")
        Task {
            defer { installingWine = false }
            do {
                defer { Task { @MainActor in self.rosettaMissing = await !Wine.rosettaAvailable() } }
                try await Wine.install { line in
                    Task { @MainActor in self.append(line) }
                }
                bottles.reload()
            } catch {
                errorMessage = error.localizedDescription
                append("✖︎ \(error.localizedDescription)")
            }
        }
    }
}
