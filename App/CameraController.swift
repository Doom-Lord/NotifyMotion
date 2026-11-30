// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation

/// Owns the one camera stream, the persisted camera settings and the in-memory SecuritySpy API key.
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
        let name = AppSettings.sanitized(cameraName: settings.cameraName)
        return name.isEmpty ? sourceName : name
    }
    private(set) var previewStats = FrameHub.Stats()

    // Login sheet (SecuritySpy URL + API key)
    var showLogin = false
    private(set) var loginError: String?

    /// The one stream: preview, detection, crops and snapshots all read it.
    let previewHub = FrameHub(name: "main")

    @ObservationIgnored private var credentials: RTSPCredentials?
    @ObservationIgnored private var source: RTSPSource?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var statsTask: Task<Void, Never>?
    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored private let saveQueue = DispatchQueue(label: "com.doomlord.NotifyMotion.settings", qos: .utility)
    /// Debug test URL only: the camera as settings.json had it. Saves write this back instead of the
    /// session's test stream, until the user picks a camera themselves (login sheet, Settings → Camera).
    @ObservationIgnored private var savedURL: String?
    @ObservationIgnored private let logins: PasswordStore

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
        guard let (clean, embedded) = try? RTSPURL.sanitizeSecuritySpy(url) else {
            Log.capture.error("NOTIFYMOTION_DEBUG_RTSP_URL is not a SecuritySpy URL (cameraNum=): ignored")
            return false
        }
        credentials = embedded
        if savedURL == nil { savedURL = settings.rtsp.url }
        updateSettings { $0.rtsp.url = clean }
        return true
    }
    #endif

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
            savedURL = nil   // the user picked this camera: keep it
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

    func showLoginSheet() {
        loginError = nil
        showLogin = true
    }

    func retry() {
        credentials == nil ? showLoginSheet() : startRTSP()
    }

    /// Settings → Camera: a new SecuritySpy re-stream URL. Reconnects when there is a key.
    func applyStreamURL(_ url: String) throws {
        let (clean, embedded) = try RTSPURL.sanitizeSecuritySpy(url)
        // A pasted `auth=<key>` replaces the session key (the key is for that server).
        if let embedded { credentials = embedded }
        savedURL = nil   // the user picked this URL: keep it
        updateSettings { $0.rtsp.url = clean }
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

    /// Stops the camera (also used by tests).
    func stopSources() {
        generation += 1
        source?.stop()
        source = nil
        previewHub.reset()
        state = .idle
    }

    private func mainStateChanged(_ newState: SourceState, generation gen: Int) {
        guard gen == generation else { return } // late callback from a source we already replaced
        state = newState
        if case .failed(.authenticationFailed) = newState {
            loginError = "SecuritySpy rejected the API key. Check it in SecuritySpy → Settings → Web → Accounts (the account needs Live permission)."
            showLogin = true
        }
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
        if let savedURL { snapshot.rtsp.url = savedURL }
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
