// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Every pigeon-defence knob from docs/DETECTION_AND_PIGEONS.md with its default.
/// All of them are shown (and editable) in Settings → Advanced. Zones may override a few.
/// Areas/heights are fractions of the frame (0.06 = 6 %).
struct FilterSettings: Codable, Equatable, Sendable {
    // Layer 3 — confidence
    /// Per-frame: person detections below this are dropped before tracking.
    var minScore = 0.50
    /// Per-track: median of the last `scoreWindow` scores must reach this ("confirmed person").
    var threshold = 0.70
    var scoreWindow = 5
    // Layer 4 — persistence
    var persistenceFrames = 3
    var minDwellSeconds = 0.0
    var trackIoU = 0.3
    var trackMaxAgeSeconds = 1.5
    // Layer 2 — size & shape
    var minArea = 0.004
    var maxArea = 0.60
    var minHeight = 0.06
    var minAspect = 0.9
    var maxAspect = 4.5
    // Layer 5 — bird veto
    var birdVetoIoU = 0.4
    var birdVetoScore = 0.4
    // Layer 6 — second look
    var secondLook = true
    var secondLookScore = 0.6
    var secondLookPadding = 0.3
    var secondLookMinPixels = 160
    // Layer 7 — learned false positives + stationary suppression
    var falsePositiveIoU = 0.6
    var stationaryDistance = 0.02
    var falsePositiveStationarySeconds = 10.0
    var stationaryRetriggerSeconds = 300.0
    // Layer 8 — cooldown
    var cooldownSeconds = 30.0
    var rearmAfterSeconds = 5.0
    // Region-of-interest crop (ARCHITECTURE.md)
    var roiCrop = true
    var roiMargin = 0.15
    var roiMinPixels = 640
    // Night / IR profile
    var night = NightProfile()

    struct NightProfile: Codable, Equatable, Sendable {
        var mode: NightMode = .auto
        /// Added to `threshold` (and each zone's threshold) at night.
        var thresholdDelta = 0.05
        var minHeight = 0.06
        /// Added to the persistence frames at night.
        var extraPersistenceFrames = 1
    }

    enum NightMode: String, Codable, Sendable, CaseIterable, Identifiable {
        case auto, alwaysDay, alwaysNight
        var id: String { rawValue }
        var label: String {
            switch self {
            case .auto: "Automatic (IR picture)"
            case .alwaysDay: "Never"
            case .alwaysNight: "Always"
            }
        }
    }

    /// Clamp everything to sane ranges (bad JSON, UI typos).
    func sanitized() -> FilterSettings {
        var s = self
        func c(_ v: Double, _ lo: Double, _ hi: Double) -> Double { v.isFinite ? min(max(v, lo), hi) : lo }
        func c(_ v: Int, _ lo: Int, _ hi: Int) -> Int { min(max(v, lo), hi) }
        s.minScore = c(s.minScore, 0.25, 0.99)
        s.threshold = c(s.threshold, 0.25, 0.99)
        s.scoreWindow = c(s.scoreWindow, 1, 15)
        s.persistenceFrames = c(s.persistenceFrames, 1, 30)
        s.minDwellSeconds = c(s.minDwellSeconds, 0, 600)
        s.trackIoU = c(s.trackIoU, 0.05, 0.95)
        s.trackMaxAgeSeconds = c(s.trackMaxAgeSeconds, 0.2, 10)
        s.minArea = c(s.minArea, 0, 1)
        s.maxArea = c(s.maxArea, s.minArea, 1)
        s.minHeight = c(s.minHeight, 0, 1)
        s.minAspect = c(s.minAspect, 0, 20)
        s.maxAspect = c(s.maxAspect, s.minAspect, 20)
        s.birdVetoIoU = c(s.birdVetoIoU, 0.05, 1)
        s.birdVetoScore = c(s.birdVetoScore, 0.25, 1)
        s.secondLookScore = c(s.secondLookScore, 0.25, 0.99)
        s.secondLookPadding = c(s.secondLookPadding, 0, 2)
        s.secondLookMinPixels = c(s.secondLookMinPixels, 32, 2000)
        s.falsePositiveIoU = c(s.falsePositiveIoU, 0.1, 1)
        s.stationaryDistance = c(s.stationaryDistance, 0.001, 0.5)
        s.falsePositiveStationarySeconds = c(s.falsePositiveStationarySeconds, 0, 600)
        s.stationaryRetriggerSeconds = c(s.stationaryRetriggerSeconds, 10, 86_400)
        s.cooldownSeconds = c(s.cooldownSeconds, 0, 3600)
        s.rearmAfterSeconds = c(s.rearmAfterSeconds, 0, 3600)
        s.roiMargin = c(s.roiMargin, 0, 1)
        s.roiMinPixels = c(s.roiMinPixels, 320, 4096)
        s.night.thresholdDelta = c(s.night.thresholdDelta, -0.5, 0.5)
        s.night.minHeight = c(s.night.minHeight, 0, 1)
        s.night.extraPersistenceFrames = c(s.night.extraPersistenceFrames, 0, 30)
        return s
    }
}

extension FilterSettings {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = FilterSettings()
        minScore = c.value(.minScore, d.minScore)
        threshold = c.value(.threshold, d.threshold)
        scoreWindow = c.value(.scoreWindow, d.scoreWindow)
        persistenceFrames = c.value(.persistenceFrames, d.persistenceFrames)
        minDwellSeconds = c.value(.minDwellSeconds, d.minDwellSeconds)
        trackIoU = c.value(.trackIoU, d.trackIoU)
        trackMaxAgeSeconds = c.value(.trackMaxAgeSeconds, d.trackMaxAgeSeconds)
        minArea = c.value(.minArea, d.minArea)
        maxArea = c.value(.maxArea, d.maxArea)
        minHeight = c.value(.minHeight, d.minHeight)
        minAspect = c.value(.minAspect, d.minAspect)
        maxAspect = c.value(.maxAspect, d.maxAspect)
        birdVetoIoU = c.value(.birdVetoIoU, d.birdVetoIoU)
        birdVetoScore = c.value(.birdVetoScore, d.birdVetoScore)
        secondLook = c.value(.secondLook, d.secondLook)
        secondLookScore = c.value(.secondLookScore, d.secondLookScore)
        secondLookPadding = c.value(.secondLookPadding, d.secondLookPadding)
        secondLookMinPixels = c.value(.secondLookMinPixels, d.secondLookMinPixels)
        falsePositiveIoU = c.value(.falsePositiveIoU, d.falsePositiveIoU)
        stationaryDistance = c.value(.stationaryDistance, d.stationaryDistance)
        falsePositiveStationarySeconds = c.value(.falsePositiveStationarySeconds, d.falsePositiveStationarySeconds)
        stationaryRetriggerSeconds = c.value(.stationaryRetriggerSeconds, d.stationaryRetriggerSeconds)
        cooldownSeconds = c.value(.cooldownSeconds, d.cooldownSeconds)
        rearmAfterSeconds = c.value(.rearmAfterSeconds, d.rearmAfterSeconds)
        roiCrop = c.value(.roiCrop, d.roiCrop)
        roiMargin = c.value(.roiMargin, d.roiMargin)
        roiMinPixels = c.value(.roiMinPixels, d.roiMinPixels)
        night = c.value(.night, d.night)
    }
}

extension FilterSettings.NightProfile {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self()
        mode = c.value(.mode, d.mode)
        thresholdDelta = c.value(.thresholdDelta, d.thresholdDelta)
        minHeight = c.value(.minHeight, d.minHeight)
        extraPersistenceFrames = c.value(.extraPersistenceFrames, d.extraPersistenceFrames)
    }
}
