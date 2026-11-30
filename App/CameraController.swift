// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import Observation

/// Owns the active camera source(s), the persisted camera settings and the in-memory SecuritySpy API key.
/// The app connects only through SecuritySpy's re-stream (owner request 2026-11-30): one connection to
/// each camera, SecuritySpy's own.
/// Main-actor UI state only; capture and decode run on the sources' own threads.
@MainActor
@Observable
final class CameraController {
    /// What the detect pipeline (Phase 2) reads from.
    enum DetectStream: Equatable {
        /// Detection uses the preview stream (no detect stream URL set).
        case sameAsPreview
        case probing
        /// The detect stream URL (Settings → Camera) answered and runs.
        case separate(url: String, width: Int, height: Int)
        case notFound(String)
    }

    private(set) var settings: AppSettings
    private(set) var state: SourceState = .idle
    private(set) var sourceName = "none"
    /// The name the user gave the camera (Settings → Camera), else the address.
    var displayName: String {
        let name = AppSettings.sanitized(cameraName: settings.cameraName)
        return name.isEmpty ? sourceName : name
    }
    private(set) var previewStats = FrameHub.Stats()
    private(set) var detectStats = FrameHub.Stats()
    private(set) var detectStream: DetectStream = .sameAsPreview

    // Login sheet (SecuritySpy URL + API key)
    var showLogin = false
    private(set) var loginError: String?

    /// Main stream; remembers ~0.4 s of frames for snapshots (nearest in time to the detect frame).
    let previewHub = FrameHub(name: "preview", history: .snapshots)
    private let subHub = FrameHub(name: "detect")
    /// Frames for detection: the detect stream when it runs, otherwise the preview stream.
    var detectHub: FrameHub { detectSource != nil ? subHub : previewHub }
    /// Called whenever `detectHub` switches between the preview and the detect-stream hub.
    @ObservationIgnored var onDetectHubChange: ((FrameHub) -> Void)?

    @ObservationIgnored private var credentials: RTSPCredentials?
    @ObservationIgnored private var source: RTSPSource?
    @ObservationIgnored private var detectSource: RTSPSource?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var probeTask: Task<Void, Never>?
    @ObservationIgnored private var statsTask: Task<Void, Never>?
    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored private let saveQueue = DispatchQueue(label: "com.doomlord.NotifyMotion.settings", qos: .utility)
    /// Debug test URL only: the camera as settings.json had it. Saves write this back instead of the
    /// session's test stream, until the user picks a camera themselves (login sheet, Settings → Camera).
    @ObservationIgnored private var savedCamera: SavedCamera?

    struct SavedCamera: Equatable {
        var url: String
        var detectStreamURL: String?
    }
    @ObservationIgnored private let logins: PasswordStore

    init(store: SettingsStore = SettingsStore(), logins: PasswordStore = KeychainPasswordStore.camera) {
        self.store = store
        self.logins = logins
        self.settings = store.load()
    }

    // MARK: - Lifecycle

    #if DEBUG
    /// NOTIFYMOTION_DEBUG_RTSP_URL (+ optional NOTIFYMOTION_DEBUG_DETECT_URL): this session uses the test
    /// stream, settings.json keeps the real camera.
    @discardableResult
    func useDebugStream(_ url: String, detect: String? = nil) -> Bool {
        guard let (clean, embedded) = try? RTSPURL.sanitizeSecuritySpy(url) else {
            Log.capture.error("NOTIFYMOTION_DEBUG_RTSP_URL is not a SecuritySpy URL (cameraNum=): ignored")
            return false
        }
        credentials = embedded
        if savedCamera == nil {
            savedCamera = SavedCamera(url: settings.rtsp.url, detectStreamURL: settings.rtsp.detectStreamURL)
        }
        let cleanDetect = detect.flatMap { try? RTSPURL.sanitizeSecuritySpy($0).url }
        updateSettings { $0.rtsp.url = clean; $0.rtsp.detectStreamURL = cleanDetect }
        return true
    }
    #endif

    func startAtLaunch() {
        startStatsLoop()
        #if DEBUG
        // Debug builds only (compiled out of Release): connect straight to a test stream, e.g.
        // NOTIFYMOTION_DEBUG_RTSP_URL='rtsp://127.0.0.1:8554/stream?cameraNum=0&auth=TESTKEY123'
        let env = ProcessInfo.processInfo.environment
        if let url = env["NOTIFYMOTION_DEBUG_RTSP_URL"], useDebugStream(url, detect: env["NOTIFYMOTION_DEBUG_DETECT_URL"]) {
            startRTSP()
            return
        }
        #endif
        if !settings.onboardingCompleted {
            // first run: the Getting Started guide offers the camera choices
        } else if settings.rtsp.rememberLogin && !Bundle.isUnitTestHost {
            // "Remember" was ticked: read the Keychain (off the main actor), else ask
            Task {
                if await loadRememberedLogin() { startRTSP() } else { showLogin = true }
            }
        } else {
            showLogin = true // login not remembered: ask every launch
        }
    }

    /// Reads the remembered API key from the Keychain into memory. False = none (or it can't be read).
    /// An item from before SecuritySpy-only (a camera's own username + password) is deleted.
    func loadRememberedLogin() async -> Bool {
        guard settings.rtsp.rememberLogin else { return false }
        let logins = logins
        let item = await Task.detached(priority: .userInitiated) { logins.password(account: CameraLoginItem.account) }.value
        guard let c = item.flatMap(CameraLoginItem.decode), c.kind == .urlKey else {
            if item != nil {
                Log.capture.notice("remembered camera login is not a SecuritySpy API key: deleted")
                updateSettings { $0.rtsp.rememberLogin = false }
                saveRememberedLogin(nil)
            } else {
                Log.capture.notice("no remembered API key in the Keychain")
            }
            return false
        }
        credentials = c
        Log.capture.notice("SecuritySpy API key read from the Keychain")
        return true
    }

    /// Login sheet "Connect": SecuritySpy re-stream URL + API key (a key left in the pasted URL counts too).
    /// `remember` = keep the key in the Keychain for the next launch.
    func login(url: String, apiKey: String, remember: Bool = false) {
        do {
            let (clean, embedded) = try RTSPURL.sanitizeSecuritySpy(url)
            let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let newCredentials = key.isEmpty ? embedded : RTSPCredentials(username: "", password: key, kind: .urlKey) else {
                loginError = "Enter the API key. In SecuritySpy's URL Generator choose Authentication type: API key."
                return
            }
            credentials = newCredentials
            savedCamera = nil   // the user picked this camera: keep it
            updateSettings { $0.rtsp.url = clean; $0.rtsp.rememberLogin = remember }
            saveRememberedLogin(remember ? newCredentials : nil)
            loginError = nil
            showLogin = false
            startRTSP()
        } catch {
            loginError = error.localizedDescription
        }
    }

    /// Settings → Camera "Forget Saved Key": deletes the Keychain item; the current session keeps running.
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
                    Log.capture.error("saving the API key in the Keychain failed: \(error.localizedDescription, privacy: .public)")
                }
            } else {
                logins.delete(account: CameraLoginItem.account)
            }
        }
        if c == nil { Log.capture.notice("API key not remembered") } else { Log.capture.notice("API key saved in the Keychain") }
    }

    func clearLoginError() { loginError = nil }

    func showLoginSheet() {
        loginError = nil
        showLogin = true
    }

    func retry() {
        credentials == nil ? showLoginSheet() : startRTSP()
    }

    /// Settings → Camera: new main/detect URLs (both SecuritySpy re-streams; detect may be empty). Reconnects
    /// when there is a key.
    func applyStreamURLs(main: String, detect: String) throws {
        let (clean, embedded) = try RTSPURL.sanitizeSecuritySpy(main)
        let trimmedDetect = detect.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDetect = trimmedDetect.isEmpty ? nil : try RTSPURL.sanitizeSecuritySpy(trimmedDetect).url
        // A pasted `auth=<key>` replaces the session key (the key is for that server).
        if let embedded { credentials = embedded }
        savedCamera = nil   // the user picked these URLs: keep them
        updateSettings { $0.rtsp.url = clean; $0.rtsp.detectStreamURL = cleanDetect }
        if credentials != nil { startRTSP() }
    }

    // MARK: - Sources

    private func startRTSP() {
        stopSources()
        let gen = generation
        let options = RTSPSource.Options(url: settings.rtsp.url, credentials: credentials, role: "main")
        let rtsp = RTSPSource(options: options, hub: previewHub)
        source = rtsp
        sourceName = rtsp.displayName
        Log.capture.notice("source: SecuritySpy \(RTSPURL.redacted(options.url, options.credentials), privacy: .public)")
        rtsp.start { [weak self] state in
            Task { @MainActor in self?.mainStateChanged(state, generation: gen) }
        }
    }

    /// Stops the camera and the detect stream (also used by tests).
    func stopSources() {
        generation += 1
        stopDetectSource()
        source?.stop()
        source = nil
        previewHub.reset()
        state = .idle
        detectStream = .sameAsPreview
    }

    private func mainStateChanged(_ newState: SourceState, generation gen: Int) {
        guard gen == generation else { return } // late callback from a source we already replaced
        let wasLive = state.isLive
        state = newState
        switch newState {
        case .live:
            if !wasLive, detectSource == nil, probeTask == nil { configureDetectStream() }
        case .failed(.authenticationFailed):
            loginError = "SecuritySpy rejected the API key. Check it in SecuritySpy → Settings → Web → Accounts (the account needs Live permission)."
            stopDetectSource()
            showLogin = true
        case .reconnecting, .failed:
            break
        case .idle, .connecting:
            break
        }
    }

    // MARK: - Detect stream (PRD §2.1, a second SecuritySpy URL)

    /// The detect stream is a second SecuritySpy URL the user set (e.g. the same camera at a smaller
    /// width); without one, detection runs on the main stream.
    private func configureDetectStream() {
        stopDetectSource()
        let gen = generation
        guard let url = settings.rtsp.detectStreamURL else {
            detectStream = .sameAsPreview
            return
        }
        detectStream = .probing
        probeTask = Task { [weak self] in await self?.probeAndStart(url: url, generation: gen) }
    }

    private func probeAndStart(url: String, generation gen: Int) async {
        let credentials = self.credentials
        Log.capture.notice("probing detect stream \(RTSPURL.redacted(url), privacy: .public) (5 s timeout)")
        let result = await RTSPSource.probe(url: url, credentials: credentials, timeout: 5)
        guard gen == generation, !Task.isCancelled else { return }
        probeTask = nil
        switch result {
        case .success(let info):
            Log.capture.notice("detect stream found: \(info.width, privacy: .public)x\(info.height, privacy: .public)")
            startDetectSource(url: url, width: info.width, height: info.height)
        case .failure(let failure):
            Log.capture.notice("no detect stream, using main for detection: \(String(describing: failure), privacy: .public)")
            detectStream = .notFound("Detect stream URL did not answer")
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
                    // Detection falls back to the main stream if the detect stream gives up.
                    self.stopDetectSource()
                    self.detectStream = .notFound("Detect stream stopped")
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
        settings = s
        let store = self.store
        var snapshot = s
        if let saved = savedCamera {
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

    func openSystemSettings(_ url: URL) {
        NSWorkspace.shared.open(url)
    }
}
