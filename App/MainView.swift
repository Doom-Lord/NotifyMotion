// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Main window: live preview (placeholder until Phase 1) + side panel + status bar.
struct MainView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                PreviewPlaceholder()
                    .frame(minWidth: 480, minHeight: 320)
                SidePanel()
                    .frame(minWidth: 240, idealWidth: 280, maxWidth: 360)
            }
            Divider()
            StatusBar(status: model.modelStatus)
        }
    }
}

private struct PreviewPlaceholder: View {
    var body: some View {
        ZStack {
            Color.black
            ContentUnavailableView(
                "No camera",
                systemImage: "video.slash",
                description: Text("Camera sources arrive in Phase 1.")
            )
            .foregroundStyle(.secondary)
        }
    }
}

private struct SidePanel: View {
    var body: some View {
        Form {
            Section("Zones") {
                Text("Zone editing arrives in Phase 3.").foregroundStyle(.secondary)
            }
            Section("Sound") {
                Text("Sounds and output devices arrive in Phase 4.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct StatusBar: View {
    let status: AppModel.ModelStatus

    var body: some View {
        HStack(spacing: 12) {
            Label("Source: none", systemImage: "video")
            Divider().frame(height: 12)
            modelLabel
            Spacer()
            Label("Disarmed", systemImage: "shield.slash")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    @ViewBuilder private var modelLabel: some View {
        switch status {
        case .notLoaded, .loading:
            Label("Model: loading…", systemImage: "hourglass")
        case .loaded(let info):
            Label("Model: \(info.name) \(info.inputWidth)×\(info.inputHeight) · \(info.computeUnits)",
                  systemImage: "checkmark.circle")
        case .failed(let message):
            Label("Model failed: \(message)", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red)
        }
    }
}
