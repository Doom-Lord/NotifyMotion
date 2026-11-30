// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

// What each Settings page edits in its draft (Save button). A page only holds the values it shows;
// values that change outside Settings (the zone's shape, armed) stay out, so a Save
// never writes over them.

/// Settings → Camera.
struct CameraPage: Equatable, Sendable {
    var cameraName: String
    /// The URL with its token hidden (`auth=***`); typed back unchanged it keeps the token.
    var mainURL: String

    init(_ s: AppSettings) {
        cameraName = s.cameraName
        mainURL = RTSPURL.redacted(s.rtsp.url, s.rtsp.key)
    }
}

/// Settings → Detection (tabs Zone | Detector): the zone (every field except its shape, drawn on the main
/// window and saved there at once, and its sound, on the Alarm page) and the detector.
struct DetectionPage: Equatable, Sendable {
    var fps: Int
    var showDebugOverlay: Bool
    var filters: FilterSettings
    /// The zone without its points and sound (nil = none).
    var zone: Zone?

    init(_ s: AppSettings) {
        fps = s.detection.fps
        showDebugOverlay = s.detection.showDebugOverlay
        filters = s.filters
        zone = s.zone.map { var z = $0; z.points = []; z.sound = ZoneSound(); return z }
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

    /// The zone added, replaced or deleted elsewhere while the page has unsaved edits.
    func reconciled(with live: DetectionPage) -> DetectionPage {
        var p = self
        if p.zone?.id != live.zone?.id { p.zone = live.zone }
        return p
    }
}

/// The zone's sound on the Alarm page, with its id and name (Test, labels).
struct TriggerSound: Equatable, Sendable, AlarmSource {
    var id: UUID
    var name: String
    var sound: ZoneSound
    var kindName: String { "zone" }

    init(_ z: Zone) { id = z.id; name = z.name; sound = z.sound }
}

/// Settings → Alarm (tabs Zone | General): the zone's sound, the defaults and limits.
struct AlarmPage: Equatable, Sendable {
    var outputDeviceUID: String?
    var loopMaxSeconds: Double
    var zone: TriggerSound?

    init(_ s: AppSettings) {
        outputDeviceUID = s.sound.outputDeviceUID
        loopMaxSeconds = s.sound.loopMaxSeconds
        zone = s.zone.map(TriggerSound.init)
    }

    /// A zone added, replaced or deleted elsewhere wins; its name follows the live one (edited on the
    /// Detection page).
    func reconciled(with live: AlarmPage) -> AlarmPage {
        var p = self
        if p.zone?.id != live.zone?.id { p.zone = live.zone } else if let n = live.zone?.name { p.zone?.name = n }
        return p
    }
}
