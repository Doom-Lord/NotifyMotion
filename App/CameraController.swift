// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import AppKit
import Foundation
import Observation

/// Owns the active camera source(s), the persisted camera settings and the in-memory RTSP login.
/// Main-actor UI state only; capture and decode run on the sources' own threads.
@MainActor
@Observable
final class CameraController {
    /// What the detect pipeline (Phase 2) reads from.
    enum DetectStream: Equatable {
        /// Detection uses the preview stream.
        case sameAsPreview
        case probing
        /// Sub-stream found by the probe (or the manual URL) and running.
        case separate(url: String, width: Int, height: Int)
        /// Sub-stream found, but the user turned it off.
        case availableButOff(width: Int, height: Int)
        case notFound(String)
    }

    private(set) var settings: AppSettings
    private(set) var state: SourceState = .idle
    private(set) var sourceName = "none"
    /// The name the user gave the camera (Settings → Camera), else the address / webcam name.
    var displayName: String {
        let name = AppSettings.sanitized(cameraName: settings.cameraName)
        return name.isEmpty ? sourceName : name
    }
    private(set) var previewStats = FrameHub.Stats()
    private(set) var detectStats = FrameHub.Stats()
    private(set) var detectStream: DetectStream = .sameAsPreview
    private(set) var antiFlicker: AntiFlickerStatus = .unknown
    private(set) var webcams: [WebcamDevice] = []

    // Login sheet
    var showLogin = false
    private(set) var loginError: String?
    /// Username of the current session, to prefill the sheet after a failure. Memory only.
    private(set) var lastUsername = ""

    /// Main stream; remembers ~0.4 s of frames for snapshots (nearest in time to the detect frame).
    let previewHub = FrameHub(name: "preview", history: .snapshots)
    private let subHub = FrameHub(name: "detect")
    /// Frames for detection: the sub-stream when it runs, otherwise the preview stream.
    var detectHub: FrameHub { detectSource != nil ? subHub : previewHub }
    /// Called whenever `detectHub` switches between the preview and the sub-stream hub.
    @ObservationIgnored var onDetectHubChange: ((FrameHub) -> Void)?

    @ObservationIgnored private var credentials: RTSPCredentials?
    @ObservationIgnored private var source: (any VideoSource)?
    @ObservationIgnored private var detectSource: RTSPSource?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var probeTask: Task<Void, Never>?
    @ObservationIgnored private var statsTask: Task<Void, Never>?
    @ObservationIgnored private var deviceObservers: [NSObjectProtocol] = []
    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored private let saveQueue = DispatchQueue(label: "com.doomlord.NotifyMotion.settings", qos: .utility)
    /// Debug test URL only: the camera as settings.json had it. Saves write this back instead of the
    /// session's test stream, until the user picks a camera themselves (login sheet, Settings → Camera).
    @ObservationIgnored private var savedCamera: SavedCamera?

    struct SavedCamera: Equatable {
        var source: AppSettings.SourceKind
        var url: String
        var detectStreamURL: String?
    }
    @ObservationIgnored private let logins: PasswordStore
    /// The source kind changed: each source has its own zones, masks and learned boxes (DetectionController).
    @ObservationIgnored var onSourceChange: (() -> Void)?

    init(store: SettingsStore = SettingsStore(), logins: PasswordStore = KeychainPasswordStore.camera) {
        self.store = store
        self.logins = logins
        self.settings = store.load()
    }

    // MARK: - Lifecycle

    #if DEBUG
    /// NOTIFYMOTION_DEBUG_RTSP_URL: this session uses the test stream, settings.json keeps the real camera.
    @discardableResult
    func useDebugStream(_ url: String) -> Bool {
        guard let (clean, embedded) = try? RTSPURL.sanitize(url) else { return false }
        credentials = embedded
        lastUsername = embedded?.username ?? ""
        if savedCamera == nil {
            savedCamera = SavedCamera(source: settings.source, url: settings.rtsp.url, detectStreamURL: settings.rtsp.detectStreamURL)
        }
        updateSettings { $0.source = .rtsp; $0.rtsp.url = clean; $0.rtsp.detectStreamURL = nil }
        return true
    }
    #endif

    func startAtLaunch() {
        refreshWebcams()
        observeDevices()
        startStatsLoop()
        Log.capture.notice("camera source at launch: \(self.settings.source.rawValue, privacy: .public)")
        #if DEBUG
        // Debug builds only (compiled out of Release): connect straight to a test stream, e.g.
        // NOTIFYMOTION_DEBUG_RTSP_URL=rtsp://testuser:testpass@127.0.0.1:8554/Streaming/Channels/101
        if let url = ProcessInfo.processInfo.environment["NOTIFYMOTION_DEBUG_RTSP_URL"], useDebugStream(url) {
            startRTSP()
            return
        }
        #endif
        switch settings.source {
        case .rtsp where !settings.onboardingCompleted:
            break // first run: the Getting Started guide offers IP camera or webcam
        case .rtsp where settings.rtsp.rememberLogin && !Bundle.isUnitTestHost:
            // "Remember" was ticked: read the Keychain (off the main actor), else ask
            Task {
                if await loadRememberedLogin() { startRTSP() } else { showLogin = true }
            }
        case .rtsp: showLogin = true // login not remembered: ask every launch
        case .webcam: startWebcam()
        }
    }

    /// Reads the remembered camera login from the Keychain into memory. False = none (or it can't be read).
    func loadRememberedLogin() async -> Bool {
        guard settings.rtsp.rememberLogin else { return false }
        let logins = logins
        let item = await Task.detached(priority: .userInitiated) { logins.password(account: CameraLoginItem.account) }.value
        guard let c = item.flatMap(CameraLoginItem.decode) else {
            Log.capture.notice("no remembered camera login in the Keychain")
            return false
        }
        credentials = c
        lastUsername = c.username
        Log.capture.notice("camera login read from the Keychain")
        return true
    }

    /// Login sheet "Connect". `remember` = keep the login in the Keychain for the next launch.
    func login(url: String, username: String, password: String, remember: Bool = false) {
        do {
            let (clean, embedded) = try RTSPURL.sanitize(url)
            let user = username.trimmingCharacters(in: .whitespaces)
            credentials = user.isEmpty ? embedded : RTSPCredentials(username: user, password: password)
            lastUsername = credentials?.username ?? ""
            let keep = remember && credentials != nil
            savedCamera = nil   // the user picked this camera: keep it
            updateSettings { $0.source = .rtsp; $0.rtsp.url = clean; $0.rtsp.rememberLogin = keep }
            saveRememberedLogin(keep ? credentials : nil)
            loginError = nil
            showLogin = false
            startRTSP()
        } catch {
            loginError = error.localizedDescription
        }
    }

    /// Settings → Camera "Forget Saved Login": deletes the Keychain item; the current session keeps running.
    func forgetRememberedLogin() {
        updateSettings { $0.rtsp.rememberLogin = false }
        saveRememberedLogin(nil)
    }

    /// nil = delete the item. Off the main actor (Keychain calls can block).
    private func saveRememberedLogin(_ c: RTSPCredentials?) {
        let logins = logins
        let value = c.map(CameraLoginItem.encode)
        Task.detached(priority: .utility) {
            if let value {
                do { try logins.save(value, account: CameraLoginItem.account) } catch {
                    Log.capture.error("saving the camera login in the Keychain failed: \(error.localizedDescription, privacy: .public)")
                }
            } else {
                logins.delete(account: CameraLoginItem.account)
            }
        }
        if c == nil { Log.capture.notice("camera login not remembered") } else { Log.capture.notice("camera login saved in the Keychain") }
    }

    /// Login sheet "Use webcam instead", or the source picker.
    func useWebcam() {
        showLogin = false
        loginError = nil
        savedCamera = nil
        updateSettings { $0.source = .webcam }
        startWebcam()
    }

    func useIPCamera() {
        updateSettings { $0.source = .rtsp }
        if credentials != nil { startRTSP() } else { stopSources(); showLogin = true }
    }

    func showLoginSheet() {
        loginError = nil
        showLogin = true
    }

    func retry() {
        switch settings.source {
        case .rtsp: credentials == nil ? showLoginSheet() : startRTSP()
        case .webcam: startWebcam()
        }
    }

    func selectWebcam(_ id: String) {
        updateSettings { $0.webcam.deviceID = id }
        if settings.source == .webcam { startWebcam() }
    }

    func setPowerLineFrequency(_ f: PowerLineFrequency) {
        updateSettings { $0.webcam.powerLineFrequency = f }
        (source as? WebcamSource)?.setPowerLineFrequency(f)
    }

    func setUseSubStream(_ on: Bool) {
        updateSettings { $0.rtsp.useSubStreamForDetection = on }
        if settings.source == .rtsp, state.isLive { configureDetectStream() }
    }

    /// Settings → Camera: new main/detect URLs. Reconnects if the IP camera is active.
    func applyStreamURLs(main: String, detect: String) throws {
        let (clean, embedded) = try RTSPURL.sanitize(main)
        let trimmedDetect = detect.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDetect = trimmedDetect.isEmpty ? nil : try RTSPURL.sanitize(trimmedDetect).url
        if let embedded, credentials == nil { credentials = embedded }
        savedCamera = nil   // the user picked these URLs: keep them
        updateSettings { $0.rtsp.url = clean; $0.rtsp.detectStreamURL = cleanDetect }
        if settings.source == .rtsp, credentials != nil { startRTSP() }
    }

    // MARK: - Sources

    private func startRTSP() {
        stopSources()
        let gen = generation
        let options = RTSPSource.Options(url: settings.rtsp.url, credentials: credentials, role: "main")
        let rtsp = RTSPSource(options: options, hub: previewHub)
        source = rtsp
        sourceName = rtsp.displayName
        Log.capture.notice("source: IP camera \(RTSPURL.redacted(RTSPURL.withCredentials(options.url, options.credentials)), privacy: .public)")
        rtsp.start { [weak self] state in
            Task { @MainActor in self?.mainStateChanged(state, generation: gen) }
        }
    }

    private func startWebcam() {
        stopSources()
        refreshWebcams()
        let gen = generation
        let id = settings.webcam.deviceID ?? webcams.first?.id
        if settings.webcam.deviceID == nil, let id { updateSettings { $0.webcam.deviceID = id } }
        let cam = WebcamSource(deviceID: id, powerLine: settings.webcam.powerLineFrequency, hub: previewHub) { [weak self] status in
            Task { @MainActor in
                guard let self, self.generation == gen else { return }
                self.antiFlicker = status
            }
        }
        source = cam
        sourceName = webcams.first { $0.id == id }?.name ?? "Webcam"
        detectStream = .sameAsPreview
        cam.start { [weak self] state in
            Task { @MainActor in self?.mainStateChanged(state, generation: gen) }
        }
    }

    /// Stops the camera and the detect stream (also used by tests).
    func stopSources() {
        generation += 1
        probeTask?.cancel()
        probeTask = nil
        source?.stop()
        source = nil
        let hadDetectSource = detectSource != nil
        detectSource?.stop()
        detectSource = nil
        if hadDetectSource { onDetectHubChange?(detectHub) }
        previewHub.reset()
        subHub.reset()
        state = .idle
        antiFlicker = .unknown
        detectStream = .sameAsPreview
    }

    private func mainStateChanged(_ newState: SourceState, generation gen: Int) {
        guard gen == generation else { return } // late callback from a source we already replaced
        let wasLive = state.isLive
        state = newState
        switch newState {
        case .live:
            if !wasLive, settings.source == .rtsp, detectSource == nil, probeTask == nil { configureDetectStream() }
        case .failed(.authenticationFailed):
            loginError = "The camera rejected the username or password."
            stopDetectSource()
            showLogin = true
        case .reconnecting, .failed:
            break
        case .idle, .connecting:
            break
        }
    }

    // MARK: - Detect stream (PRD §2.1 sub-stream auto-probe)

    private func configureDetectStream() {
        stopDetectSource()
        let gen = generation
        if let manual = settings.rtsp.detectStreamURL {
            detectStream = .probing
            probeTask = Task { [weak self] in await self?.probeAndStart(url: manual, manual: true, generation: gen) }
            return
        }
        guard let sub = RTSPURL.subStream(of: settings.rtsp.url) else {
            detectStream = .sameAsPreview
            return
        }
        detectStream = .probing
        probeTask = Task { [weak self] in await self?.probeAndStart(url: sub, manual: false, generation: gen) }
    }

    private func probeAndStart(url: String, manual: Bool, generation gen: Int) async {
        let credentials = self.credentials
        Log.capture.notice("probing detect stream \(RTSPURL.redacted(url), privacy: .public) (5 s timeout)")
        let result = await RTSPSource.probe(url: url, credentials: credentials, timeout: 5)
        guard gen == generation, !Task.isCancelled else { return }
        probeTask = nil
        switch result {
        case .success(let info):
            Log.capture.notice("detect stream found: \(info.width, privacy: .public)x\(info.height, privacy: .public)")
            if manual || settings.rtsp.useSubStreamForDetection {
                startDetectSource(url: url, width: info.width, height: info.height)
            } else {
                detectStream = .availableButOff(width: info.width, height: info.height)
            }
        case .failure(let failure):
            Log.capture.notice("no detect stream, using main for detection: \(String(describing: failure), privacy: .public)")
            detectStream = .notFound(manual ? "Detect stream URL did not answer" : "No sub-stream on this camera")
        }
    }

    private func startDetectSource(url: String, width: Int, height: Int) {
        let gen = generation
        let options = RTSPSource.Options(url: url, credentials: credentials, role: "detect")
        let sub = RTSPSource(options: options, hub: subHub)
        detectSource = sub
        detectStream = .separate(url: url, width: width, height: height)
        onDetectHubChange?(detectHub)
        sub.start { [weak self] state in
            Task { @MainActor in
                guard let self, self.generation == gen else { return }
                if case .failed = state {
                    // Detection falls back to the main stream if the sub-stream gives up.
                    self.stopDetectSource()
                    self.detectStream = .notFound("Sub-stream stopped")
                }
            }
        }
    }

    private func stopDetectSource() {
        probeTask?.cancel()
        probeTask = nil
        let had = detectSource != nil
        detectSource?.stop()
        detectSource = nil
        subHub.reset()
        if case .separate = detectStream { detectStream = .sameAsPreview }
        if had { onDetectHubChange?(detectHub) }
    }

    // MARK: - Settings, devices, stats

    /// The one place settings change (also used by `DetectionController`); saves off the main thread.
    func updateSettings(_ change: (inout AppSettings) -> Void) {
        var s = settings
        change(&s)
        guard s != settings else { return }
        let sourceChanged = s.source != settings.source
        settings = s
        if sourceChanged { onSourceChange?() }
        let store = self.store
        var snapshot = s
        if let saved = savedCamera {
            snapshot.source = saved.source
            snapshot.rtsp.url = saved.url
            snapshot.rtsp.detectStreamURL = saved.detectStreamURL
        }
        // one serial queue: two quick changes must reach the file in order (detached tasks don't keep it)
        let file = snapshot
        saveQueue.async {
            do { try store.save(file) } catch {
                Log.app.error("saving settings failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func refreshWebcams() {
        webcams = WebcamDevices.list()
    }

    private func observeDevices() {
        guard deviceObservers.isEmpty else { return }
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            deviceObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshWebcams() }
            })
        }
    }

    /// Status-bar numbers at 2 Hz (CLAUDE.md: overlays/stats ≤ 10 Hz).
    private func startStatsLoop() {
        statsTask?.cancel()
        statsTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let preview = self.previewHub.stats()
                let detect = self.detectHub.stats()
                if preview != self.previewStats { self.previewStats = preview }
                if detect != self.detectStats { self.detectStats = detect }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    // MARK: - System Settings links

    static let localNetworkSettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!
    static let cameraSettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!

    func openSystemSettings(_ url: URL) {
        NSWorkspace.shared.open(url)
    }
}
