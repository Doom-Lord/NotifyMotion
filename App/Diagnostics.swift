// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import OSLog
import SwiftUI
import UniformTypeIdentifiers

/// Help → Export Diagnostics…: app version, macOS, settings (never credentials: they aren't a
/// settings field and URLs are stored without `user:pass@`) and this run's log lines from the
/// last hour (credentials are redacted at the source as `user:***@`). Written only where the
/// user picks in the save panel; nothing is sent anywhere.
enum Diagnostics {
    @MainActor
    static func export(settings: AppSettings) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        let stamp = Date().formatted(.iso8601.year().month().day().dateSeparator(.dash))
        panel.nameFieldStringValue = "NotifyMotion diagnostics \(stamp).txt"
        panel.message = "Diagnostics contain your settings (camera address, zones, Tapo hub address and email) and the last hour of this run's log, but never a password."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task.detached(priority: .utility) {
            let text = report(settings: settings)
            do {
                try Data(text.utf8).write(to: url, options: .atomic)
                Log.app.notice("diagnostics exported (\(text.utf8.count, privacy: .public) bytes)")
            } catch {
                Log.app.error("diagnostics export failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    nonisolated static func report(settings: AppSettings, since: TimeInterval = 3600) -> String {
        var out = "NotifyMotion \(Bundle.main.appVersion)\n"
        out += "macOS \(ProcessInfo.processInfo.operatingSystemVersionString), \(ProcessInfo.processInfo.processorCount) cores\n"
        out += "Exported \(Date().formatted(.iso8601))\n\n== Settings ==\n"
        if let data = try? SettingsStore.encode(settings) { out += String(decoding: data, as: UTF8.self) }
        out += "\n\n== Log (this run, last \(Int(since / 60)) min) ==\n"
        out += logLines(since: since).joined(separator: "\n")
        return redact(out)
    }

    nonisolated static func logLines(since: TimeInterval) -> [String] {
        guard let store = try? OSLogStore(scope: .currentProcessIdentifier) else { return ["(log not available)"] }
        let start = store.position(date: Date().addingTimeInterval(-since))
        let predicate = NSPredicate(format: "subsystem == %@", Log.subsystem)
        guard let entries = try? store.getEntries(at: start, matching: predicate) else { return ["(log not available)"] }
        return entries.compactMap { $0 as? OSLogEntryLog }.map {
            "\($0.date.formatted(.iso8601.time(includingFractionalSeconds: true))) [\($0.category)] \($0.composedMessage)"
        }
    }

    /// Belt and braces: whatever slipped through, no `user:password@` survives in the file.
    nonisolated static func redact(_ s: String) -> String {
        s.replacing(/(rtsp[s]?:\/\/)([^\/\s:@]+):([^\/\s@]+)@/) { m in "\(m.output.1)\(m.output.2):***@" }
    }
}

struct DiagnosticsCommands: Commands {
    let camera: CameraController

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Link("NotifyMotion Help (setup, privacy, uninstall)", destination: ThirdPartyComponents.readme)
            Divider()
            Button("Export Diagnostics…") { Diagnostics.export(settings: camera.settings) }
        }
    }
}
