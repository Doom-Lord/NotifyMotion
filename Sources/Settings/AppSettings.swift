// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Everything the app remembers between launches. The SecuritySpy URL is saved whole, `auth=<token>`
/// included (owner decision 2026-11-30, CLAUDE.md rule 2, DECISIONS.md): a localhost URL with a resource
/// token scoped to this one stream. In memory the token is kept apart (`RTSPSettings.key`) so the URL can
/// be shown and logged as it is; it is never logged (`auth=***`). A `user:pass@` part is never stored.
struct AppSettings: Codable, Equatable, Sendable {
    /// 5 = simplification (2026-11-30, tag `pre-simplify` = before): one zone, two thresholds. Older files are
    /// converted once, while decoding (`convertedZone`); `SettingsStore.load` keeps a copy of them first.
    static let currentSchemaVersion = 5

    var schemaVersion = AppSettings.currentSchemaVersion
    /// Shown in the window title and menu bar instead of the address. Empty = not set.
    var cameraName = ""
    var rtsp = RTSPSettings()
    var detection = DetectionSettings()
    /// The detection zone (PRD §4), normalised coordinates; nil = none drawn yet.
    var zone: Zone?
    /// The crossing line (PRD §4), normalised; nil = none drawn yet (never triggers).
    var line: CrossingLine?
    /// Confidence and second-look thresholds (Settings → Detection).
    var filters = FilterSettings()
    /// Arm state, output device, imported sounds (PRD §5, §7). The zone's and the line's own sounds are on them.
    var sound = SoundSettings()
    /// Snapshot retention (PRD §6).
    var library = LibrarySettings()

    // Keys of older files that are no longer read: `zones` (converted, see `convertedZone`), `masks`,
    // `falsePositives`, `source`, `webcam*`, most of `filters`, `onboardingCompleted` (the
    // Getting Started guide, removed in simplification Batch 5) and `tapo` (the Tapo hub siren, removed
    // 2026-11-30).
    enum CodingKeys: String, CodingKey {
        case schemaVersion, cameraName, rtsp, detection, zone, line
        case filters, sound, library
    }

    struct RTSPSettings: Codable, Equatable, Sendable {
        /// The one stream (preview, detection, snapshots): a SecuritySpy re-stream URL (`cameraNum=`), without
        /// its `auth=` parameter (that is `key`). settings.json holds the two as one URL.
        var url = RTSPURL.defaultMain
        /// The `auth=` value (SecuritySpy resource token or API key; `.urlKey`). nil = none yet: the login
        /// sheet asks.
        var key: RTSPCredentials?
        // No transport setting: RTP over the RTSP TCP connection only. UDP would need the
        // app to bind receive ports, which the sandbox allows only with network.server
        // (not used, docs/PERMISSIONS_AND_PRIVACY.md). TCP is also more reliable over Wi-Fi.
        // (`useSubStreamForDetection`, the Hikvision `…/102` guess, was dropped with direct camera
        // connections on 2026-11-30; old files' key is ignored. `detectStreamURL`, an optional second
        // SecuritySpy URL for detection, went in simplification Batch 4; old files' key is ignored too.)
        /// Files written before 2026-11-30 said `rememberLogin: true` when the key was in the Keychain. Read
        /// only for the one-time move into this file (`CameraController.migrateRememberedKey`), never written.
        var legacyRememberLogin = false

        enum CodingKeys: String, CodingKey {
            case url
            case legacyRememberLogin = "rememberLogin"
        }

        func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(RTSPURL.withCredentials(url, key), forKey: .url)
        }

        /// `url` without `user:pass@` and with its `auth=` value moved into `key`. A URL that isn't a
        /// SecuritySpy re-stream goes back to the default (and the login sheet asks).
        func sanitized() -> Self {
            var s = self
            if let (clean, embedded) = try? RTSPURL.sanitizeSecuritySpy(url) {
                s.url = clean
                if let embedded { s.key = embedded }
            } else {
                s.url = RTSPURL.defaultMain
                s.key = nil
            }
            if let k = s.key, k.kind != .urlKey || k.password.isEmpty { s.key = nil }
            return s
        }
    }

    struct DetectionSettings: Codable, Equatable, Sendable {
        static let fpsRange = 2...15
        /// Detections per second (ARCHITECTURE.md: default 5, configurable 2–15).
        var fps = 5
        /// Debug overlay: birds, low-score boxes, inference fps/latency (PRD §3).
        var showDebugOverlay = false
    }

    init() {}

    // Tolerant decoding: missing or bad keys take defaults, so adding a field never needs a conversion.
    // The schema version itself is strict (a file whose version can't be read is unreadable, not "version 1").
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        cameraName = c.value(.cameraName, d.cameraName)
        rtsp = c.value(.rtsp, d.rtsp)
        detection = c.value(.detection, d.detection)
        zone = schemaVersion < 5 ? Self.convertedZone(decoder) : c.optional(.zone)
        line = c.optional(.line)
        filters = c.value(.filters, d.filters)
        sound = c.value(.sound, d.sound)
        library = c.value(.library, d.library)
    }

    private enum LegacyKeys: String, CodingKey { case zones, filters }
    private struct LegacyZoneRules: Decodable { var threshold: Double?; var cooldownSeconds: Double? }
    private struct LegacyFilters: Decodable { var cooldownSeconds: Double? }

    /// Schema 4 and older: up to two zones (`zones`) with more rules. The first enabled, valid one becomes
    /// the zone, keeping its id, name, shape and sound; its confidence override (`threshold`) becomes
    /// `minScore`, its cooldown is its own override or the old global one. The other zone and every other
    /// rule (any overlap, size, persistence, dwell) are dropped.
    private static func convertedZone(_ decoder: any Decoder) -> Zone? {
        guard let c = try? decoder.container(keyedBy: LegacyKeys.self) else { return nil }
        let zones: [Zone] = c.value(.zones, [])
        let rules: [LegacyZoneRules] = c.value(.zones, [])
        let globalCooldown = (c.optional(.filters) as LegacyFilters?)?.cooldownSeconds
        guard let i = zones.indices.first(where: { zones[$0].enabled && zones[$0].isValid }) else {
            if !zones.isEmpty { Log.app.notice("settings: no enabled zone to keep, \(zones.count, privacy: .public) dropped") }
            return nil
        }
        var zone = zones[i]
        zone.rule = .feet // the old "any overlap" rule is not carried over
        if rules.count == zones.count {
            zone.minScore = rules[i].threshold
            zone.cooldownSeconds = rules[i].cooldownSeconds ?? globalCooldown ?? zone.cooldownSeconds
        }
        for (j, other) in zones.enumerated() where j != i {
            Log.app.notice("settings: zone \(other.name, privacy: .public) dropped (one zone since schema 5)")
        }
        return zone
    }

    /// Makes sure nothing secret or invalid is ever persisted.
    func sanitized() -> AppSettings {
        var s = self
        s.schemaVersion = Self.currentSchemaVersion
        s.cameraName = Self.sanitized(cameraName: s.cameraName)
        // SecuritySpy re-streams only (2026-11-30): a direct camera URL from an older file can't be used any
        // more, so it goes back to the default (SecuritySpy on this Mac) and the login sheet asks.
        s.rtsp = s.rtsp.sanitized()
        s.detection.fps = min(max(s.detection.fps, DetectionSettings.fpsRange.lowerBound), DetectionSettings.fpsRange.upperBound)
        s.filters = s.filters.sanitized()
        s.zone = s.zone.map { $0.sanitized() }.flatMap { $0.isValid ? $0 : nil }
        s.line = s.line.map { $0.sanitized() }.flatMap { $0.isValid ? $0 : nil }
        s.sound = s.sound.sanitized()
        s.library = s.library.sanitized()
        return s
    }

    static let cameraNameMaxLength = 40

    /// Trimmed, one line, at most 40 characters.
    static func sanitized(cameraName: String) -> String {
        let oneLine = cameraName.components(separatedBy: .newlines).joined(separator: " ")
        return String(oneLine.trimmingCharacters(in: .whitespaces).prefix(cameraNameMaxLength))
    }
}

extension AppSettings.RTSPSettings {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self()
        url = c.value(.url, d.url)
        legacyRememberLogin = c.value(.legacyRememberLogin, d.legacyRememberLogin)
        self = sanitized()
    }
}

extension AppSettings.DetectionSettings {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self()
        fps = c.value(.fps, d.fps)
        showDebugOverlay = c.value(.showDebugOverlay, d.showDebugOverlay)
    }
}

/// Loads and saves `Application Support/NotifyMotion/settings.json` (inside the sandbox container).
struct SettingsStore: Sendable {
    let fileURL: URL

    static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appending(path: "NotifyMotion", directoryHint: .isDirectory).appending(path: "settings.json")
    }

    init(fileURL: URL = SettingsStore.defaultURL) {
        self.fileURL = fileURL
    }

    func load() -> AppSettings {
        guard let data = try? Data(contentsOf: fileURL) else { return AppSettings() }
        do {
            if let version = Self.schemaVersion(of: data), version > AppSettings.currentSchemaVersion {
                // written by a newer NotifyMotion: keep a copy before this version saves over it
                backUp(suffix: "v\(version)")
                Log.app.notice("settings are from a newer version (schema \(version, privacy: .public)), copy kept")
            }
            if let version = Self.schemaVersion(of: data), version < AppSettings.currentSchemaVersion {
                // converted on load (one zone, schema 5): keep the old file as it was
                backUp(suffix: "v\(version)")
                Log.app.notice("settings converted from schema \(version, privacy: .public), copy kept")
            }
            return try Self.decode(data)
        } catch {
            backUp(suffix: "unreadable")
            Log.app.error("settings unreadable, copy kept, using defaults: \(error.localizedDescription, privacy: .public)")
            return AppSettings()
        }
    }

    /// `settings.json` → `settings.<suffix>.json` (once; an existing copy is kept).
    func backUp(suffix: String) {
        let copy = fileURL.deletingPathExtension().appendingPathExtension(suffix).appendingPathExtension("json")
        guard !FileManager.default.fileExists(atPath: copy.path) else { return }
        try? FileManager.default.copyItem(at: fileURL, to: copy)
    }

    static func schemaVersion(of data: Data) -> Int? {
        struct Header: Decodable { var schemaVersion: Int? }
        return (try? JSONDecoder().decode(Header.self, from: data))?.schemaVersion
    }

    func save(_ settings: AppSettings) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.encode(settings).write(to: fileURL, options: [.atomic])
    }

    static func encode(_ settings: AppSettings) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(settings.sanitized())
    }

    static func decode(_ data: Data) throws -> AppSettings {
        try JSONDecoder().decode(AppSettings.self, from: data).sanitized()
    }
}
