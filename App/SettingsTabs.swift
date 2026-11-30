// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Settings → Detection tabs.
enum DetectionTab: String, CaseIterable, Identifiable, Sendable {
    case zone, line, detector
    var id: Self { self }
    var title: String {
        switch self {
        case .zone: "Zone"
        case .line: "Line"
        case .detector: "Detector"
        }
    }
}

/// Settings → Alarm tabs.
enum AlarmTab: String, CaseIterable, Identifiable, Sendable {
    case zone, line, general
    var id: Self { self }
    var title: String {
        switch self {
        case .zone: "Zone"
        case .line: "Line"
        case .general: "General"
        }
    }
}

/// A page's tabs as a segmented control at the top. A tab with unsaved edits gets a dot; the page keeps
/// one draft and one Save for all of its tabs.
struct SettingsTabs<Tab: Hashable & Identifiable & CaseIterable>: View where Tab.AllCases: RandomAccessCollection {
    @Binding var selection: Tab
    let title: (Tab) -> String
    let unsaved: (Tab) -> Bool

    var body: some View {
        Picker("", selection: $selection) {
            ForEach(Tab.allCases) { t in
                Text(unsaved(t) ? "\(title(t)) •" : title(t)).tag(t)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .frame(maxWidth: .infinity)
        .padding(.bottom, 14)
    }
}
