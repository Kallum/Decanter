import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Shared pieces

extension BottleKind {
    var symbol: String {
        switch self {
        case .general: "shippingbox.fill"
        case .launcher: "gamecontroller.fill"
        }
    }

    var tint: Color {
        switch self {
        case .general: .gray
        case .launcher: .blue
        }
    }

    var summary: String {
        switch self {
        case .general: "General-purpose bottle"
        case .launcher(let id): "\(Catalog.recipe(id)?.name ?? id) launcher bottle"
        }
    }
}

struct BottleIcon: View {
    @EnvironmentObject var bottles: BottleLibrary
    let bottle: Bottle
    var size: CGFloat = 44

    var body: some View {
        if let program = bottle.programs.first,
           let logo = BottleLauncher.logo(for: program, bottle: bottle, prefix: bottles.store(for: bottle.id).prefixURL(for: bottle.id)) {
            Image(nsImage: logo).resizable().scaledToFit().frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: size * 0.22))
        } else if case .launcher(let id) = bottle.kind, let recipe = Catalog.recipe(id) {
            RecipeTile(recipe: recipe, size: size)
        } else {
            genericIcon
        }
    }

    private var genericIcon: some View {
        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .fill(bottle.kind.tint.gradient)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: bottle.kind.symbol)
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }
}

struct ProgramLogo: View {
    @EnvironmentObject var bottles: BottleLibrary
    let program: BottleProgram
    let bottle: Bottle
    var size: CGFloat = 48

    var body: some View {
        Group {
            if let logo = BottleLauncher.logo(for: program, bottle: bottle, prefix: bottles.store(for: bottle.id).prefixURL(for: bottle.id)) {
                Image(nsImage: logo).resizable().scaledToFit()
            } else {
                RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                    .fill(Color.gray.gradient)
                    .overlay { Image(systemName: "app.fill").font(.system(size: size * 0.42)).foregroundStyle(.white) }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
    }
}

struct StatusBadge: View {
    let status: BottleStatus
    var body: some View {
        HStack(spacing: 4) {
            switch status {
            case .working: ProgressView().controlSize(.mini)
            case .running: Image(systemName: "play.circle.fill")
            case .ready: Image(systemName: "checkmark.circle.fill")
            case .needsAttention: Image(systemName: "exclamationmark.triangle.fill")
            }
            Text(status.label).lineLimit(1)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 8).padding(.vertical, 3)
        .foregroundStyle(color)
        .background(color.opacity(0.15), in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Status: \(status.label)")
    }

    private var color: Color {
        switch status {
        case .working: .blue
        case .running: .teal
        case .ready: .green
        case .needsAttention: .orange
        }
    }
}

struct BottleSidebarRow: View {
    @EnvironmentObject var bottles: BottleLibrary
    let bottle: Bottle
    var body: some View {
        HStack {
            // A Label like the My Bottles row, so both names start at the same place.
            Label { Text(bottle.displayName) } icon: { BottleIcon(bottle: bottle, size: 20) }
            Spacer()
            switch bottles.status(of: bottle) {
            case .working: ProgressView().controlSize(.mini)
            case .running: Image(systemName: "play.circle.fill").foregroundStyle(.teal).accessibilityLabel("Running")
            case .needsAttention: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                .accessibilityLabel("Needs attention")
            case .ready: EmptyView()
            }
        }
    }
}

struct BottleContextMenu: View {
    @EnvironmentObject var bottles: BottleLibrary
    @EnvironmentObject var model: AppModel
    let bottle: Bottle
    var body: some View {
        Button("Open") { model.sidebar = .bottle(bottle.id) }
        Button("Rename…") { bottles.renaming = bottle }
        Button("Delete Bottle…", systemImage: "trash", role: .destructive) { bottles.pendingDelete = bottle }
            .disabled(bottles.runningBottles.contains(bottle.id))   // stop it first
        Divider()
        Button("Show in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([bottles.store(for: bottle.id).directory(for: bottle.id)])
        }
    }
}

// MARK: - My Bottles

struct MyBottlesView: View {
    @EnvironmentObject var bottles: BottleLibrary
    @EnvironmentObject var model: AppModel
    @StateObject private var storageError = Box<String?>(nil)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PageHeader(title: "My Bottles", subtitle: "Each bottle is its own Windows world: a C: drive, settings and the apps inside.") {
                    Button("Add Storage…", systemImage: "externaldrive.badge.plus") { chooseStorage() }
                    Button { bottles.showCreate = true } label: { Label("Create Bottle", systemImage: "plus") }
                        .buttonStyle(.borderedProminent)
                        .disabled(!bottles.hasAvailableStorage)
                        .keyboardShortcut("n", modifiers: [.command, .shift])
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Bottle Storages", systemImage: "internaldrive").font(.callout.weight(.semibold))
                        Spacer()
                        Button { bottles.refreshStorages() } label: {
                            if bottles.refreshingStorages { ProgressView().controlSize(.small) }
                            else { Image(systemName: "arrow.clockwise") }
                        }
                        .buttonStyle(.borderless)
                        .disabled(bottles.refreshingStorages)
                        .help("Refresh bottles on connected drives")
                        .accessibilityLabel("Refresh bottle storages")
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(bottles.storageLocations) { location in
                            HStack(spacing: 8) {
                                Image(systemName: location.id == BottleStorageLocation.local.id ? "internaldrive" : "externaldrive")
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(location.name).font(.callout.weight(.medium))
                                    Text(location.root.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                }
                                Spacer()
                                if !location.isAvailable { Text("Disconnected").font(.caption).foregroundStyle(.orange) }
                                if location.id != BottleStorageLocation.local.id {
                                    Button("Remove") {
                                        do { try bottles.removeStorage(location); storageError.value = nil }
                                        catch { storageError.value = error.localizedDescription }
                                    }
                                    .disabled(!location.isAvailable)
                                }
                            }
                        }
                        if let message = storageError.value { Text(message).font(.caption).foregroundStyle(.red) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .card(hover: false, padding: 14)
                if model.rosettaMissing { RosettaBanner() }
                if bottles.defaultWine == nil { WineMissingBanner() }
                SectionHeading(title: "Your Bottles").padding(.top, 6)
                if bottles.bottles.isEmpty && bottles.damaged.isEmpty {
                    ContentUnavailableView {
                        Label("No bottles yet", systemImage: "shippingbox")
                    } description: {
                        Text("Create an empty bottle to install Windows applications into.")
                    } actions: {
                        Button("Create Bottle") { bottles.showCreate = true }
                            .disabled(!bottles.hasAvailableStorage)
                    }
                    .frame(maxWidth: .infinity, minHeight: 280)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 240, maximum: 320), spacing: 18)], alignment: .leading, spacing: 16) {
                        ForEach(bottles.bottles) { bottle in
                            Button { model.sidebar = .bottle(bottle.id) } label: { BottleCard(bottle: bottle) }
                                .buttonStyle(.plain)
                                .installerDropTarget(bottle: bottle, radius: 16)
                                .contextMenu { BottleContextMenu(bottle: bottle) }
                                .accessibilityHint("Opens the bottle")
                        }
                        ForEach(bottles.damaged) { DamagedBottleCard(item: $0) }
                    }
                }
            }
            .padding(32)
        }
    }

    private func chooseStorage() {
        let panel = NSOpenPanel()
        panel.title = "Add Bottle Storage"
        panel.message = "Choose an external drive or a folder on it. Decanter will create a Decanter/Bottles folder there."
        panel.prompt = "Add Storage"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard url.path.hasPrefix("/Volumes/") else {
            bottles.errorMessage = "Choose a folder on an external drive."
            return
        }
        do { try bottles.addStorage(volumeRoot: url); storageError.value = nil }
        catch { storageError.value = error.localizedDescription }
    }
}

/// Apple Silicon without Rosetta 2. Decanter offers to install it at launch; this stays until it's done.
struct RosettaBanner: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        HStack {
            Label(model.installingRosetta ? "Installing Rosetta 2…" : "Rosetta 2 is needed. Wine is built for Intel Macs, and Rosetta lets it run on Apple Silicon.",
                  systemImage: "cpu")
                .foregroundStyle(.orange)
            Spacer()
            if model.installingRosetta { ProgressView().controlSize(.small) }
            Button("Install Rosetta") { model.installRosetta() }
                .disabled(model.installingRosetta)
        }
        .padding(12)
        .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct WineMissingBanner: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        HStack {
            Label(model.installingWine ? "Installing Wine…" : "Wine isn't installed yet. Bottles need it to run Windows programs.", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Spacer()
            if model.installingWine { ProgressView().controlSize(.small) }
            Button("Install Wine") { model.installWine() }
                .disabled(model.installingWine)
        }
        .padding(12)
        .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct BottleCard: View {
    @EnvironmentObject var bottles: BottleLibrary
    let bottle: Bottle

    private func workingLine(_ status: BottleStatus) -> String? {
        if case .working = status { return bottles.lastLine[bottle.id] }
        return nil
    }

    var body: some View {
        let status = bottles.status(of: bottle)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                BottleIcon(bottle: bottle, size: 50)
                    .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
                Spacer()
                StatusBadge(status: status)
            }
            Text(bottle.displayName).font(.system(.title3, design: .serif).weight(.semibold)).lineLimit(1)
            VStack(alignment: .leading, spacing: 3) {
                Text("\(bottle.windowsVersion.label) · \(bottle.graphics.shortLabel)")
                Text(appsLabel)
            }
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            // Always takes its line, empty when idle, so the card doesn't grow and shrink as work starts and ends.
            Text(workingLine(status) ?? " ").font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                .accessibilityHidden(workingLine(status) == nil)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 156, alignment: .topLeading)
        .background(alignment: .topLeading) {
            // A soft glow in the bottle's own colour behind its icon.
            RadialGradient(colors: [(status == .running ? Color.teal : Color.accentColor).opacity(0.16), .clear],
                           center: .topLeading, startRadius: 0, endRadius: 170)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .card(radius: 16)
        .contentShape(RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }

    private var appsLabel: String {
        let games = bottle.programs.filter { $0.steamAppID != nil }.count
        let apps = bottle.programs.count - games
        var parts: [String] = []
        if apps > 0 { parts.append(apps == 1 ? "1 app" : "\(apps) apps") }
        if games > 0 { parts.append(games == 1 ? "1 game" : "\(games) games") }
        return parts.isEmpty ? "Empty" : parts.joined(separator: ", ")
    }
}

/// A bottle folder Decanter couldn't read. It is shown so nothing disappears silently; it's never deleted for you.
struct DamagedBottleCard: View {
    let item: DamagedBottle
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "exclamationmark.triangle.fill").font(.title2).foregroundStyle(.orange)
                Spacer()
                StatusBadge(status: .needsAttention(item.reason))
            }
            Text("Unreadable bottle").font(.headline)
            Text(item.reason).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.directory]) }
                .controlSize(.small)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 156, alignment: .topLeading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.orange.opacity(0.5)))
    }
}

// MARK: - Create and rename

struct CreateBottleSheet: View {
    @EnvironmentObject var bottles: BottleLibrary
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var name = Box("")
    @StateObject private var version = Box(WindowsVersion.default)
    @StateObject private var customWine = Box<String?>(nil)
    @StateObject private var error = Box<String?>(nil)
    @StateObject private var storageID = Box(BottleStorageLocation.local.id)
    @StateObject private var showAdvanced = Box(false)

    private var hasWine: Bool { customWine.value != nil || bottles.defaultWine != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Create Bottle").font(.title2.bold()).padding([.top, .horizontal], 20)
            Form {
                TextField("Name", text: $name.value, prompt: Text("e.g. Office Apps"))
                    .onSubmit(create)
                Picker("Storage", selection: $storageID.value) {
                    ForEach(bottles.storageLocations) { location in
                        Text(location.name + (location.isAvailable ? "" : " (Disconnected)"))
                            .tag(location.id)
                            .disabled(!location.isAvailable)
                    }
                }
                Picker("Windows version", selection: $version.value) {
                    ForEach(WindowsVersion.allCases) { Text($0.label).tag($0) }
                }
                Text("This is the Windows version Wine reports to programs. It isn't a copy of Windows, and it doesn't guarantee a program will work. You can change it later.")
                    .font(.caption).foregroundStyle(.secondary)
                Section {
                    Button {
                        showAdvanced.value.toggle()
                    } label: {
                        HStack {
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .rotationEffect(.degrees(showAdvanced.value ? 90 : 0))
                            Text("Advanced")
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showAdvanced.value ? "Hide advanced options" : "Show advanced options")
                    if showAdvanced.value {
                        LabeledContent("Wine") {
                            HStack {
                                Text(customWine.value.map { URL(fileURLWithPath: $0).path(percentEncoded: false) }
                                     ?? "Decanter’s Wine").lineLimit(1).truncationMode(.middle)
                                Button("Choose…", action: chooseWine)
                                if customWine.value != nil { Button("Reset") { customWine.value = nil } }
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)     // grows when Advanced opens
            .animation(.default, value: showAdvanced.value)
            if !hasWine {
                Label("Install Wine from the Install page first.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).padding(.horizontal, 20)
            }
            if let message = error.value {
                Label(message, systemImage: "exclamationmark.circle.fill").foregroundStyle(.red).padding(.horizontal, 20)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create", action: create)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.value.trimmingCharacters(in: .whitespaces).isEmpty || !hasWine)
            }
            .padding(20)
        }
        .frame(width: 500)
    }

    private func create() {
        guard hasWine else { return }
        do {
            let (bottle, _) = try bottles.create(name: name.value, windowsVersion: version.value,
                                                 customWinePath: customWine.value, storageID: storageID.value)
            model.sidebar = .bottle(bottle.id)
            dismiss()
        } catch {
            self.error.value = error.localizedDescription
        }
    }

    private func chooseWine() {
        let panel = NSOpenPanel()
        panel.message = "Choose a wine or wine64 binary for this bottle"
        panel.canChooseFiles = true
        panel.treatsFilePackagesAsDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if FileManager.default.isExecutableFile(atPath: url.path) {
            customWine.value = url.path
            error.value = nil
        } else {
            error.value = "That file isn't an executable wine binary."
        }
    }
}

/// Sets up D3DMetal: the CrossOver-patched Wine engine (downloaded) and D3DMetal itself (imported
/// from the user's own Game Porting Toolkit download, since Apple doesn't allow redistributing it).
struct D3DMetalSetupSheet: View {
    @EnvironmentObject var bottles: BottleLibrary
    @Environment(\.dismiss) private var dismiss
    let bottle: Bottle

    var body: some View {
        let _ = bottles.d3dmetalRevision          // re-read the runtime's state after each step
        let busy = bottles.d3dmetalWork != nil
        let current = bottles.bottle(bottle.id) ?? bottle
        VStack(alignment: .leading, spacing: 14) {
            Text("Set Up D3DMetal").font(.title3.bold())
            Text("D3DMetal is Apple's DirectX 11 and 12 to Metal translator from the Game Porting Toolkit. It runs in a separate, CrossOver-patched Wine, and Steam games in this bottle start directly with Steam running so the Steam overlay works.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            if let version = D3DMetalRuntime.bundledVersion {
                step(done: D3DMetalRuntime.isReady,
                     title: "D3DMetal \(version) is built into Decanter",
                     detail: D3DMetalRuntime.isReady
                        ? "Set up and ready."
                        : D3DMetalRuntime.isEngineInstalled
                            ? "One click installs it."
                            : "One click installs it and downloads the Wine engine (\(D3DMetalRuntime.engineDownloadSize), once) from github.com/frankea/Whisky, checked against its published checksum.") {
                    EmptyView()
                }
            } else {
                manualSteps
            }

            if let work = bottles.d3dmetalWork {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(work).font(.callout) }
            }
            Text("D3DMetal is Apple software for testing and evaluating games on Mac. Apple's licence allows sharing it only for free (non-commercially), on Macs, with its licence included. Don't sell or charge for Decanter builds that include it.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            HStack {
                if D3DMetalRuntime.bundled == nil {
                    Link("Get the Game Porting Toolkit", destination: URL(string: "https://developer.apple.com/games/game-porting-toolkit/")!)
                        .font(.callout)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                if D3DMetalRuntime.bundled != nil && !D3DMetalRuntime.isReady {
                    Button("Set Up and Use D3DMetal") { bottles.setUpD3DMetal(for: bottle.id) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(busy)
                } else {
                    Button(current.graphics == .d3dmetal ? "Done" : "Use D3DMetal") {
                        if current.graphics != .d3dmetal { bottles.setGraphics(.d3dmetal, for: bottle.id) }
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy || !D3DMetalRuntime.isReady)
                }
            }
        }
        .padding(20)
        .frame(width: 500)
    }

    @ViewBuilder private var manualSteps: some View {
        let busy = bottles.d3dmetalWork != nil
            step(done: D3DMetalRuntime.isEngineInstalled,
                 title: "Wine engine",
                 detail: D3DMetalRuntime.isEngineInstalled
                    ? "Installed (Whisky engine \(D3DMetalRuntime.engineVersion), Wine with CrossOver's macOS patches)."
                    : "Downloads \(D3DMetalRuntime.engineDownloadSize) from github.com/frankea/Whisky and checks it against its published checksum.") {
                Button(!D3DMetalRuntime.isEngineInstalled ? "Download" : D3DMetalRuntime.isEngineCurrent ? "Reinstall" : "Update") { bottles.installD3DMetalEngine() }
                    .disabled(busy)
            }

            step(done: D3DMetalRuntime.isImported,
                 title: "D3DMetal from Apple",
                 detail: D3DMetalRuntime.importedVersion.map { "D3DMetal \($0) imported." }
                    ?? "Choose the Game Porting Toolkit you downloaded from developer.apple.com (the .dmg). Tested with versions 3.0 and 4.0 beta 3.") {
                Button(D3DMetalRuntime.isImported ? "Choose Another…" : "Choose…", action: chooseToolkit).disabled(busy)
            }

            Divider()
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "person.2").foregroundStyle(.secondary).font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Share with a friend").font(.headline)
                    Text("Export saves the engine and D3DMetal as one zip, with no bottles, accounts or games. A friend imports it here instead of both steps above. Only import setups from people you trust.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 6) {
                    Button("Import a Setup…", action: chooseSetup).disabled(busy)
                    Button("Export…", action: exportSetup).disabled(busy || !D3DMetalRuntime.canExport)
                }
            }

    }

    private func step(done: Bool, title: String, detail: String, @ViewBuilder action: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(done ? .green : .secondary).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            action()
        }
    }

    private func chooseToolkit() {
        let panel = NSOpenPanel()
        panel.title = "Choose the Game Porting Toolkit"
        panel.message = "Choose Apple's Game Porting Toolkit download (.dmg), or a Game Porting Toolkit app or folder."
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        if panel.runModal() == .OK, let url = panel.url { bottles.importD3DMetal(from: url) }
    }

    private func chooseSetup() {
        let panel = NSOpenPanel()
        panel.title = "Import a D3DMetal Setup"
        panel.message = "Choose a D3DMetal setup (.zip) exported by Decanter."
        panel.allowedContentTypes = [.zip]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { bottles.importD3DMetalSetup(from: url) }
    }

    private func exportSetup() {
        let panel = NSSavePanel()
        panel.title = "Export the D3DMetal Setup"
        panel.message = "Free sharing only: Apple's licence doesn't allow selling or charging for D3DMetal."
        panel.nameFieldStringValue = "\(D3DMetalRuntime.sharedFolderName).zip"
        panel.allowedContentTypes = [.zip]
        if panel.runModal() == .OK, let url = panel.url { bottles.exportD3DMetalSetup(to: url) }
    }
}

struct RenameBottleSheet: View {
    @EnvironmentObject var bottles: BottleLibrary
    @Environment(\.dismiss) private var dismiss
    let bottle: Bottle
    @StateObject private var name: Box<String>
    @StateObject private var error = Box<String?>(nil)

    init(bottle: Bottle) {
        self.bottle = bottle
        _name = StateObject(wrappedValue: Box(bottle.displayName))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename “\(bottle.displayName)”").font(.title3.bold())
            TextField("Name", text: $name.value).textFieldStyle(.roundedBorder).onSubmit(rename)
            Text("Only the name changes. The bottle's files and everything installed in it stay where they are.")
                .font(.caption).foregroundStyle(.secondary)
            if let message = error.value {
                Label(message, systemImage: "exclamationmark.circle.fill").foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Rename", action: rename).keyboardShortcut(.defaultAction)
                    .disabled(name.value.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private func rename() {
        do {
            try bottles.rename(bottle.id, to: name.value)
            dismiss()
        } catch {
            self.error.value = error.localizedDescription
        }
    }
}

// MARK: - Bottle detail

struct BottleDetailView: View {
    @EnvironmentObject var bottles: BottleLibrary
    let bottleID: UUID

    var body: some View {
        if let bottle = bottles.bottle(bottleID) {
            HStack(alignment: .top, spacing: 0) {
                BottleOverview(bottle: bottle)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                Divider()
                BottlePanel(bottle: bottle).frame(width: 300)
            }
        } else {
            ContentUnavailableView("Bottle not found", systemImage: "shippingbox",
                                   description: Text("It may have been removed outside Decanter."))
        }
    }
}

private struct BottleOverview: View {
    @EnvironmentObject var bottles: BottleLibrary
    let bottle: Bottle

    var body: some View {
        let status = bottles.status(of: bottle)
        let issues = bottles.issues[bottle.id] ?? []
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 16) {
                BottleIcon(bottle: bottle, size: 64)
                    .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(bottle.displayName).font(Theme.pageTitle(32)).lineLimit(1).truncationMode(.tail)
                        Button { bottles.renaming = bottle } label: { Image(systemName: "pencil") }
                            .buttonStyle(.borderless)
                            .help("Rename")
                            .accessibilityLabel("Rename bottle")
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) { headerFacts(status: status) }
                        VStack(alignment: .leading, spacing: 4) { headerFacts(status: status) }
                    }
                    .font(.callout).foregroundStyle(.secondary)
                }
            }
            if case .working(let what) = status {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(what)
                    Text(bottles.lastLine[bottle.id] ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            } else if !issues.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(issues, id: \.message) { issue in
                        Label(issue.message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    if case .launcher(let id) = bottle.kind, let recipe = Catalog.recipe(id), recipe.support.canInstall {
                        Button("Install \(recipe.name) Again") { bottles.reinstall(recipe, into: bottle.id) }
                            .disabled(bottles.defaultWine == nil && bottle.customWinePath == nil)
                    } else if issues.contains(.setupIncomplete) || issues.contains(.prefixMissing) {
                        Button("Finish Setup") { bottles.setUp(bottle.id) }
                            .disabled(bottles.defaultWine == nil && bottle.customWinePath == nil)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
            }
            Divider()
            if bottle.programs.isEmpty {
                ContentUnavailableView {
                    Label("No applications yet", systemImage: "app.dashed")
                } description: {
                    Text("Drop a Windows installer (.exe or .msi) here, or choose one, to install an app into this bottle.")
                } actions: {
                    Button("Install Application…") {
                        if let file = InstallerPicker.choose() { bottles.installApplication(file, into: bottle.id) }
                    }
                    .disabled(bottles.activity[bottle.id] != nil || bottle.state != .ready)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                SectionHeading(title: bottle.kind == .general ? "Applications" : "Launcher and Games")
                // Only the tiles scroll (when the window is too short to show them all); the bottle's
                // name and details stay put above them.
                ScrollView {
                    BottleDesktop(bottle: bottle)
                }
                .scrollIndicators(.automatic)
                .frame(maxHeight: .infinity, alignment: .top)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
        .padding(32)
        .installerDropTarget(bottle: bottle)
    }

    @ViewBuilder private func headerFacts(status: BottleStatus) -> some View {
        StatusBadge(status: status).fixedSize()
        Label(bottle.windowsVersion.label, systemImage: "window.vertical.closed").fixedSize()
        Text(bottle.kind.summary).fixedSize()
    }
}

private struct ProgramTile: View {
    @EnvironmentObject var bottles: BottleLibrary
    @EnvironmentObject private var model: AppModel
    let program: BottleProgram
    let bottle: Bottle
    let isSelected: Bool
    let onSelect: () -> Void
    /// The icon picture handed to AppKit when the tile is dragged out (rendered once, not per drag).
    @StateObject private var cachedDragIcon = Box<NSImage?>(nil)
    /// Bumped once the launcher is ready, so the icon is read again from the (possibly rebuilt) launcher.
    @StateObject private var iconRevision = Box(0)

    var body: some View {
        let unavailable = bottles.activity[bottle.id] != nil || bottle.state != .ready
        VStack(spacing: 8) {
            programIcon(size: 68)
                .id(iconRevision.value)
                .shadow(color: .black.opacity(0.35), radius: 7, y: 4)
                .frame(width: 84, height: 84)
            Text(program.name).font(.callout.weight(.medium)).lineLimit(2).multilineTextAlignment(.center)
            if program.isLauncher { Text("Launcher").font(.caption).foregroundStyle(.secondary) }
            else if program.steamAppID != nil { Text("Steam game").font(.caption).foregroundStyle(.secondary) }
        }
        .frame(width: 112)
        .padding(10)
        .frame(width: 132, height: 160)
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .background {
            RoundedRectangle(cornerRadius: 12)
                .fill(isSelected ? Color.accentColor.opacity(0.16) : .clear)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(isSelected ? Color.accentColor.opacity(0.8) : .clear, lineWidth: 2)
                .allowsHitTesting(false)
        }
        .overlay {
            ProgramIconInteraction(
                isAvailable: !unavailable,
                applicationURL: { makeLauncher() },
                dragIcon: { cachedDragIcon.value ?? dragIconImage() },
                onSelect: onSelect,
                onOpen: { bottles.launch(program, in: bottle) },
                // If Finder moved the app instead of copying it, rebuild it now (and warm its icon)
                // rather than at the start of the next drag.
                onDragEnded: { if !unavailable { _ = makeLauncher(reportingErrors: false) } }
            )
            .frame(width: 204, height: 232)
        }
        .help("Double-click to open \(program.name); drag its icon out to export an app.")
        .accessibilityLabel("\(program.name), double-click to open; drag icon out to export app")
        .opacity(unavailable ? 0.55 : 1)
        .onAppear {
            // Have the launcher ready and known to macOS before a drag starts, so Finder already has its icon.
            if !unavailable { _ = makeLauncher(reportingErrors: false) }
            iconRevision.value += 1
            cachedDragIcon.value = dragIconImage()
        }
    }

    @ViewBuilder
    private func programIcon(size: CGFloat) -> some View {
        if let id = program.recipeID, let recipe = Catalog.recipe(id) {
            RecipeTile(recipe: recipe, size: size)
        } else {
            ProgramLogo(program: program, bottle: bottle, size: size)
        }
    }

    /// The program's .app launcher, built or refreshed only if it's out of date.
    private func makeLauncher(reportingErrors: Bool = true) -> URL? {
        let prefix = bottles.store(for: bottle.id).prefixURL(for: bottle.id)
        guard let wine = BottleRuntime.wine(for: bottle) else { return nil }
        do { return try BottleLauncher.build(program: program, bottle: bottle, prefix: prefix, wine: wine) }
        catch {
            if reportingErrors { bottles.errorMessage = "Couldn't prepare \(program.name) for export: \(error.localizedDescription)" }
            return nil
        }
    }

    /// Just the app icon, rendered large so it stays sharp when Finder shows it at icon-view sizes.
    /// Dragging only the icon (like Finder does) lets Finder and the Desktop lay it out without cropping.
    private func dragIconImage() -> NSImage? {
        let renderer = ImageRenderer(content: programIcon(size: ProgramIconDragView.dragIconSide)
            .environmentObject(model).environmentObject(bottles))
        renderer.scale = 4
        guard let image = renderer.nsImage else {
            return BottleLauncher.logo(for: program, bottle: bottle,
                                       prefix: bottles.store(for: bottle.id).prefixURL(for: bottle.id))
        }
        image.size = NSSize(width: ProgramIconDragView.dragIconSide, height: ProgramIconDragView.dragIconSide)
        return image
    }
}

private struct ProgramIconInteraction: NSViewRepresentable {
    let isAvailable: Bool
    let applicationURL: () -> URL?
    let dragIcon: () -> NSImage?
    let onSelect: () -> Void
    let onOpen: () -> Void
    let onDragEnded: () -> Void

    func makeNSView(context: Context) -> ProgramIconDragView {
        let view = ProgramIconDragView()
        update(view)
        return view
    }

    func updateNSView(_ view: ProgramIconDragView, context: Context) { update(view) }

    private func update(_ view: ProgramIconDragView) {
        view.isAvailable = isAvailable
        view.applicationURL = applicationURL
        view.dragIcon = dragIcon
        view.onSelect = onSelect
        view.onOpen = onOpen
        view.onDragEnded = onDragEnded
    }
}

/// Uses AppKit's file URL pasteboard writer so Finder receives the .app package itself.
private final class ProgramIconDragView: NSView {
    var isAvailable = false
    /// Same size as the icon on the tile, so the picture under the pointer doesn't jump when the drag starts.
    static let dragIconSide: CGFloat = 68

    var applicationURL: (() -> URL?)?
    var dragIcon: (() -> NSImage?)?
    var onSelect: (() -> Void)?
    var onOpen: (() -> Void)?
    var onDragEnded: (() -> Void)?
    private var mouseDownLocation: NSPoint?

    /// Right-click: open the program.
    override func menu(for event: NSEvent) -> NSMenu? {
        onSelect?()
        let menu = NSMenu()
        let open = NSMenuItem(title: "Open", action: #selector(openItem), keyEquivalent: "")
        open.target = self
        open.isEnabled = isAvailable
        menu.addItem(open)
        return menu
    }

    @objc private func openItem() { if isAvailable { onOpen?() } }
    private var dragging = false

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.insetBy(dx: 36, dy: 36).contains(point) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownLocation = convert(event.locationInWindow, from: nil)
        dragging = false
        if event.clickCount == 2 {
            if isAvailable { onOpen?() }
        } else {
            onSelect?()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard !dragging, let start = mouseDownLocation,
              hypot(event.locationInWindow.x - convert(start, to: nil).x,
                    event.locationInWindow.y - convert(start, to: nil).y) >= 4,
              let url = applicationURL?() else { return }
        dragging = true
        // Drag only the icon, centred under the pointer, in a frame exactly its size. Finder and the
        // Desktop rearrange a drag's image as it passes over them; a tight icon (Finder's own style)
        // is shown whole, while a padded snapshot of the tile got scaled down and cropped.
        let side = Self.dragIconSide
        let frame = NSRect(x: start.x - side / 2, y: start.y - side / 2, width: side, height: side)
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        item.setDraggingFrame(frame, contents: dragIcon?() ?? NSWorkspace.shared.icon(forFile: url.path))
        TileDrag.inProgress = true
        let session = beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownLocation = nil
        dragging = false
    }
}

extension ProgramIconDragView: NSDraggingSource {
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragging = false
        TileDrag.inProgress = false
        onDragEnded?()
    }
}

/// A bottle desktop with app icons that export as normal Decanter .app launchers when dragged out.
private struct BottleDesktop: View {
    @EnvironmentObject var bottles: BottleLibrary
    let bottle: Bottle
    @StateObject private var selectedProgramID = Box<UUID?>(nil)
    @StateObject private var width = Box<CGFloat>(0)

    private let tileWidth: CGFloat = 132
    private let tileHeight: CGFloat = 160
    private let inset: CGFloat = 12
    private let gap: CGFloat = 18

    var body: some View {
        // As tall as its rows of tiles (the page scrolls when that's taller than the window).
        let columns = max(1, Int((width.value - inset * 2 + gap) / (tileWidth + gap)))
        let height = contentHeight(width: width.value, columns: columns, minimum: tileHeight + inset * 2)
        Group {
            ZStack(alignment: .topLeading) {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial)
                    LinearGradient(colors: [Color.accentColor.opacity(0.05), .clear],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
                .contentShape(Rectangle())
                    .onTapGesture { selectedProgramID.value = nil }
                ForEach(Array(bottle.programs.enumerated()), id: \.element.id) { index, program in
                    ProgramTile(program: program, bottle: bottle,
                                isSelected: selectedProgramID.value == program.id,
                                onSelect: { selectedProgramID.value = program.id })
                        .frame(width: tileWidth, height: tileHeight)
                        .position(position(for: program, index: index, width: width.value,
                                           columns: columns, height: height))
                }
            }
            .frame(height: height, alignment: .topLeading)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(LinearGradient(colors: [.white.opacity(0.14), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom))
                .allowsHitTesting(false))
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background(GeometryReader { geometry in
            Color.clear
                .onAppear {
                    // The first layout places tiles directly; only later width changes glide.
                    var placing = Transaction()
                    placing.disablesAnimations = true
                    withTransaction(placing) { width.value = geometry.size.width }
                }
                .onChange(of: geometry.size.width) { _, new in width.value = new }
        })
    }

    private func contentHeight(width: CGFloat, columns: Int, minimum: CGFloat) -> CGFloat {
        let rows = (bottle.programs.count + columns - 1) / columns
        return max(minimum, CGFloat(rows) * (tileHeight + gap) + inset * 2)
    }

    /// Tiles sit in an even grid, in order. (Spots saved by an older drag-to-arrange are ignored: they
    /// were fixed points that overlapped or left gaps once the grid could change width.)
    private func position(for program: BottleProgram, index: Int, width: CGFloat,
                          columns: Int, height: CGFloat) -> CGPoint {
        // Each column gets an equal share of the width and its tile sits in the middle of it, so a row
        // fills the card instead of leaving a gap on the right.
        let cell = (width - inset * 2) / CGFloat(columns)
        let x = inset + CGFloat(index % columns) * cell + cell / 2
        let y = inset + CGFloat(index / columns) * (tileHeight + gap) + tileHeight / 2
        return CGPoint(x: x, y: y)
    }
}

private struct BottlePanel: View {
    @EnvironmentObject var bottles: BottleLibrary
    let bottle: Bottle
    @StateObject private var confirmHighResolution = Box(false)
    @StateObject private var restartForResolution = Box(false)

    var body: some View {
        let busy = bottles.activity[bottle.id] != nil
        let ready = bottle.state == .ready
        let running = bottles.status(of: bottle) == .running
        let driveC = bottles.store(for: bottle.id).prefixURL(for: bottle.id).appendingPathComponent("drive_c", isDirectory: true)
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                PanelSection("Bottle Actions") {
                    PanelButton("Install Application…", systemImage: "square.and.arrow.down") {
                        if let file = InstallerPicker.choose() { bottles.installApplication(file, into: bottle.id) }
                    }
                    .disabled(busy || !ready)
                    .help("Run a Windows installer (.exe or .msi) in this bottle. You can also drop one on the bottle.")
                    PanelButton("Install Dependencies…", systemImage: "shippingbox") { bottles.dependenciesFor = bottle }
                        .disabled(busy || !ready)
                        .help("Install Windows runtimes apps and games need, such as Visual C++ and .NET")
                    PanelButton("Run Command…", systemImage: "terminal") { bottles.runCommandRequest = RunCommandRequest(bottleID: bottle.id) }
                        .disabled(!ready)
                        .help("Run any Windows program, installer or command in this bottle")
                    PanelButton("Open C: Drive", systemImage: "internaldrive") { NSWorkspace.shared.open(driveC) }
                        .disabled(!FileManager.default.fileExists(atPath: driveC.path))
                    PanelButton("Stop", systemImage: "stop.fill") { bottles.stop(bottle.id) }
                        .disabled(busy || !ready || !running)
                        .help("Stop every app and Wine process in this bottle")
                    PanelButton("Rename…", systemImage: "pencil") { bottles.renaming = bottle }
                    Button(role: .destructive) { bottles.pendingDelete = bottle } label: {
                        Label("Delete Bottle…", systemImage: "trash")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12).padding(.vertical, 9)
                            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .disabled(busy || running)
                    .help(running ? "Stop the bottle before deleting it" : "Delete this bottle and everything in it")
                }

                PanelSection("Settings") {
                    Picker("Windows version", selection: Binding(
                        get: { bottle.windowsVersion },
                        set: { if $0 != bottle.windowsVersion { bottles.setWindowsVersion($0, for: bottle.id) } })) {
                        ForEach(WindowsVersion.allCases) { Text($0.label).tag($0) }
                    }
                    .disabled(busy || !ready)
                    Text("Changes the Windows version Wine reports. It doesn't guarantee compatibility.")
                        .font(.caption).foregroundStyle(.secondary)
                    Picker("Graphics", selection: Binding(
                        get: { bottle.graphics },
                        set: { choice in
                            guard choice != bottle.graphics else { return }
                            if choice == .d3dmetal, !D3DMetalRuntime.isReady,
                               D3DMetalRuntime.bundled != nil, D3DMetalRuntime.isEngineInstalled {
                                bottles.setUpD3DMetal(for: bottle.id)  // nothing to download: just do it
                            } else if choice == .d3dmetal, !D3DMetalRuntime.isReady {
                                bottles.d3dmetalSetupFor = bottle     // set it up first, then switch
                            } else {
                                bottles.setGraphics(choice, for: bottle.id)
                            }
                        })) {
                        ForEach(Graphics.allCases) { Text($0.shortLabel).tag($0) }
                    }
                    .disabled(busy || !ready)
                    Text(bottle.graphics.note)
                        .font(.caption).foregroundStyle(.secondary)
                    Picker("Frame rate limit", selection: Binding(
                        get: { bottle.graphics.supportsFrameRateLimit ? bottle.frameRateLimit : .off },
                        set: { if $0 != bottle.frameRateLimit { bottles.setFrameRateLimit($0, for: bottle.id) } })) {
                        ForEach(FrameRateLimit.allCases) { Text($0.label).tag($0) }
                    }
                    .disabled(busy || !ready || !bottle.graphics.supportsFrameRateLimit)
                    Text(bottle.graphics.supportsFrameRateLimit
                         ? "Caps games' frame rate to save battery and heat. Takes effect next time a game starts."
                         : "Not available with WineD3D. Choose D3DMetal or DXVK to cap the frame rate.")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("High Resolution Mode", isOn: Binding(
                        get: { bottle.retinaMode },
                        set: { on in
                            // Turning it on asks first (see the alert below); turning it off doesn't.
                            if on { confirmHighResolution.value = true } else {
                                bottles.setRetinaMode(false, for: bottle.id)
                                if running { restartForResolution.value = true }
                            }
                        }))
                        .toggleStyle(.switch)
                        .disabled(busy || !ready)
                    Text("Draws programs at your Mac's full Retina resolution. Sharper, but harder work for games. Takes effect next time a program starts; games keep the resolution chosen in their own settings.")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("DLSS", isOn: Binding(
                        get: { bottle.graphics.supportsDLSS && bottle.dlss },
                        set: { bottles.setDLSS($0, for: bottle.id) }))
                        .toggleStyle(.switch)
                        .disabled(busy || !ready || !bottle.graphics.supportsDLSS)
                    Text(bottle.graphics.supportsDLSS
                         ? "NVIDIA DLSS upscaling, run by Apple's MetalFX. Turn DLSS on in the game's own settings too."
                         : "Needs D3DMetal graphics.")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("MSync", isOn: Binding(get: { bottle.msync }, set: { bottles.setMSync($0, for: bottle.id) }))
                        .toggleStyle(.switch)
                        .disabled(busy || !ready)
                    Text("Faster thread synchronisation with less CPU use. Turn off only if a program misbehaves.")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("Metal HUD", isOn: Binding(get: { bottle.metalHUD }, set: { bottles.setMetalHUD($0, for: bottle.id) }))
                        .toggleStyle(.switch)
                        .disabled(busy || !ready)
                    Text("Shows frame rate and GPU time in the corner of games.")
                        .font(.caption).foregroundStyle(.secondary)
                    if bottle.graphics == .d3dmetal, D3DMetalRuntime.bundled == nil {
                        // Only for builds without D3DMetal inside: there it's imported by hand.
                        Button("D3DMetal Setup…") { bottles.d3dmetalSetupFor = bottle }
                            .help("Update D3DMetal, or share your setup with a friend")
                    }
                }

                PanelSection("Control Panels") {
                    PanelButton("Wine Configuration", systemImage: "gearshape") { bottles.open(.winecfg, in: bottle.id) }
                        .help("Wine's own settings window for this bottle")
                    PanelButton("Registry Editor", systemImage: "list.bullet.rectangle") { bottles.open(.regedit, in: bottle.id) }
                        .help("Edit this bottle's Windows registry")
                    PanelButton("Uninstall Programs", systemImage: "xmark.bin") { bottles.open(.uninstaller, in: bottle.id) }
                        .help("Windows' list of installed programs, to remove one. Its tile goes when you close the list.")
                    PanelButton("Game Controllers", systemImage: "gamecontroller") { bottles.open(.controllers, in: bottle.id) }
                        .help("See connected controllers and test their buttons and sticks")
                }
                .disabled(busy || !ready)

                PanelSection("Bottle Details") {
                    Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                        GridRow { Text("Wine").foregroundStyle(.secondary); Text(bottles.wineDescription(for: bottle)) }
                        GridRow { Text("Created").foregroundStyle(.secondary); Text(bottle.createdAt.formatted(date: .abbreviated, time: .shortened)) }
                        GridRow { Text("ID").foregroundStyle(.secondary); Text(bottle.id.uuidString).font(.caption.monospaced()).textSelection(.enabled) }
                        GridRow { Text("Path").foregroundStyle(.secondary); Text(bottles.store(for: bottle.id).directory(for: bottle.id).path).font(.caption.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                    }
                    .font(.callout)
                    PanelButton("Show in Finder", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([bottles.store(for: bottle.id).directory(for: bottle.id)])
                    }
                }
            }
            .padding(20)
        }
        .alert("Restart “\(bottle.displayName)” to apply?", isPresented: $restartForResolution.value) {
            Button("Stop Bottle Now") { bottles.stop(bottle.id) }
            Button("Later", role: .cancel) {}
        } message: {
            Text("Programs already open in this bottle, including Steam in the menu bar, keep the old resolution until they restart. Stopping the bottle closes them; open them again afterwards. Games remember their own resolution, so you may also need to pick a different one in a game's settings.")
        }
        .alert("Turn on High Resolution Mode?", isPresented: $confirmHighResolution.value) {
            Button("Turn On") {
                bottles.setRetinaMode(true, for: bottle.id)
                if bottles.status(of: bottle) == .running {
                    // After this alert has gone, or the second one doesn't show.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { restartForResolution.value = true }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Programs in “\(bottle.displayName)” will draw at your Mac's full Retina resolution. Text and windows look sharper, but games draw up to four times as many pixels, so they can run noticeably slower and make your Mac warmer. Some older programs may look too small or too large. You can turn it off again here at any time.")
        }
    }
}

private struct PanelSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(.caption2.weight(.bold)).kerning(0.8)
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 8) { content() }
                .card(radius: 12, hover: false, padding: 10)
        }
    }
}

private struct PanelButton: View {
    @Environment(\.isEnabled) private var isEnabled
    @StateObject private var hovering = Box(false)
    let title: String
    let systemImage: String
    let action: () -> Void
    init(_ title: String, systemImage: String, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            // Every icon gets the same width, so all the labels start in one line.
            HStack(spacing: 8) {
                Image(systemName: systemImage).frame(width: 20, alignment: .center)
                Text(title)
            }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(hovering.value && isEnabled ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(hovering.value && isEnabled ? Color.accentColor.opacity(0.45) : .clear))
                .contentShape(RoundedRectangle(cornerRadius: 8))
                .opacity(isEnabled ? 1 : 0.45)
                .animation(.easeOut(duration: 0.15), value: hovering.value)
        }
        .buttonStyle(.plain)
        .onHover { hovering.value = $0 }
    }
}
