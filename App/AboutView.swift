// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct AboutView: View {
    @State private var showingLicense = false
    @State private var showingNotices = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text("NotifyMotion").font(.title2.bold())
                    Text("Version \(Bundle.main.appVersion)").foregroundStyle(.secondary)
                    Text("Licensed under \(ThirdPartyComponents.appLicense)").foregroundStyle(.secondary)
                }
            }
            Text("On-device person detection for one camera. No recording, no cloud, no NotifyMotion account. It sends nothing anywhere: it only talks to your camera on your local network.")
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 16) {
                Link("Source code", destination: ThirdPartyComponents.sourceCode)
                Link("Privacy & setup guide", destination: ThirdPartyComponents.readme)
            }
            .font(.callout)

            Divider()
            Text("Third-party components").font(.headline)
            ForEach(ThirdPartyComponents.all) { component in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(component.name).bold()
                        Spacer()
                        Text(component.license).font(.caption.monospaced())
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                    }
                    Text(component.detail).font(.callout).foregroundStyle(.secondary)
                    Link(component.source.absoluteString, destination: component.source).font(.caption)
                }
            }

            Text("Alert tones and app icon: own work (CC0); the Modern buzzer tone: the owner's own work (GPL-3.0-or-later). Details in the notices below.")
                .font(.callout).foregroundStyle(.secondary)

            Divider()
            DisclosureGroup("Third-party notices (full text)", isExpanded: $showingNotices) {
                ScrollView {
                    Text(Self.bundledText("THIRD_PARTY_NOTICES", ext: "md"))
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 220)
            }
            DisclosureGroup("GNU General Public License v3", isExpanded: $showingLicense) {
                ScrollView {
                    Text(Self.bundledText("LICENSE", ext: nil))
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 220)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    static func bundledText(_ name: String, ext: String?) -> String {
        guard let url = Bundle.main.url(forResource: name, withExtension: ext),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return "\(name) not found in app bundle."
        }
        return text
    }
}
