// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation

/// Top-level UI state. Heavy work lives in actors; this only holds what views show.
@MainActor
@Observable
final class AppModel {
    enum ModelStatus: Equatable {
        case notLoaded
        case loading
        case loaded(ModelInfo)
        case failed(String)
    }

    private(set) var modelStatus: ModelStatus = .notLoaded
    let camera: CameraController
    let detection: DetectionController
    let sound: SoundController
    let zoneEditor = ZoneEditorModel()
    private let runner: ModelRunner
    private var started = false

    init() {
        let camera = CameraController()
        let runner = ModelRunner()
        self.camera = camera
        self.runner = runner
        let detection = DetectionController(camera: camera, runner: runner)
        let sound = SoundController(camera: camera)
        detection.onTrigger = { [weak sound] e in sound?.trigger(e) }
        self.detection = detection
        self.sound = sound
    }

    func start() async {
        guard !started else { return }
        started = true
        Log.app.notice("NotifyMotion starting, version \(Bundle.main.appVersion, privacy: .public)")
        Log.capture.notice("\(FFmpegInfo.describe(), privacy: .public)")
        sound.start()
        camera.startAtLaunch()
        modelStatus = .loading
        do {
            let info = try await runner.load()
            modelStatus = .loaded(info)
            detection.start()
        } catch {
            Log.detect.error("model load failed: \(error.localizedDescription, privacy: .public)")
            modelStatus = .failed(error.localizedDescription)
        }
    }
}

extension Bundle {
    var appVersion: String {
        let short = infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}
