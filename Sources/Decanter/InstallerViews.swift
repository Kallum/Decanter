import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Installing your own Windows applications: the file picker, dropping installers on bottles, and
/// the Install page's "Install an unlisted application".

enum InstallerPicker {
    static let types: [UTType] = ApplicationInstaller.fileExtensions.compactMap { UTType(filenameExtension: $0) }

    /// The native file picker, limited to Windows installers.
    @MainActor static func choose() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Choose a Windows Installer"
        panel.message = "Choose a Windows installer (.exe or .msi)."
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func isInstaller(_ url: URL) -> Bool {
        ApplicationInstaller.fileExtensions.contains(url.pathExtension.lowercased())
    }
}

/// True while one of Decanter's own app tiles is being dragged (out to Finder or the Dock). Install
/// drop targets ignore it: a tile isn't an installer, and passing over its bottle shouldn't offer one.
enum TileDrag {
    nonisolated(unsafe) static var inProgress = false
}

/// Lets a bottle (its card or its page) take a dropped .exe or .msi, highlighting while one is over it.
private struct InstallerDropTarget: ViewModifier {
    @EnvironmentObject var bottles: BottleLibrary
    let bottle: Bottle
    let radius: CGFloat
    @StateObject private var targeted = Box(false)

    func body(content: Content) -> some View {
        content
            .overlay {
                if targeted.value {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, dash: [8, 5]))
                        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                        .overlay {
                            Label("Install into “\(bottle.displayName)”", systemImage: "square.and.arrow.down")
                                .font(.headline)
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .background(.regularMaterial, in: Capsule())
                        }
                        .allowsHitTesting(false)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard !TileDrag.inProgress else { return false }
                guard let file = urls.first(where: InstallerPicker.isInstaller) else {
                    if let other = urls.first {
                        bottles.errorMessage = "“\(other.lastPathComponent)” isn't a Windows installer. Drop an .exe or .msi file."
                    }
                    return false
                }
                bottles.requestInstall(file, into: bottle.id)
                return true
            } isTargeted: { targeted.value = $0 && !TileDrag.inProgress && bottle.state == .ready }
    }
}

extension View {
    func installerDropTarget(bottle: Bottle, radius: CGFloat = 18) -> some View {
        modifier(InstallerDropTarget(bottle: bottle, radius: radius))
    }
}

/// The Install page's card for installers that aren't in the catalogue.
struct UnlistedInstallCard: View {
    @EnvironmentObject var bottles: BottleLibrary
    @StateObject private var targeted = Box(false)

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "shippingbox.and.arrow.backward.fill")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 52, height: 52)
                .background(Color.accentColor.gradient, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.3), radius: 5, y: 2)
            VStack(alignment: .leading, spacing: 3) {
                Text("Install an unlisted application").font(.headline)
                Text("Choose a Windows installer (.exe or .msi), or drop one here. It goes into a new bottle or one you pick.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Choose Installer…") {
                if let file = InstallerPicker.choose() { bottles.unlistedInstaller = IdentifiedURL(url: file) }
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(14)
        .card(radius: 14, hover: false)
        .overlay {
            if targeted.value {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, dash: [8, 5]))
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !TileDrag.inProgress, let file = urls.first(where: InstallerPicker.isInstaller) else { return false }
            bottles.unlistedInstaller = IdentifiedURL(url: file)
            return true
        } isTargeted: { targeted.value = $0 && !TileDrag.inProgress }
    }
}

/// Where an unlisted installer goes: a new bottle named after the app, or an existing bottle.
struct UnlistedInstallSheet: View {
    @EnvironmentObject var bottles: BottleLibrary
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let installer: URL
    /// nil = a new bottle.
    @StateObject private var target = Box<UUID?>(nil)
    @StateObject private var name: Box<String>
    @StateObject private var version = Box(WindowsVersion.default)
    @StateObject private var error = Box<String?>(nil)

    init(installer: URL) {
        self.installer = installer
        _name = StateObject(wrappedValue: Box(ApplicationInstaller.suggestedName(for: installer)))
    }

    var body: some View {
        let readyBottles = bottles.bottles.filter { $0.state == .ready }
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Install \(installer.lastPathComponent)").font(.title2.bold()).lineLimit(1).truncationMode(.middle)
                Text("Decanter runs the installer in a bottle. Follow its steps; the apps it installs appear as tiles.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding([.top, .horizontal], 20)
            Form {
                Picker("Install into", selection: $target.value) {
                    Text("A new bottle").tag(UUID?.none)
                    if !readyBottles.isEmpty {
                        Divider()
                        ForEach(readyBottles) { Text($0.displayName).tag(UUID?.some($0.id)) }
                    }
                }
                if target.value == nil {
                    TextField("Bottle name", text: $name.value)
                    Picker("Windows version", selection: $version.value) {
                        ForEach(WindowsVersion.allCases) { Text($0.label).tag($0) }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            if bottles.defaultWine == nil && target.value == nil {
                Label("Install Wine from the Install page first.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).padding(.horizontal, 20)
            }
            if let message = error.value {
                Label(message, systemImage: "exclamationmark.circle.fill").foregroundStyle(.red).padding(.horizontal, 20)
            }
            Text("Not every Windows installer works under Wine. Only run installers from sources you trust.")
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 20).padding(.top, 4)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Install", action: install)
                    .keyboardShortcut(.defaultAction)
                    .disabled(target.value == nil && (name.value.trimmingCharacters(in: .whitespaces).isEmpty || bottles.defaultWine == nil))
            }
            .padding(20)
        }
        .frame(width: 500)
    }

    private func install() {
        if let id = target.value {
            bottles.installApplication(installer, into: id)
            model.sidebar = .bottle(id)
            dismiss()
            return
        }
        do {
            let (bottle, _) = try bottles.installApplicationInNewBottle(installer, name: name.value, windowsVersion: version.value)
            model.sidebar = .bottle(bottle.id)
            dismiss()
        } catch {
            self.error.value = error.localizedDescription
        }
    }
}

/// Install Dependencies: Windows runtimes from Microsoft, chosen with checkboxes.
struct DependenciesSheet: View {
    @EnvironmentObject var bottles: BottleLibrary
    @Environment(\.dismiss) private var dismiss
    let bottle: Bottle
    @StateObject private var chosen: Box<Set<Dependency>>

    init(bottle: Bottle) {
        self.bottle = bottle
        _chosen = StateObject(wrappedValue: Box(Dependency.recommended.subtracting(bottle.dependencies)))
    }

    var body: some View {
        let prefix = bottles.store(for: bottle.id).prefixURL(for: bottle.id)
        let installed = Set(bottles.bottle(bottle.id)?.dependencies ?? bottle.dependencies)
            .union(Dependency.allCases.filter { $0.isPresent(prefix: prefix) })
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Install Dependencies").font(.title2.bold())
                Text("Windows runtimes that apps and games in “\(bottle.displayName)” may need, downloaded from Microsoft. Steam games install some of these themselves the first time you play; add the rest when a game still crashes or won't start.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
            VStack(spacing: 0) {
                ForEach(Dependency.allCases) { dependency in
                    let done = installed.contains(dependency)
                    HStack(alignment: .top, spacing: 10) {
                        if done {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.title3)
                        } else {
                            Toggle("", isOn: Binding(get: { chosen.value.contains(dependency) },
                                                     set: { on in if on { chosen.value.insert(dependency) } else { chosen.value.remove(dependency) } }))
                                .labelsHidden().toggleStyle(.checkbox)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(dependency.name).font(.headline)
                            Text(done ? "Installed." : "\(dependency.detail) \(dependency.downloadSize).")
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                    }
                    .padding(10)
                    if dependency != Dependency.allCases.last { Divider() }
                }
            }
            }
            .frame(maxHeight: 420)
            .card(radius: 12, hover: false)
            Text("Under Wine some installers can fail; Decanter stops at the first one that does and tells you in Activity.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Install") {
                    bottles.installDependencies(Array(chosen.value.subtracting(installed)), into: bottle.id)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(chosen.value.subtracting(installed).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}
