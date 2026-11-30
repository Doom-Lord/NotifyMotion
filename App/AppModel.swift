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
    /// Page shown in the Settings window (set before `openSettings()` to jump to one).
    var settingsPane: SettingsPane = .general
    /// The Detection and Alarm pages' tabs; the last one is remembered (UserDefaults, a convenience).
    var detectionTab: DetectionTab = DetectionTab(rawValue: UserDefaults.standard.string(forKey: "detectionTab") ?? "") ?? .zone {
        didSet { UserDefaults.standard.set(detectionTab.rawValue, forKey: "detectionTab") }
    }
    var alarmTab: AlarmTab = AlarmTab(rawValue: UserDefaults.standard.string(forKey: "alarmTab") ?? "") ?? .zone {
        didSet { UserDefaults.standard.set(alarmTab.rawValue, forKey: "alarmTab") }
    }
    let camera: CameraController
    let detection: DetectionController
    let sound: SoundController
    let library: LibraryController
    let zoneEditor = ZoneEditorModel()
    let loginItem: LoginItemController
    /// Settings pages with unsaved edits (Save button) and the window's close question.
    let settingsSession: SettingsSession
    private let runner: ModelRunner
    private var started = false

    init() {
        let camera = CameraController()
        let runner = ModelRunner()
        self.camera = camera
        self.runner = runner
        let detection = DetectionController(camera: camera, runner: runner)
        let sound = SoundController(camera: camera)
        let library = LibraryController(camera: camera, detection: detection) { [weak sound] id in
            sound?.library.name(of: id) ?? id
        }
        detection.onTrigger = { [weak sound, weak camera] e in
            let decision = sound?.trigger(e) ?? .noSound // sound first
            if decision.plays { camera?.triggerSecuritySpyRecording(e) }
            return decision
        }
        detection.onSnapshot = { [weak library] e, frame in library?.capture(e, frame: frame) }
        self.detection = detection
        self.sound = sound
        self.library = library
        let loginItem = LoginItemController()
        self.loginItem = loginItem
        settingsSession = SettingsSession(loginItem: loginItem, camera: camera, detection: detection, sound: sound,
                                          library: library)
    }

    func start() async {
        guard !started else { return }
        started = true
        #if DEBUG
        if ProcessInfo.processInfo.environment["NOTIFYMOTION_DEBUG_HANGS"] == "1" { HangMonitor.shared.start() }
        #endif
        Log.app.notice("NotifyMotion starting, version \(Bundle.main.appVersion, privacy: .public)")
        Log.capture.notice("\(FFmpegInfo.describe(), privacy: .public)")
        sound.start()
        library.start()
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
    /// The app is running as the host of the unit tests (xcodebuild test): it must not connect with the
    /// owner's saved SecuritySpy URL (it reads the real settings.json) or touch the old Keychain item.
    static let isUnitTestHost = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    var appVersion: String {
        let short = infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}

extension AppModel {
    /// Another Settings page (asks about unsaved edits on this one first).
    func goToSettings(_ pane: SettingsPane) {
        guard pane != settingsPane else { return }
        settingsSession.confirmLeaving(settingsPane) { [weak self] in self?.settingsPane = pane }
    }
}
