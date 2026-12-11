import SwiftUI

/// Check for Updates…: Decanter itself and the D3DMetal setup, from the update link.
struct UpdateSheet: View {
    @EnvironmentObject var updates: UpdateCenter
    @EnvironmentObject var bottles: BottleLibrary
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let busy = updates.work != nil
        VStack(alignment: .leading, spacing: 14) {
            Text("Updates").font(.title3.bold())

            switch updates.state {
            case .idle, .checking:
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Checking for updates…") }
            case .upToDate:
                Label("Decanter \(Updater.currentVersion) is up to date.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            case .available(let feed):
                if let item = updates.appUpdate {
                    row(title: "Decanter \(item.version)", detail: "You have \(Updater.currentVersion). Decanter quits, updates and reopens. Your bottles and games aren't touched.") {
                        Button("Install and Relaunch") { updates.installApp(item) }.disabled(busy)
                    }
                }
                if let item = updates.d3dmetalUpdate {
                    row(title: "D3DMetal \(item.version)" + (item.engine.map { " (engine \($0))" } ?? ""),
                        detail: "You have \(D3DMetalRuntime.importedVersion.map { "D3DMetal \($0)" } ?? "no D3DMetal")\(D3DMetalRuntime.installedEngineVersion.map { ", engine \($0)" } ?? ""). Stop D3DMetal bottles first.") {
                        Button("Install") { updates.installD3DMetal(item, into: bottles) }.disabled(busy)
                    }
                }
                if let notes = feed.notes, !notes.isEmpty {
                    Text(notes).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }

            if let work = updates.work {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(work).font(.callout) }
            }

            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private func row(title: String, detail: String, @ViewBuilder action: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "arrow.down.circle.fill").foregroundStyle(.blue).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            action()
        }
    }
}
