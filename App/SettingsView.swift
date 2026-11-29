// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") {
                Form {
                    Text("Camera, zones and sounds settings arrive in later phases.")
                        .foregroundStyle(.secondary)
                }
                .formStyle(.grouped)
            }
            Tab("Advanced", systemImage: "slider.horizontal.3") {
                ModelSettingsView()
            }
        }
        .frame(width: 520, height: 360)
    }
}

private struct ModelSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section("Detection model") {
                switch model.modelStatus {
                case .loaded(let info):
                    LabeledContent("Model", value: info.name)
                    LabeledContent("Input", value: "\(info.inputName) \(info.inputWidth)×\(info.inputHeight)")
                    LabeledContent("Output", value: "\(info.outputName) \(info.outputShape.map(String.init).joined(separator: "×"))")
                    LabeledContent("Compute units", value: info.computeUnits)
                    LabeledContent("Devices", value: info.availableDevices.joined(separator: ", "))
                    LabeledContent("Labels", value: "\(info.labelCount)")
                case .failed(let message):
                    Text(message).foregroundStyle(.red)
                default:
                    Text("Loading…").foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}
