// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Everything the app remembers between launches. **Credentials are deliberately not a field**
/// (CLAUDE.md rule 2): the RTSP URLs here are always stored without `user:pass@`; a remembered camera
/// login and the Tapo password live in the Keychain only.
struct AppSettings: Codable, Equatable, Sendable {
    /// 1 = Phases 0–5. 2 = v1.0 (Phase 6): `onboardingCompleted`. 3 = v1.1: Sensitivity presets
    /// (files whose filters still match the old defaults move to Balanced). 4 = zones, masks and
    /// learned boxes per source (IP camera / webcam; the webcam's are dropped since it was removed).
    static let currentSchemaVersion = 4

    var schemaVersion = AppSettings.currentSchemaVersion
    /// Shown in the window title and menu bar instead of the address. Empty = not set.
    var cameraName = ""
    var rtsp = RTSPSettings()
    var detection = DetectionSettings()
    /// Detection zones (max 2) and ignore masks (max 4), normalised coordinates (PRD §4).
    var zones: [Zone] = []
    var masks: [IgnoreMask] = []
    /// Pigeon-defence filters (DETECTION_AND_PIGEONS.md), shown in Settings → Advanced.
    var filters = FilterSettings()
    /// Layer 7 "Not a person" boxes.
    var falsePositives: [LearnedFalsePositive] = []
    /// Arm state, output device, imported sounds (PRD §5, §7). Per-zone sound is on `Zone`.
    var sound = SoundSettings()
    /// Snapshot retention (PRD §6).
    var library = LibrarySettings()
    /// Tapo hub siren (H200) on the LAN.
    var tapo = TapoSettings()
    /// The 3-step "Getting started" guide (camera → zones → sounds) was finished or skipped.
    var onboardingCompleted = false

    // Older files may also hold `source`, `webcam`, `webcamZones`, `webcamMasks` (webcam support,
    // removed 2026-11-30): ignored, except that the webcam's shapes and boxes are dropped (see init).
    enum CodingKeys: String, CodingKey {
        case schemaVersion, cameraName, rtsp, detection, zones, masks
        case filters, falsePositives, sound, library, tapo, onboardingCompleted
    }

    private enum LegacyKeys: String, CodingKey { case source }

    /// The `source` tag of an older file's learned box.
    private struct LegacySourceTag: Decodable { var source: String? }

    struct RTSPSettings: Codable, Equatable, Sendable {
        /// Main stream (preview, snapshots): a SecuritySpy re-stream URL (`cameraNum=`), without its key.
        var url = RTSPURL.defaultMain
        // No transport setting: RTP over the RTSP TCP connection only. UDP would need the
        // app to bind receive ports, which the sandbox allows only with network.server
        // (not used, docs/PERMISSIONS_AND_PRIVACY.md). TCP is also more reliable over Wi-Fi.
        // (`useSubStreamForDetection`, the Hikvision `…/102` guess, was dropped with direct camera
        // connections on 2026-11-30; old files' key is ignored.)
        /// Optional second SecuritySpy URL for detection (e.g. the same camera at a smaller width). Nil = main.
        var detectStreamURL: String?
        /// The SecuritySpy API key is in the Keychain (login sheet "Remember", off by default;
        /// owner-approved 2026-11-29). The key itself is never in this file.
        var rememberLogin = false
    }

    struct DetectionSettings: Codable, Equatable, Sendable {
        static let fpsRange = 2...15
        /// Detections per second (ARCHITECTURE.md: default 5, configurable 2–15).
        var fps = 5
        /// Debug overlay: birds, low-score boxes, inference fps/latency (PRD §3).
        var showDebugOverlay = false
    }

    init() {}

    // Tolerant decoding: missing or bad keys take defaults, so adding a field never needs a migration.
    // Only decodes: every version upgrade is in `SettingsStore.migrate`. The schema version itself is
    // strict (a file whose version can't be read is unreadable, not "version 1").
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        cameraName = c.value(.cameraName, d.cameraName)
        rtsp = c.value(.rtsp, d.rtsp)
        detection = c.value(.detection, d.detection)
        zones = c.value(.zones, d.zones)
        masks = c.value(.masks, d.masks)
        filters = c.value(.filters, d.filters)
        falsePositives = c.value(.falsePositives, d.falsePositives)
        sound = c.value(.sound, d.sound)
        library = c.value(.library, d.library)
        tapo = c.value(.tapo, d.tapo)
        onboardingCompleted = c.value(.onboardingCompleted, d.onboardingCompleted)
        dropWebcamShapes(decoder)
    }

    /// Webcam support is gone (2026-11-30). Its zones, masks and learned boxes were drawn on the webcam's
    /// picture, so they are dropped rather than given to the IP camera. Before schema 4 the top-level
    /// `zones` / `masks` / boxes belonged to whichever source was live; from 4 on, each box has its own tag
    /// and the webcam's shapes had their own keys (ignored by `CodingKeys`). Done here, not in `migrate`,
    /// because the `source` keys are not kept.
    private mutating func dropWebcamShapes(_ decoder: any Decoder) {
        if schemaVersion < 4 {
            let legacy = try? decoder.container(keyedBy: LegacyKeys.self)
            if legacy.flatMap({ $0.optional(.source) as String? }) == "webcam" {
                zones = []
                masks = []
                falsePositives = []
            }
        } else if let c = try? decoder.container(keyedBy: CodingKeys.self),
                  let tags: [LegacySourceTag] = c.optional(.falsePositives), tags.count == falsePositives.count {
            falsePositives = zip(falsePositives, tags).filter { $0.1.source != "webcam" }.map(\.0)
        }
    }

    /// Makes sure nothing secret or invalid is ever persisted.
    func sanitized() -> AppSettings {
        var s = self
        s.schemaVersion = Self.currentSchemaVersion
        s.cameraName = Self.sanitized(cameraName: s.cameraName)
        // SecuritySpy re-streams only (2026-11-30): a direct camera URL from an older file can't be used any
        // more, so it goes back to the default (SecuritySpy on this Mac) and the login sheet asks.
        s.rtsp.url = (try? RTSPURL.sanitizeSecuritySpy(s.rtsp.url).url) ?? RTSPURL.defaultMain
        s.rtsp.detectStreamURL = s.rtsp.detectStreamURL.flatMap { try? RTSPURL.sanitizeSecuritySpy($0).url }
        s.detection.fps = min(max(s.detection.fps, DetectionSettings.fpsRange.lowerBound), DetectionSettings.fpsRange.upperBound)
        s.filters = s.filters.sanitized()
        s.zones = Self.sanitized(zones: s.zones)
        s.masks = Self.sanitized(masks: s.masks)
        s.falsePositives = Array(s.falsePositives.suffix(200))
        s.sound = s.sound.sanitized()
        s.library = s.library.sanitized()
        s.tapo = s.tapo.sanitized()
        return s
    }

    static let cameraNameMaxLength = 40

    /// Trimmed, one line, at most 40 characters.
    static func sanitized(cameraName: String) -> String {
        let oneLine = cameraName.components(separatedBy: .newlines).joined(separator: " ")
        return String(oneLine.trimmingCharacters(in: .whitespaces).prefix(cameraNameMaxLength))
    }

    private static func sanitized(zones: [Zone]) -> [Zone] {
        Array(zones.map(Self.sanitized).filter(\.isValid).prefix(Zone.maxCount))
    }

    private static func sanitized(masks: [IgnoreMask]) -> [IgnoreMask] {
        Array(masks.map { m in
            var m = m
            m.points = Array(m.points.prefix(Zone.maxPoints)).map(Geometry.clampUnit)
            return m
        }.filter(\.isValid).prefix(IgnoreMask.maxCount))
    }

    private static func sanitized(_ zone: Zone) -> Zone {
        var z = zone
        z.points = Array(z.points.prefix(Zone.maxPoints)).map(Geometry.clampUnit)
        z.threshold = z.threshold.map { min(max($0, 0.25), 0.99) }
        z.minHeight = z.minHeight.map { min(max($0, 0), 1) }
        z.persistenceFrames = z.persistenceFrames.map { min(max($0, 1), 30) }
        z.minDwellSeconds = z.minDwellSeconds.map { min(max($0, 0), 600) }
        z.cooldownSeconds = z.cooldownSeconds.map { min(max($0, 0), 3600) }
        z.sound = z.sound.sanitized()
        return z
    }
}

extension AppSettings.RTSPSettings {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self()
        url = c.value(.url, d.url)
        detectStreamURL = c.optional(.detectStreamURL)
        rememberLogin = c.value(.rememberLogin, d.rememberLogin)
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
        var settings = try JSONDecoder().decode(AppSettings.self, from: data)
        settings = migrate(settings)
        return settings.sanitized()
    }

    /// One step per old schema version, in order. New fields with defaults need no step (tolerant
    /// decoding); a step is only for values whose meaning changes.
    static func migrate(_ settings: AppSettings) -> AppSettings {
        var s = settings
        if s.schemaVersion < 1 { s.schemaVersion = 1 }
        if s.schemaVersion < 2 {
            // a settings file from before v1.0 belongs to someone who has set the app up: no guide
            s.onboardingCompleted = true
            s.schemaVersion = 2
        }
        if s.schemaVersion < 3 {
            // v1.1 presets: the old defaults (now "Strict") were never chosen, they were just written
            // out, so they move to Balanced. Hand-tuned filters (Custom) are kept as they are.
            if s.filters.sensitivity == .strict { s.filters = s.filters.applying(.balanced) }
            s.schemaVersion = 3
        }
        if s.schemaVersion < 4 {
            // zones per source (v1.1). Webcam support is gone: a file saved with the webcam live had the
            // webcam's shapes at the top level, and the decoder already dropped them.
            s.schemaVersion = 4
        }
        return s
    }
}
