// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
@testable import NotifyMotion

// Shared by every suite (one test target, project.yml).

private final class TestBundleToken {}

/// The test bundle: fixtures under Tests/Fixtures (the app's own resources are in `Bundle.main`).
var testBundle: Bundle { Bundle(for: TestBundleToken.self) }

/// A new, empty folder in the temporary directory (`nm-<name>-<UUID>`).
func tempDir(_ name: String = "test") -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "nm-\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// `settings.json` in a new temp folder (not written yet).
func tempSettingsFile(_ name: String = "settings") -> URL {
    tempDir(name).appending(path: "settings.json")
}

/// Polls `cond` every 25 ms until it holds or `attempts` run out (saves and callbacks land on other queues).
/// The caller checks the condition itself afterwards.
func eventually(attempts: Int = 40, isolation: isolated (any Actor)? = #isolation, _ cond: () -> Bool) async throws {
    for _ in 0..<attempts where !cond() { try await Task.sleep(for: .milliseconds(25)) }
}

/// A file's text, or "" when it can't be read (yet).
func fileText(_ url: URL) -> String {
    (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) } ?? ""
}
