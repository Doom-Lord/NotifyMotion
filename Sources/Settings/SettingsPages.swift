// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

// What each Settings page edits in its draft (Save button). A page only holds the values it shows;
// values that change outside Settings (zone and mask shapes, learned boxes, armed) stay out, so a Save
// never writes over them.

/// Settings → Camera.
struct CameraPage: Equatable, Sendable {
    var source: AppSettings.SourceKind
    var cameraName: String
    var mainURL: String
    var detectURL: String
    var useSubStream: Bool
    var webcamID: String?
    var powerLineFrequency: PowerLineFrequency

    init(_ s: AppSettings) {
        source = s.source
        cameraName = s.cameraName
        mainURL = s.rtsp.url
        detectURL = s.rtsp.detectStreamURL ?? ""
        useSubStream = s.rtsp.useSubStreamForDetection
        webcamID = s.webcam.deviceID
        powerLineFrequency = s.webcam.powerLineFrequency
    }
}

/// Settings → Detection. The sensitivity preset rewrites the Advanced knobs when saved.
struct DetectionPage: Equatable, Sendable {
    var fps: Int
    var showDebugOverlay: Bool
    /// nil = Custom (changed by hand in Advanced).
    var sensitivity: FilterSettings.Sensitivity?

    init(_ s: AppSettings) {
        fps = s.detection.fps
        showDebugOverlay = s.detection.showDebugOverlay
        sensitivity = s.filters.sensitivity
    }
}

/// Settings → Sounds (the per-zone sounds are on the Zones page).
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

/// Settings → Zones: every field of the current source's zones except the shape (drawn on the main
/// window, saved there at once).
struct ZonesPage: Equatable, Sendable {
    var zones: [Zone]

    init(_ s: AppSettings) {
        zones = s.zones.map { var z = $0; z.points = []; return z }
    }

    /// The edits written into the live zones: same zones and shapes, the page's other fields.
    /// `keepSound`: leave each live zone's sound (it is saved through the sound controller instead).
    func merged(into live: [Zone], keepSound: Bool = false) -> [Zone] {
        SettingsItems.merged(zones, into: live) { edited, live in
            var z = edited
            z.points = live.points
            if keepSound { z.sound = live.sound }
            return z
        }
    }

    /// Zones added or deleted elsewhere while the page has unsaved edits.
    func reconciled(with live: ZonesPage) -> ZonesPage {
        var p = self
        p.zones = SettingsItems.reconciled(zones, with: live.zones)
        return p
    }
}

/// Settings → Ignore Masks: names and on/off (the shapes are drawn on the main window).
struct MasksPage: Equatable, Sendable {
    var masks: [IgnoreMask]

    init(_ s: AppSettings) {
        masks = s.masks.map { var m = $0; m.points = []; return m }
    }

    func merged(into live: [IgnoreMask]) -> [IgnoreMask] {
        SettingsItems.merged(masks, into: live) { edited, live in
            var m = edited
            m.points = live.points
            return m
        }
    }

    func reconciled(with live: MasksPage) -> MasksPage {
        var p = self
        p.masks = SettingsItems.reconciled(masks, with: live.masks)
        return p
    }
}

enum SettingsItems {
    /// Live order and membership; an edited copy replaces a live item with the same id.
    static func merged<T: Identifiable>(_ edited: [T], into live: [T], combine: (T, T) -> T) -> [T] {
        live.map { l in edited.first { $0.id == l.id }.map { combine($0, l) } ?? l }
    }

    /// Live order and membership, keeping the edited copy of items that are still there.
    static func reconciled<T: Identifiable>(_ edited: [T], with live: [T]) -> [T] {
        live.map { l in edited.first { $0.id == l.id } ?? l }
    }
}
