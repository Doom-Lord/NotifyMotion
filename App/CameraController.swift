// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation

/// Owns the one camera stream and the persisted camera settings (the SecuritySpy URL with its token).
/// The app connects only through SecuritySpy's re-stream (owner request 2026-11-30): one connection to
/// each camera, SecuritySpy's own.
/// Main-actor UI state only; capture and decode run on the sources' own threads.
@MainActor
@Observable
final class CameraController {
    private(set) var settings: AppSettings
    private(set) var state: SourceState = .idle
    private(set) var sourceName = "none"
    /// The name the user gave the camera (Settings → Camera), else the address.
    var displayName: String {
        #if DEBUG
        if let clip { return "Clip: \(clip.displayName)" }
        #endif
        let name = AppSettings.sanitized(cameraName: settings.cameraName)
        return name.isEmpty ? sourceName : name
    }
    private(set) var previewStats = FrameHub.Stats()

    // Login sheet (the SecuritySpy URL with its auth= token)
    var showLogin = false
    private(set) var loginError: String?

    /// The one stream: preview, detection, crops and snapshots all read it.
    let previewHub = FrameHub(name: "main")

    @ObservationIgnored private var source: RTSPSource?
    #if DEBUG
    /// Debug only: a dropped video clip playing instead of the camera (`playClip`).
    private(set) var clip: ClipSource?
    #endif
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var statsTask: Task<Void, Never>?
    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored private let saveQueue = DispatchQueue(label: "com.doomlord.NotifyMotion.settings", qos: .utility)
    /// Debug test URL only: the camera as settings.json had it. Saves write this back instead of the
    /// session's test stream, until the user picks a camera themselves (login sheet, Settings → Camera).
    @ObservationIgnored private var savedRTSP: AppSettings.RTSPSettings?
    @ObservationIgnored private let legacyKey: LegacyCameraKey
    /// False for the app as unit-test host: it must not connect with (or migrate) the owner's saved URL, and
    /// shows no login sheet.
    @ObservationIgnored private let useSavedLogin: Bool

    init(store: SettingsStore = SettingsStore(),
         legacyKey: LegacyCameraKey = Bundle.isUnitTestHost ? .none : .keychain,
         useSavedLogin: Bool = !Bundle.isUnitTestHost) {
        self.store = store
        self.legacyKey = legacyKey
        self.useSavedLogin = useSavedLogin
        self.settings = store.load()
    }

    // MARK: - Lifecycle

    #if DEBUG
    /// NOTIFYMOTION_DEBUG_RTSP_URL: this session uses the test stream, settings.json keeps the real camera.
    @discardableResult
    func useDebugStream(_ url: String) -> Bool {
        guard let (clean, embedded) = try? RTSPURL.sanitizeSecuritySpy(url) else {
            Log.capture.error("NOTIFYMOTION_DEBUG_RTSP_URL is not a SecuritySpy URL (cameraNum=): ignored")
            return false
        }
        if savedRTSP == nil { savedRTSP = settings.rtsp }
        updateSettings { $0.rtsp.url = clean; $0.rtsp.key = embedded }
        return true
    }

    /// A video file dropped on the main window plays instead of the camera, looping, through the same
    /// chain (preview, detection, alarm, snapshots). Settings are untouched; `retry()` goes back to the camera.
    func playClip(_ url: URL) {
        stopSources()
        let gen = generation
        let c = ClipSource(url: url, hub: previewHub)
        clip = c
        sourceName = c.displayName
        Log.capture.notice("source: clip \(c.displayName, privacy: .public)")
        c.start { [weak self] state in
            Task { @MainActor in self?.mainStateChanged(state, generation: gen) }
        }
    }
    #endif

    /// Connects at once with the saved URL; the login sheet asks only when there is no token (or SecuritySpy
    /// rejects it, `mainStateChanged`).
    func startAtLaunch() {
        startStatsLoop()
        #if DEBUG
        // Debug builds only (compiled out of Release): connect straight to a test stream, e.g.
        // NOTIFYMOTION_DEBUG_RTSP_URL='rtsp://127.0.0.1:8554/stream?cameraNum=0&auth=TESTKEY123'
        let env = ProcessInfo.processInfo.environment
        if let url = env["NOTIFYMOTION_DEBUG_RTSP_URL"], useDebugStream(url) {
            startRTSP()
            return
        }
        #endif
        // The app as unit-test host: no connection and no login sheet (its focus-ring animation allocates in
        // the middle of SteadyStateTests' process-wide count).
        guard useSavedLogin else { return }
        if settings.rtsp.legacyRememberLogin {
            Task {
                if await migrateRememberedKey() { startRTSP() } else { showLogin = true }
            }
        } else if settings.rtsp.key != nil {
            startRTSP()
        } else {
            showLogin = true
        }
    }

    /// One-time move (2026-11-30) of a key an older build remembered in the Keychain into settings.json.
    /// Runs only while the file still says `rememberLogin: true`; that flag is gone after the first save, so
    /// the Keychain is read at most once. The item is deleted after the settings are saved. True = a key.
    func migrateRememberedKey() async -> Bool {
        guard settings.rtsp.legacyRememberLogin else { return settings.rtsp.key != nil }
        let legacy = legacyKey
        let item = await Task.detached(priority: .userInitiated) { legacy.read() }.value
        let key = item.flatMap(LegacyCameraKey.decode)
        updateSettings {
            $0.rtsp.legacyRememberLogin = false
            if $0.rtsp.key == nil { $0.rtsp.key = key }
        }
        saveQueue.async { legacy.delete() }   // after the save above (same serial queue)
        if key != nil {
            Log.capture.notice("remembered key moved from the Keychain into settings: \(RTSPURL.redacted(self.settings.rtsp.url, self.settings.rtsp.key), privacy: .public)")
        } else if item != nil {
            Log.capture.notice("remembered camera login is not a SecuritySpy key: deleted from the Keychain")
        } else {
            Log.capture.notice("no remembered key in the Keychain")
        }
        return settings.rtsp.key != nil
    }

    /// Login sheet "Connect": the SecuritySpy URL Generator link with its `auth=<token>`.
    func login(url: String) {
        do {
            let (clean, embedded) = try RTSPURL.sanitizeSecuritySpy(url)
            guard let key = resolvedKey(embedded) else {
                loginError = "This URL has no auth= token. In SecuritySpy's URL Generator choose an authentication type (resource token or API key) and copy the whole Result."
                return
            }
            savedRTSP = nil   // the user picked this camera: keep it
            updateSettings { $0.rtsp.url = clean; $0.rtsp.key = key }
            loginError = nil
            showLogin = false
            startRTSP()
        } catch {
            loginError = error.localizedDescription
        }
    }

    func showLoginSheet() {
        loginError = nil
        showLogin = true
    }

    func retry() {
        settings.rtsp.key == nil ? showLoginSheet() : startRTSP()
    }

    /// Settings → Camera: a new SecuritySpy URL. Reconnects when there is a token.
    func applyStreamURL(_ url: String) throws {
        let (clean, embedded) = try RTSPURL.sanitizeSecuritySpy(url)
        let key = resolvedKey(embedded)
        savedRTSP = nil   // the user picked this URL: keep it
        updateSettings { $0.rtsp.url = clean; $0.rtsp.key = key }
        if key != nil { startRTSP() }
    }

    /// A pasted `auth=<token>` replaces the current one; `auth=***` (the redacted URL typed back) or no
    /// `auth=` keeps it.
    private func resolvedKey(_ embedded: RTSPCredentials?) -> RTSPCredentials? {
        guard let embedded, embedded.password != RTSPURL.hiddenKey else { return settings.rtsp.key }
        return embedded
    }

    // MARK: - Sources

    private func startRTSP() {
        stopSources()
        let gen = generation
        let options = RTSPSource.Options(url: settings.rtsp.url, credentials: settings.rtsp.key, role: "main")
        let rtsp = RTSPSource(options: options, hub: previewHub)
        source = rtsp
        sourceName = rtsp.displayName
        Log.capture.notice("source: SecuritySpy \(RTSPURL.redacted(options.url, options.credentials), privacy: .public)")
        rtsp.start { [weak self] state in
            Task { @MainActor in self?.mainStateChanged(state, generation: gen) }
        }
    }

    /// Stops the camera (also used by tests).
    func stopSources() {
        generation += 1
        source?.stop()
        source = nil
        #if DEBUG
        clip?.stop()
        clip = nil
        #endif
        previewHub.reset()
        state = .idle
    }

    private func mainStateChanged(_ newState: SourceState, generation gen: Int) {
        guard gen == generation else { return } // late callback from a source we already replaced
        state = newState
        if case .failed(.authenticationFailed) = newState {
            loginError = "SecuritySpy rejected the URL's token. Make a new link in SecuritySpy → Window → URL Generator (the account needs Live permission) and paste it here."
            showLogin = true
        }
    }

    // MARK: - SecuritySpy recording trigger

    @ObservationIgnored private let securitySpyTrigger = SecuritySpyTrigger()

    /// Settings → Alarm → General "Also trigger SecuritySpy recording": after a trigger's sound started
    /// (never before it), one `++triggermd` for the stream's camera, off the main actor. Not while a debug
    /// clip plays (the real camera would record a clip's people).
    func triggerSecuritySpyRecording(_ e: TriggerEvent) {
        guard settings.sound.triggerSecuritySpy, useSavedLogin else { return }
        #if DEBUG
        guard clip == nil else { return }
        #endif
        guard let url = SecuritySpyTrigger.url(streamURL: settings.rtsp.url, key: settings.rtsp.key) else {
            Log.capture.error("SecuritySpy recording trigger: the camera URL has no token or cameraNum")
            return
        }
        let trigger = securitySpyTrigger
        let label = e.zoneName
        Task.detached(priority: .utility) { await trigger.send(url, label: label) }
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
        if let savedRTSP { snapshot.rtsp = savedRTSP }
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
                if preview != self.previewStats { self.previewStats = preview }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    // MARK: - System Settings links

    static let localNetworkSettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!
}
