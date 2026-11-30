// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The sounds the zone and the line can use (PRD §5): the bundled tones (7 from `tools/make_sounds`,
/// CC0, plus the owner's "Modern buzzer", added 2026-11-30 as a bundled file instead of an import).
/// Spoken alerts and imported sounds were removed on 2026-11-30 (docs/DECISIONS.md); their files may
/// still be in the container's `Sounds/` folder, unused.
///
/// Ids: `builtin:<file>`.
struct SoundLibrary: Sendable {
    struct Entry: Equatable, Sendable, Identifiable {
        var id: String
        var name: String
    }

    static let builtins: [(file: String, name: String)] = [
        ("soft-chime", "Soft chime"), ("doorbell", "Two-tone doorbell"), ("triple-beep", "Triple beep"),
        ("urgent-beep", "Urgent beep"), ("siren-sweep", "Siren sweep"), ("bell-ding", "Bell ding"),
        ("gentle-ping", "Gentle ping"), ("modern-buzzer", "Modern buzzer"),
    ]

    let bundle: Bundle

    init(bundle: Bundle = .main) {
        self.bundle = bundle
    }

    var entries: [Entry] {
        Self.builtins.map { Entry(id: "builtin:\($0.file)", name: $0.name) }
    }

    static func key(of id: String) -> String {
        guard let colon = id.firstIndex(of: ":") else { return id }
        return String(id[id.index(after: colon)...])
    }

    func name(of id: String) -> String? {
        entries.first { $0.id == id }?.name
    }

    /// The bundled file to play, or nil for an unknown id.
    func url(for id: String) -> URL? {
        guard id.hasPrefix("builtin:") else { return nil }
        let key = Self.key(of: id)
        guard Self.builtins.contains(where: { $0.file == key }),
              let url = bundle.url(forResource: key, withExtension: "caf"),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }
}
