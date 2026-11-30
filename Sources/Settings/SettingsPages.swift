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

/// Settings → Detection (tabs Zone | Line | Detector): the zone and the line (every field except their
/// shapes, drawn on the main window and saved there at once, and their sounds, on the Alarm page) and the
/// detector.
struct DetectionPage: Equatable, Sendable {
    var fps: Int
    var showDebugOverlay: Bool
    var filters: FilterSettings
    /// The zone without its points and sound (nil = none).
    var zone: Zone?
    /// The line without its endpoints and sound (nil = none).
    var line: CrossingLine?

    init(_ s: AppSettings) {
        fps = s.detection.fps
        showDebugOverlay = s.detection.showDebugOverlay
        filters = s.filters
        zone = s.zone.map { var z = $0; z.points = []; z.sound = ZoneSound(); return z }
        line = s.line.map { var l = $0; l.start = .zero; l.end = .zero; l.sound = ZoneSound(); return l }
    }

    /// The edits written into the live zone: same zone, its live shape and sound, the page's other
    /// fields. A zone added, replaced or deleted elsewhere stays as it is live.
    func mergedZone(into live: Zone?) -> Zone? {
        guard let live, let edited = zone, edited.id == live.id else { return live }
        var z = edited
        z.points = live.points
        z.sound = live.sound
        return z
    }

    /// The line's edits written into the live line (same rules as `mergedZone`).
    func mergedLine(into live: CrossingLine?) -> CrossingLine? {
        guard let live, let edited = line, edited.id == live.id else { return live }
        var l = edited
        l.start = live.start
        l.end = live.end
        l.sound = live.sound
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

/// The zone's or the line's sound on the Alarm page, with its id and name (Test, labels).
struct TriggerSound: Equatable, Sendable, AlarmSource {
    enum Kind: Sendable { case zone, line }
    var kind: Kind
    var id: UUID
    var name: String
    var sound: ZoneSound
    var kindName: String { kind == .zone ? "zone" : "line" }

    init(_ z: Zone) { kind = .zone; id = z.id; name = z.name; sound = z.sound }
    init(_ l: CrossingLine) { kind = .line; id = l.id; name = l.name; sound = l.sound }
}

/// Settings → Alarm (tabs Zone | Line | General): the zone's and the line's sounds, the defaults and
/// limits, and the Tapo hub's siren. Connecting the hub (address, account, password) is an action of
/// its own.
struct AlarmPage: Equatable, Sendable {
    var outputDeviceUID: String?
    var loopMaxSeconds: Double
    var oneAlarmAtATime: Bool
    var hub: TapoPage
    var zone: TriggerSound?
    var line: TriggerSound?

    init(_ s: AppSettings) {
        outputDeviceUID = s.sound.outputDeviceUID
        loopMaxSeconds = s.sound.loopMaxSeconds
        oneAlarmAtATime = s.sound.oneAlarmAtATime
        hub = TapoPage(s)
        zone = s.zone.map(TriggerSound.init)
        line = s.line.map(TriggerSound.init)
    }

    /// A zone or line added, replaced or deleted elsewhere wins; names follow the live ones (they are
    /// edited on the Detection page).
    func reconciled(with live: AlarmPage) -> AlarmPage {
        var p = self
        if p.zone?.id != live.zone?.id { p.zone = live.zone } else if let n = live.zone?.name { p.zone?.name = n }
        if p.line?.id != live.line?.id { p.line = live.line } else if let n = live.line?.name { p.line?.name = n }
        return p
    }
}

/// The Tapo hub's siren (part of the Alarm page).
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
