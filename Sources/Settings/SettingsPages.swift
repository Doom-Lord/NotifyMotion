// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

// What each Settings page edits in its draft (Save button). A page only holds the values it shows;
// values that change outside Settings (the zone's shape, armed) stay out, so a Save
// never writes over them.

/// Settings → Camera.
struct CameraPage: Equatable, Sendable {
    var cameraName: String
    var mainURL: String
    var detectURL: String

    init(_ s: AppSettings) {
        cameraName = s.cameraName
        mainURL = s.rtsp.url
        detectURL = s.rtsp.detectStreamURL ?? ""
    }
}

/// Settings → Detection: the zone and the line (every field except their shapes, drawn on the main
/// window and saved there at once) and the detector.
struct DetectionPage: Equatable, Sendable {
    var fps: Int
    var showDebugOverlay: Bool
    var filters: FilterSettings
    /// The zone without its points (nil = none).
    var zone: Zone?
    /// The line without its endpoints (nil = none).
    var line: CrossingLine?

    init(_ s: AppSettings) {
        fps = s.detection.fps
        showDebugOverlay = s.detection.showDebugOverlay
        filters = s.filters
        zone = s.zone.map { var z = $0; z.points = []; return z }
        line = s.line.map { var l = $0; l.start = .zero; l.end = .zero; return l }
    }

    /// The edits written into the live zone: same zone and shape, the page's other fields. A zone
    /// added, replaced or deleted elsewhere stays as it is live.
    /// `keepSound`: leave the live sound (it is saved through the sound controller instead).
    func mergedZone(into live: Zone?, keepSound: Bool = false) -> Zone? {
        guard let live, let edited = zone, edited.id == live.id else { return live }
        var z = edited
        z.points = live.points
        if keepSound { z.sound = live.sound }
        return z
    }

    /// The line's edits written into the live line (same rules as `mergedZone`).
    func mergedLine(into live: CrossingLine?, keepSound: Bool = false) -> CrossingLine? {
        guard let live, let edited = line, edited.id == live.id else { return live }
        var l = edited
        l.start = live.start
        l.end = live.end
        if keepSound { l.sound = live.sound }
        return l
    }

    /// The zone or line added, replaced or deleted elsewhere while the page has unsaved edits.
    func reconciled(with live: DetectionPage) -> DetectionPage {
        var p = self
        if p.zone?.id != live.zone?.id { p.zone = live.zone }
        if p.line?.id != live.line?.id { p.line = live.line }
        return p
    }
}

/// Settings → Sounds (the zone's sound is on the Detection page).
struct SoundPage: Equatable, Sendable {
    var outputDeviceUID: String?
    var loopMaxSeconds: Double
    var oneAlarmAtATime: Bool

    init(_ s: AppSettings) {
        outputDeviceUID = s.sound.outputDeviceUID
        loopMaxSeconds = s.sound.loopMaxSeconds
        oneAlarmAtATime = s.sound.oneAlarmAtATime
    }
}

/// Settings → Tapo Hub: the siren. Connecting (address, account, password) is an action of its own.
struct TapoPage: Equatable, Sendable {
    var enabled: Bool
    var sound: String
    var volume: Int
    var durationSeconds: Int

    init(_ s: AppSettings) {
        enabled = s.tapo.enabled
        sound = s.tapo.sound
        volume = s.tapo.volume
        durationSeconds = s.tapo.durationSeconds
    }
}
