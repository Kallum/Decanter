import AppKit
import SwiftUI

/// Run Command: run any Windows program or command in a bottle, with extra environment variables and
/// an optional Wine log, or save it as a tile.
struct RunCommandSheet: View {
    @EnvironmentObject var bottles: BottleLibrary
    @Environment(\.dismiss) private var dismiss
    let request: RunCommandRequest

    @StateObject private var bottleID = Box<UUID?>(nil)
    @StateObject private var command = Box("")
    @StateObject private var environment = Box("")
    @StateObject private var logging = Box(false)
    @StateObject private var channels = Box("")
    @StateObject private var error = Box<String?>(nil)
    @StateObject private var saved = Box<String?>(nil)

    private var readyBottles: [Bottle] { bottles.bottles.filter { $0.state == .ready } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Run Command").font(.title2.weight(.semibold)).padding(.bottom, 18)

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 14) {
                GridRow {
                    Text("Use bottle:").gridColumnAlignment(.trailing)
                    Picker("Use bottle", selection: $bottleID.value) {
                        ForEach(readyBottles) { Text($0.displayName).tag(Optional($0.id)) }
                    }
                    .labelsHidden()
                    .gridCellColumns(2)
                }
                GridRow {
                    Text("Command:")
                    TextField("A program, an installer, or a Windows command such as cmd", text: $command.value)
                        .textFieldStyle(.roundedBorder)
                        .font(.body.monospaced())
                        .onSubmit(run)
                    Button("Browse…", action: browse)
                }
                GridRow {
                    Text("Environment variables:")
                    TextField("NAME=value NAME2=value", text: $environment.value)
                        .textFieldStyle(.roundedBorder)
                        .font(.body.monospaced())
                        .gridCellColumns(2)
                }
            }
            .padding(.bottom, 22)

            Toggle("Create log file", isOn: $logging.value)
                .padding(.bottom, 8)
            VStack(alignment: .leading, spacing: 6) {
                Text("Additional Wine logging channels:").font(.callout).foregroundStyle(.secondary)
                TextField("e.g. +loaddll +seh", text: $channels.value)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                HStack(spacing: 6) {
                    Text("Log file:").foregroundStyle(.secondary)
                    Text(logFile.map { $0.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") } ?? "Choose a bottle")
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Show") { if let logFile { NSWorkspace.shared.activateFileViewerSelecting([logFile]) } }
                        .disabled(logFile.map { !FileManager.default.fileExists(atPath: $0.path) } ?? true)
                }
                .font(.callout)
            }
            .padding(.leading, 20)
            .disabled(!logging.value)
            .opacity(logging.value ? 1 : 0.5)

            if let message = error.value {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 14)
            } else if let message = saved.value {
                Label(message, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green).font(.callout)
                    .padding(.top, 14)
            }

            HStack {
                Button("Save Command as a Launcher", action: save)
                    .disabled(bottleID.value == nil || command.value.trimmingCharacters(in: .whitespaces).isEmpty)
                    .help("Adds this program to the bottle as a tile and a Mac app. Environment variables and logging aren't saved with it.")
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Run", action: run)
                    .keyboardShortcut(.defaultAction)
                    .disabled(bottleID.value == nil || command.value.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.top, 26)
        }
        .padding(24)
        .frame(width: 620)
        .onAppear {
            bottleID.value = request.bottleID.flatMap { id in readyBottles.first { $0.id == id }?.id } ?? readyBottles.first?.id
        }
    }

    private var logFile: URL? { bottleID.value.map(RunCommand.logFile(for:)) }

    /// Picks a Windows program or installer, starting in the bottle's C: drive.
    private func browse() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose a Windows program (.exe), installer (.msi) or script (.bat)"
        if let id = bottleID.value {
            panel.directoryURL = bottles.store(for: id).prefixURL(for: id).appendingPathComponent("drive_c", isDirectory: true)
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        command.value = "\"\(url.path)\""
        error.value = nil
        saved.value = nil
    }

    private func run() {
        guard let id = bottleID.value else { return }
        do {
            let variables = try RunCommand.environment(from: environment.value)
            try bottles.runCommand(command.value, in: id, environment: variables,
                                   logging: logging.value, channels: channels.value)
            dismiss()
        } catch {
            self.error.value = error.localizedDescription
        }
    }

    private func save() {
        guard let id = bottleID.value else { return }
        do {
            let program = try bottles.saveCommandAsLauncher(command.value, in: id)
            error.value = nil
            saved.value = "Added \(program.name) to the bottle."
        } catch {
            saved.value = nil
            self.error.value = error.localizedDescription
        }
    }
}
