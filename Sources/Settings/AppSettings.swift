// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Everything the app remembers between launches. **Credentials are deliberately not a field**
/// (CLAUDE.md rule 2): the RTSP URLs here are always stored without `user:pass@`; a remembered camera
/// login and the Tapo password live in the Keychain only.
struct AppSettings: Codable, Equatable, Sendable {
    /// 1 = Phases 0–5. 2 = v1.0 (Phase 6): `onboardingCompleted`. 3 = v1.1: Sensitivity presets
    /// (files whose filters still match the old defaults move to Balanced). 4 = zones, masks and
    /// learned boxes per source (an older file's belong to the source it was saved with).
    static let currentSchemaVersion = 4

    var schemaVersion = AppSettings.currentSchemaVersion
    var source: SourceKind = .rtsp
    /// Shown in the window title and menu bar instead of the address / webcam name. Empty = not set.
    var cameraName = ""
    var rtsp = RTSPSettings()
    var webcam = WebcamSettings()
    var detection = DetectionSettings()
    /// Detection zones (max 2) and ignore masks (max 4) of each source, normalised coordinates (PRD §4).
    /// The IP camera's keep the old `zones` / `masks` keys, so files from before v1.1 load unchanged;
    /// the webcam starts with none (it never triggers until a zone is drawn on it).
    var cameraZones: [Zone] = []
    var cameraMasks: [IgnoreMask] = []
    var webcamZones: [Zone] = []
    var webcamMasks: [IgnoreMask] = []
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
    /// The 3-step "Getting started" guide (source → zones → sounds) was finished or skipped.
    var onboardingCompleted = false

    enum SourceKind: String, Codable, Sendable, CaseIterable {
        case rtsp
        case webcam
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion, source, cameraName, rtsp, webcam, detection
        case cameraZones = "zones", cameraMasks = "masks", webcamZones, webcamMasks
        case filters, falsePositives, sound, library, tapo, onboardingCompleted
    }

    /// The live source's zones: everything that draws, edits or evaluates zones goes through these.
    var zones: [Zone] {
        get { zones(for: source) }
        set { setZones(newValue, for: source) }
    }

    var masks: [IgnoreMask] {
        get { masks(for: source) }
        set {
            switch source {
            case .rtsp: cameraMasks = newValue
            case .webcam: webcamMasks = newValue
            }
        }
    }

    func zones(for kind: SourceKind) -> [Zone] {
        switch kind {
        case .rtsp: cameraZones
        case .webcam: webcamZones
        }
    }

    func masks(for kind: SourceKind) -> [IgnoreMask] {
        switch kind {
        case .rtsp: cameraMasks
        case .webcam: webcamMasks
        }
    }

    mutating func setZones(_ zones: [Zone], for kind: SourceKind) {
        switch kind {
        case .rtsp: cameraZones = zones
        case .webcam: webcamZones = zones
        }
    }

    /// Zones of both sources (a snapshot's zone may belong to the source that is not live).
    var allZones: [Zone] { cameraZones + webcamZones }

    /// The source a zone belongs to, nil if it's gone.
    func sourceKind(ofZone id: UUID) -> SourceKind? {
        if cameraZones.contains(where: { $0.id == id }) { return .rtsp }
        if webcamZones.contains(where: { $0.id == id }) { return .webcam }
        return nil
    }

    /// Learned "Not a person" boxes are positions in one source's picture: only the live source's apply.
    var activeFalsePositives: [LearnedFalsePositive] {
        falsePositives.filter { $0.source == source }
    }

    struct RTSPSettings: Codable, Equatable, Sendable {
        /// Main stream (preview, snapshots).
        var url = RTSPURL.defaultMain
        // No transport setting: RTP over the RTSP TCP connection only. UDP would need the
        // app to bind receive ports, which the sandbox allows only with network.server
        // (not used, docs/PERMISSIONS_AND_PRIVACY.md). TCP is also more reliable over Wi-Fi.
        /// When the sub-stream probe finds 102, run detection on it (PRD §2.1, default ON).
        var useSubStreamForDetection = true
        /// Manual detect-stream URL; overrides the automatic `…/102` guess. Nil = automatic.
        var detectStreamURL: String?
        /// The camera username + password are in the Keychain (login sheet "Remember", off by default;
        /// owner-approved 2026-11-29). The login itself is never in this file.
        var rememberLogin = false
    }

    struct WebcamSettings: Codable, Equatable, Sendable {
        /// `AVCaptureDevice.uniqueID` of the chosen webcam. Nil = first available.
        var deviceID: String?
        var powerLineFrequency: PowerLineFrequency = .hz50
    }

    struct DetectionSettings: Codable, Equatable, Sendable {
        static let fpsRange = 2...15
        /// Detections per second (ARCHITECTURE.md: default 5, configurable 2–15).
        var fps = 5
        /// Debug overlay: birds, low-score boxes, inference fps/latency (PRD §3).
        var showDebugOverlay = false
    }

    init() {}

    // Tolerant decoding: missing keys take defaults, so adding a field never needs a migration.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        source = (try? c.decodeIfPresent(SourceKind.self, forKey: .source)) ?? d.source
        cameraName = c.value(.cameraName, d.cameraName)
        rtsp = (try? c.decodeIfPresent(RTSPSettings.self, forKey: .rtsp)) ?? d.rtsp
        webcam = (try? c.decodeIfPresent(WebcamSettings.self, forKey: .webcam)) ?? d.webcam
        detection = (try? c.decodeIfPresent(DetectionSettings.self, forKey: .detection)) ?? d.detection
        cameraZones = c.value(.cameraZones, d.cameraZones)
        cameraMasks = c.value(.cameraMasks, d.cameraMasks)
        webcamZones = c.value(.webcamZones, d.webcamZones)
        webcamMasks = c.value(.webcamMasks, d.webcamMasks)
        filters = c.value(.filters, d.filters)
        // v1.1: the old defaults (now "Strict") were never chosen, they were just written out. Hand-tuned
        // filters (Custom) are kept as they are.
        if schemaVersion < 3, filters.sensitivity == .strict { filters = filters.applying(.balanced) }
        falsePositives = c.value(.falsePositives, d.falsePositives)
        // v1.1: one set of shapes for whichever source was live; they were drawn on that picture
        if schemaVersion < 4, source == .webcam {
            (webcamZones, cameraZones) = (cameraZones, [])
            (webcamMasks, cameraMasks) = (cameraMasks, [])
            for i in falsePositives.indices { falsePositives[i].source = .webcam }
        }
        sound = c.value(.sound, d.sound)
        library = c.value(.library, d.library)
        tapo = c.value(.tapo, d.tapo)
        onboardingCompleted = c.value(.onboardingCompleted, d.onboardingCompleted)
    }

    /// Makes sure nothing secret or invalid is ever persisted.
    func sanitized() -> AppSettings {
        var s = self
        s.schemaVersion = Self.currentSchemaVersion
        s.cameraName = Self.sanitized(cameraName: s.cameraName)
        s.rtsp.url = (try? RTSPURL.sanitize(s.rtsp.url).url) ?? RTSPURL.defaultMain
        if let detect = s.rtsp.detectStreamURL {
            s.rtsp.detectStreamURL = (try? RTSPURL.sanitize(detect).url)
        }
        s.detection.fps = min(max(s.detection.fps, DetectionSettings.fpsRange.lowerBound), DetectionSettings.fpsRange.upperBound)
        s.filters = s.filters.sanitized()
        s.cameraZones = Self.sanitized(zones: s.cameraZones)
        s.webcamZones = Self.sanitized(zones: s.webcamZones)
        s.cameraMasks = Self.sanitized(masks: s.cameraMasks)
        s.webcamMasks = Self.sanitized(masks: s.webcamMasks)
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
        url = (try? c.decodeIfPresent(String.self, forKey: .url)) ?? d.url
        useSubStreamForDetection = (try? c.decodeIfPresent(Bool.self, forKey: .useSubStreamForDetection)) ?? d.useSubStreamForDetection
        detectStreamURL = try? c.decodeIfPresent(String.self, forKey: .detectStreamURL)
        rememberLogin = c.value(.rememberLogin, d.rememberLogin)
    }
}

extension AppSettings.WebcamSettings {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self()
        deviceID = try? c.decodeIfPresent(String.self, forKey: .deviceID)
        powerLineFrequency = (try? c.decodeIfPresent(PowerLineFrequency.self, forKey: .powerLineFrequency)) ?? d.powerLineFrequency
    }
}

extension AppSettings.DetectionSettings {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self()
        fps = (try? c.decodeIfPresent(Int.self, forKey: .fps)) ?? d.fps
        showDebugOverlay = (try? c.decodeIfPresent(Bool.self, forKey: .showDebugOverlay)) ?? d.showDebugOverlay
    }
}

/// UVC Processing Unit power-line-frequency (anti-flicker) values.
enum PowerLineFrequency: String, Codable, Sendable, CaseIterable, Identifiable {
    case off
    case hz50
    case hz60

    var id: String { rawValue }

    /// Value of `PU_POWER_LINE_FREQUENCY_CONTROL` (UVC 1.1 §4.2.2.3.6).
    var uvcValue: UInt8 {
        switch self {
        case .off: 0
        case .hz50: 1
        case .hz60: 2
        }
    }

    init?(uvcValue: UInt8) {
        switch uvcValue {
        case 0: self = .off
        case 1: self = .hz50
        case 2: self = .hz60
        default: return nil
        }
    }

    var label: String {
        switch self {
        case .off: "Off"
        case .hz50: "50 Hz"
        case .hz60: "60 Hz"
        }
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

    /// One step per old schema version. New fields with defaults need no step (tolerant decoding);
    /// a step is only for values whose meaning changes.
    static func migrate(_ settings: AppSettings) -> AppSettings {
        var s = settings
        if s.schemaVersion < 1 { s.schemaVersion = 1 }
        if s.schemaVersion < 2 {
            // a settings file from before v1.0 belongs to someone who has set the app up: no guide
            s.onboardingCompleted = true
            s.schemaVersion = 2
        }
        return s
    }
}
