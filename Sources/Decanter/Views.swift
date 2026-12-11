import AppKit
import SwiftUI

@main
struct DecanterApp: App {
    @StateObject private var model = AppModel()
    @StateObject private var updates = UpdateCenter()

    init() {
        // Started with `swift run` there's no app bundle to tell macOS this is a normal app, so say it
        // here: that gives it a Dock icon and brings its window to the front.
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        WindowGroup("Decanter") {
            RootView().environmentObject(model).environmentObject(model.bottles).environmentObject(updates)
                .frame(minWidth: 1060, minHeight: 660)   // sidebar + three app tiles in a row + the settings column
                .sheet(isPresented: $updates.showWindow) {
                    UpdateSheet().environmentObject(updates).environmentObject(model.bottles)
                }
                .task {
                    model.bottles.installBuiltInD3DMetalIfNewer()
                    updates.startAutomaticChecks()
                }
        }
        .defaultSize(width: 1240, height: 820)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { updates.check(userInitiated: true) }
            }
            CommandGroup(after: .newItem) {
                Button("Run Command…") {
                    var bottleID: UUID?
                    if case .bottle(let id) = model.sidebar { bottleID = id }
                    model.bottles.runCommandRequest = RunCommandRequest(bottleID: bottleID)
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .help) {
                Button("Open Logs Folder") {
                    Paths.ensure(Paths.logs)
                    NSWorkspace.shared.open(Paths.logs)
                }
            }
        }
    }
}

enum Pane: String, CaseIterable, Identifiable {
    case bottles = "My Bottles", install = "Install"
    case activity = "Activity"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .bottles: "square.grid.2x2"
        case .install: "plus.app"
        case .activity: "terminal"
        }
    }
}

/// What the sidebar can select: one of Decanter's pages, or a bottle (by its permanent ID, so
/// renaming a bottle keeps it selected).
enum SidebarItem: Hashable {
    case pane(Pane)
    case bottle(UUID)
}

/// A value a view keeps between redraws, held with @StateObject. Decanter uses it where @State would
/// do, because @State is a macro and builds made with only the Command Line Tools can't expand it.
final class Box<T>: ObservableObject {
    @Published var value: T
    init(_ initial: T) { value = initial }
}

/// The title bar: the app's glowing icon, a serif "Decanter" wordmark with a slow shimmer, and a
/// frosted capsule saying where you are (with a live dot while a bottle runs).
struct BrandTitle: View {
    let page: String
    let symbol: String
    let detail: String
    let live: Bool

    /// Decanter's own icon file (macOS can hand back a cached generic icon for a freshly built app).
    static let icon: NSImage = Bundle.main.url(forResource: "AppIcon", withExtension: "icns").flatMap(NSImage.init(contentsOf:))
        ?? NSApp.applicationIconImage
    static let rose = Theme.rose
    static let wine = Theme.wine
    static let plum = Theme.plum

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(nsImage: Self.icon)
                    .resizable().interpolation(.high)
                    .frame(width: 24, height: 24)
                    .shadow(color: Self.wine.opacity(0.55), radius: 6)
                Wordmark()
            }
            HStack(spacing: 6) {
                if live { LiveDot() }
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(Self.rose)
                Text(page).font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary)
                if !detail.isEmpty {
                    Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .fixedSize()                                      // never squashed into "Ste… Runni…"
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(LinearGradient(colors: [Self.rose.opacity(0.45), Self.plum.opacity(0.25)],
                                                           startPoint: .leading, endPoint: .trailing), lineWidth: 0.8))
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Decanter, \(page)\(detail.isEmpty ? "" : ", \(detail)")")
    }
}

/// "Decanter" in New York, rose → wine → plum, with a highlight that sweeps across every few seconds.
private struct Wordmark: View {
    private let gradient = LinearGradient(colors: [BrandTitle.rose, BrandTitle.wine, BrandTitle.plum],
                                          startPoint: .leading, endPoint: .trailing)
    var body: some View {
        let text = Text("Decanter").font(.system(size: 19, weight: .semibold, design: .serif)).kerning(0.4)
        text.foregroundStyle(gradient)
            .overlay {
                TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                    let cycle = 6.0, sweep = 1.4
                    let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle)
                    let x = t < sweep ? CGFloat(t / sweep) * 1.8 - 0.4 : 2
                    LinearGradient(stops: [.init(color: .clear, location: x - 0.25),
                                           .init(color: .white.opacity(0.85), location: x),
                                           .init(color: .clear, location: x + 0.25)],
                                   startPoint: .leading, endPoint: .trailing)
                        .mask(text)
                        .blendMode(.plusLighter)
                }
                .allowsHitTesting(false)
            }
            .shadow(color: BrandTitle.wine.opacity(0.35), radius: 8, y: 1)
    }
}

/// A green dot that gently pulses while a bottle is running.
private struct LiveDot: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20)) { context in
            let phase = (sin(context.date.timeIntervalSinceReferenceDate * 2.4) + 1) / 2
            Circle().fill(Color.green)
                .frame(width: 7, height: 7)
                .shadow(color: .green.opacity(0.4 + 0.5 * phase), radius: 2 + 3 * phase)
        }
        .frame(width: 9, height: 9)
        .accessibilityHidden(true)
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var bottles: BottleLibrary
    @State private var columns: NavigationSplitViewVisibility = .all

    private var page: (name: String, symbol: String, live: Bool) {
        switch model.sidebar ?? .pane(.bottles) {
        case .pane(.bottles): return ("My Bottles", "square.grid.2x2.fill", !bottles.runningBottles.isEmpty)
        case .pane(.install): return ("Install", "plus.app.fill", false)
        case .pane(.activity): return ("Activity", "waveform.path.ecg", false)
        case .bottle(let id): return (bottles.bottle(id)?.displayName ?? "Bottle", "wineglass.fill", bottles.runningBottles.contains(id))
        }
    }

    private var pageSubtitle: String {
        switch model.sidebar ?? .pane(.bottles) {
        case .pane(.bottles):
            let count = bottles.bottles.count
            let running = bottles.runningBottles.count
            return (count == 1 ? "1 bottle" : "\(count) bottles") + (running > 0 ? " · \(running) running" : "")
        case .pane(.install): return "Launchers & apps"
        case .pane(.activity): return ""
        case .bottle(let id):
            guard let bottle = bottles.bottle(id) else { return "" }
            return bottles.runningBottles.contains(id) ? "Running" : bottle.graphics.shortLabel
        }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            List(selection: $model.sidebar) {
                Section("Bottles") {
                    // Icon in a frame as wide as the bottles' icons, so all the names line up.
                    Label {
                        Text(Pane.bottles.rawValue)
                    } icon: {
                        Image(systemName: Pane.bottles.icon).frame(width: 20)
                    }
                    .tag(SidebarItem.pane(.bottles))
                    ForEach(bottles.bottles) { bottle in
                        BottleSidebarRow(bottle: bottle)
                            .tag(SidebarItem.bottle(bottle.id))
                            .contextMenu { BottleContextMenu(bottle: bottle) }
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { InstallSidebarButton() }
            .frame(minWidth: 200, maxWidth: 260)               // the column width alone isn't enforced on macOS
            .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 260)   // widens only a little
            .toolbar(removing: .sidebarToggle)                 // replaced by Decanter's own, beside the window buttons
        } detail: {
            VStack(spacing: 0) {
                switch model.sidebar ?? .pane(.bottles) {
                case .pane(.bottles): MyBottlesView()
                case .pane(.install): InstallView()
                case .pane(.activity): ActivityView()
                case .bottle(let id): BottleDetailView(bottleID: id)
                }
            }
            // The page never gets narrower than its content fits (it did for a moment while the sidebar
            // slid back in, squeezing the side panel). The sidebar's widest (260) plus this still fits
            // the smallest window.
            .frame(minWidth: 780, maxWidth: .infinity, maxHeight: .infinity)
            .pageGlow()
            // The title is drawn by the page into the title bar, not placed in the toolbar: the toolbar
            // re-places its items in one jump when the sidebar opens or closes, while the page slides.
            // Drawn here, it moves with the page. Its gap from the page's edge follows where the page
            // actually is on every frame of the slide, so it clears the window buttons when the sidebar
            // is hidden without jumping when it opens or closes.
            .overlay(alignment: .topLeading) {
                GeometryReader { geometry in
                    let bar = geometry.safeAreaInsets.top
                    let pageEdge = geometry.frame(in: .global).minX
                    BrandTitle(page: page.name, symbol: page.symbol, detail: pageSubtitle, live: page.live)
                        .padding(.leading, max(18, 116 - pageEdge))
                        .frame(height: bar)
                        .offset(y: -bar + 3)                         // a touch below the window buttons
                        .allowsHitTesting(false)                // the title bar still drags the window
                }
            }
            .navigationTitle("Decanter")                       // for the Window menu and Mission Control
            .hidingWindowTitle()
            .toolbar {
                // Keeps the window's tall title bar (with no toolbar items it shrinks to a thin strip).
                ToolbarItem(placement: .navigation) {
                    Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
                }
            }
            .toolbarBackground(.hidden, for: .windowToolbar)   // title bar blends into the page: no band or seam
        }
        // Decanter's own sidebar button, fixed beside the window buttons whether the sidebar is shown or
        // not. It shows and hides the sidebar at once: the system's slide moves the page over without
        // resizing it, then snaps it narrower at the end (and the tiles jump rows), which looked like a glitch.
        .overlay(alignment: .topLeading) {
            Button {
                var instant = Transaction()
                instant.disablesAnimations = true
                withTransaction(instant) { columns = columns == .detailOnly ? .all : .detailOnly }
            } label: {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(columns == .detailOnly ? "Show Sidebar" : "Hide Sidebar")
            .accessibilityLabel(columns == .detailOnly ? "Show Sidebar" : "Hide Sidebar")
            .keyboardShortcut("s", modifiers: [.command, .control])
            .padding(.leading, 78)
            .padding(.top, 7)                                  // centred on the window buttons' line
            .ignoresSafeArea()
        }
        .sheet(isPresented: $bottles.showCreate) { CreateBottleSheet() }
        .sheet(item: $bottles.unlistedInstaller) { UnlistedInstallSheet(installer: $0.url) }
        .sheet(item: $bottles.runCommandRequest) { RunCommandSheet(request: $0) }
        .sheet(item: $bottles.dependenciesFor) { DependenciesSheet(bottle: $0) }
        .alert("Install “\(bottles.pendingInstall?.installer.lastPathComponent ?? "")”?",
               isPresented: Binding(get: { bottles.pendingInstall != nil }, set: { if !$0 { bottles.pendingInstall = nil } }),
               presenting: bottles.pendingInstall) { pending in
            Button("Install") {
                bottles.installApplication(pending.installer, into: pending.bottleID)
                model.sidebar = .bottle(pending.bottleID)
            }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text("Decanter runs this installer inside “\(bottles.bottle(pending.bottleID)?.displayName ?? "the bottle")”. Follow its steps; the apps it installs appear as tiles. Installers you didn't get from a source you trust can harm the bottle's files.")
        }
        .sheet(item: $bottles.renaming) { bottle in RenameBottleSheet(bottle: bottle) }
        .sheet(item: $bottles.d3dmetalSetupFor) { bottle in D3DMetalSetupSheet(bottle: bottle) }
        .alert("Bottle problem", isPresented: Binding(get: { bottles.errorMessage != nil }, set: { if !$0 { bottles.errorMessage = nil } })) {
            Button("Show Activity") { bottles.errorMessage = nil; model.pane = .activity }
            Button("OK", role: .cancel) { bottles.errorMessage = nil }
        } message: { Text(bottles.errorMessage ?? "") }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh()
        }
        .alert("Wine installation failed", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("Show Activity") { model.errorMessage = nil; model.pane = .activity }
            Button("OK", role: .cancel) { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
        .alert("Delete \(bottles.pendingDelete?.displayName ?? "Bottle")?", isPresented: Binding(
            get: { bottles.pendingDelete != nil }, set: { if !$0 { bottles.pendingDelete = nil } })) {
            Button("Cancel", role: .cancel) { bottles.pendingDelete = nil }
            Button("Delete Bottle", role: .destructive) {
                guard let bottle = bottles.pendingDelete else { return }
                bottles.pendingDelete = nil
                model.sidebar = .pane(.bottles)
                bottles.delete(bottle.id)
            }
        } message: {
            Text("This permanently removes the bottle, its installed apps and games, generated launchers, and bottle logs.")
        }
    }
}

// MARK: - Activity

/// Everything Decanter and Wine have reported, newest at the bottom, which stays in view as lines arrive.
struct ActivityView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            ScrollViewReader { scroller in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(model.log.indices, id: \.self) { row in
                            Text(model.log[row])
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }
                .onChange(of: model.log.count) { _, count in
                    guard count > 0 else { return }
                    scroller.scrollTo(count - 1, anchor: .bottom)
                }
            }
        }
    }

    private var toolbar: some View {
        HStack {
            Spacer()
            Button("Copy Log") {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(model.log.joined(separator: "\n"), forType: .string)
            }
            Button("Clear") { model.log = [] }
        }
        .padding(8)
    }
}

extension View {
    /// The terminal prompt replaces the plain title on macOS 15 and later.
    @ViewBuilder func hidingWindowTitle() -> some View {
        if #available(macOS 15, *) { self.toolbar(removing: .title) } else { self }
    }
}
