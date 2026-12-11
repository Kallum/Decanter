import SwiftUI

// MARK: - Shared pieces

/// Icon tile for a catalogue entry: a monogram on a colour, so Decanter never ships other companies' logos.
struct RecipeTile: View {
    @EnvironmentObject private var model: AppModel
    let recipe: InstallerRecipe
    var size: CGFloat = 48

    var body: some View {
        Group {
            if let bottle = model.bottles.bottles(for: recipe).first,
               let program = bottle.programs.first(where: { $0.recipeID == recipe.id }),
               let logo = BottleLauncher.logo(for: program, bottle: bottle, prefix: model.bottles.store(for: bottle.id).prefixURL(for: bottle.id)) {
                Image(nsImage: logo).resizable().scaledToFit()
            } else {
                RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                    .fill(Color(hue: recipe.hue, saturation: 0.6, brightness: 0.72).gradient)
                    .overlay {
                        Text(recipe.monogram)
                            .font(.system(size: size * 0.38, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                    }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        .accessibilityHidden(true)
    }
}

struct SupportBadge: View {
    let support: InstallerRecipe.Support
    var body: some View {
        Text(support.label)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 7).padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.15), in: Capsule())
            .accessibilityLabel("Support: \(support.label)")
    }

    private var color: Color {
        switch support {
        case .available: .green
        case .experimental: .purple
        case .planned: .secondary
        case .unsupported: .red
        }
    }
}

/// The Install entry pinned to the bottom of the sidebar.
struct InstallSidebarButton: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let selected = model.sidebar == .pane(.install)
        Button { model.sidebar = .pane(.install) } label: {
            Image(systemName: "plus")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .background(Color.accentColor.gradient, in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(selected ? 0.6 : 0.18), lineWidth: selected ? 1.5 : 1))
                .shadow(color: Color.accentColor.opacity(0.45), radius: selected ? 12 : 7, y: 3)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 14).padding(.bottom, 14)
        .help("Install a launcher or Windows app")
        .accessibilityLabel("Install")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .keyboardShortcut("i", modifiers: [.command, .shift])
    }
}

// MARK: - Install page

struct InstallView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var bottles: BottleLibrary
    @StateObject private var query = Box("")
    @StateObject private var selected = Box<InstallerRecipe?>(nil)
    @StateObject private var dropping = Box(false)

    var body: some View {
        let results = Catalog.search(query.value)
        let searching = !query.value.trimmingCharacters(in: .whitespaces).isEmpty
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Install a Windows Application").font(Theme.pageTitle())
                    .padding(.bottom, 16)
                HStack(spacing: 12) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search", text: $query.value).textFieldStyle(.plain)
                        if searching {
                            Button { query.value = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Clear search")
                        }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.separator))
                    .frame(maxWidth: 260)
                    Spacer(minLength: 12)
                    Text("Can't find what you're looking for?").foregroundStyle(.secondary)
                    Button("Install an unlisted application") {
                        if let file = InstallerPicker.choose() { bottles.unlistedInstaller = IdentifiedURL(url: file) }
                    }
                    .buttonStyle(.link)
                    .help("Choose a Windows installer (.exe or .msi), or drop one anywhere on this page")
                }
                .font(.callout)
                .padding(.bottom, 14)
                Divider().padding(.bottom, 22)

                if model.rosettaMissing { RosettaBanner().padding(.bottom, 16) }
                if model.bottles.defaultWine == nil {
                    HStack {
                        Label("Wine is required to create and run bottles.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Install Wine") { model.installWine() }
                            .disabled(model.installingWine)
                        if model.installingWine { ProgressView().controlSize(.small) }
                    }
                    .padding(12)
                    .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                    .padding(.bottom, 16)
                }

                if results.isEmpty {
                    ContentUnavailableView.search(text: query.value)
                } else if searching {
                    RecipeList(title: "Results", recipes: results) { selected.value = $0 }
                } else {
                    RecipeList(title: "Popular Applications", recipes: results.filter { $0.support.canInstall }) { selected.value = $0 }
                    RecipeList(title: "Not Available Yet", recipes: results.filter { !$0.support.canInstall }) { selected.value = $0 }
                        .padding(.top, 28)
                }
            }
            .padding(32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Drop an installer anywhere on the page: it goes in like "Install an unlisted application".
        .dropDestination(for: URL.self) { urls, _ in
            guard !TileDrag.inProgress, let file = urls.first(where: InstallerPicker.isInstaller) else { return false }
            bottles.unlistedInstaller = IdentifiedURL(url: file)
            return true
        } isTargeted: { dropping.value = $0 && !TileDrag.inProgress }
        .overlay {
            if dropping.value {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, dash: [8, 5]))
                    .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        Label("Install this application", systemImage: "square.and.arrow.down")
                            .font(.headline)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(.regularMaterial, in: Capsule())
                    }
                    .padding(12)
                    .allowsHitTesting(false)
            }
        }
        .sheet(item: $selected.value) { RecipeSheet(recipe: $0) }
    }
}

/// A heading and the recipes under it, two to a row, each row ruled off like a list.
private struct RecipeList: View {
    let title: String
    let recipes: [InstallerRecipe]
    let open: (InstallerRecipe) -> Void

    var body: some View {
        if !recipes.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.title2.weight(.semibold))
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 36), GridItem(.flexible(), spacing: 36)],
                          alignment: .leading, spacing: 0) {
                    ForEach(recipes) { recipe in
                        Button { open(recipe) } label: { RecipeRow(recipe: recipe) }
                            .buttonStyle(.plain)
                            .accessibilityHint("Shows details and install options")
                    }
                }
            }
        }
    }
}

private struct RecipeRow: View {
    let recipe: InstallerRecipe
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                RecipeTile(recipe: recipe, size: 40)
                    .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                VStack(alignment: .leading, spacing: 4) {
                    Text(recipe.name).font(.headline).lineLimit(1)
                    HStack(spacing: 8) {
                        SupportStars(support: recipe.support)
                        Text(recipe.support.rating).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 12).padding(.horizontal, 6)
            .background(hovering ? Color.primary.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            Divider()
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .opacity(recipe.support.canInstall ? 1 : 0.7)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(recipe.name), \(recipe.support.rating)")
    }
}

/// Five stars from Decanter's support level for a recipe (not user reviews).
struct SupportStars: View {
    let support: InstallerRecipe.Support
    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<5, id: \.self) { index in
                Image(systemName: index < support.stars ? "star.fill" : "star")
                    .foregroundStyle(index < support.stars ? Color.yellow : Color.secondary.opacity(0.5))
            }
        }
        .font(.system(size: 11))
        .accessibilityHidden(true)
    }
}

// MARK: - Recipe details

struct RecipeSheet: View {
    @EnvironmentObject var bottles: BottleLibrary
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let recipe: InstallerRecipe
    @StateObject private var error = Box<String?>(nil)
    @StateObject private var storageID = Box(BottleStorageLocation.local.id)

    var body: some View {
        let existing = bottles.bottles(for: recipe)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                RecipeTile(recipe: recipe, size: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text(recipe.name).font(.title2.bold())
                    HStack(spacing: 8) {
                        SupportBadge(support: recipe.support)
                        Text(recipe.category.title).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            Text(recipe.summary)
            GroupBox("Compatibility") {
                Text(recipe.compatibilityNote).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            }
            if !recipe.games.isEmpty {
                LabeledContent("Launcher for", value: recipe.games.joined(separator: ", ")).font(.callout)
            }
            if let plan = recipe.install {
                Picker("Install storage", selection: $storageID.value) {
                    ForEach(bottles.storageLocations) { location in
                        Text(location.name + (location.isAvailable ? "" : " (Disconnected)"))
                            .tag(location.id)
                            .disabled(!location.isAvailable)
                    }
                }
                GroupBox("What Decanter will do") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("• \(recipe.bottleBehaviour)")
                        Text("• Download the official installer from \(plan.installerURL.host ?? "its publisher").")
                        Text("• Report \(plan.windowsVersion.label) to Windows programs (the oldest version \(recipe.name) supports).")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            if recipe.support == .experimental {
                Label("Experimental: parts of this haven't been tested yet, so expect rough edges.", systemImage: "flask")
                    .font(.callout).foregroundStyle(.purple)
            }
            if !existing.isEmpty {
                Label("Already installed in \(existing.map { "“\($0.displayName)”" }.joined(separator: ", ")).", systemImage: "checkmark.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if recipe.support.canInstall && bottles.defaultWine == nil {
                Label("Install Wine from the Install page first.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            if let message = error.value {
                Label(message, systemImage: "exclamationmark.circle.fill").foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button(recipe.support.canInstall ? "Cancel" : "Close") { dismiss() }.keyboardShortcut(.cancelAction)
                if recipe.support.canInstall {
                    if let first = existing.first {
                        Button("Install in a New Bottle", action: install).disabled(!canInstall)
                        Button("Open “\(first.displayName)”") { model.sidebar = .bottle(first.id); dismiss() }
                            .keyboardShortcut(.defaultAction)
                    } else {
                        Button("Install", action: install).keyboardShortcut(.defaultAction).disabled(!canInstall)
                    }
                }
            }
        }
        .padding(22)
        .frame(width: 520)
    }

    private var canInstall: Bool {
        bottles.defaultWine != nil && bottles.storageLocations.contains { $0.id == storageID.value && $0.isAvailable }
    }

    private func install() {
        do {
            let (bottle, _) = try bottles.install(recipe, storageID: storageID.value)
            model.sidebar = .bottle(bottle.id)
            dismiss()
        } catch {
            self.error.value = error.localizedDescription
        }
    }
}
