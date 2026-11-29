// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation

/// Main-actor face of the Tapo hub siren: status for the UI, ring on trigger, stop with Stop/Disarm/Mute.
/// Hub commands run one at a time on `TapoHubClient` (an actor), never on the main thread.
@MainActor
@Observable
final class TapoController {
    enum Status: Equatable {
        case off
        case notSetUp
        case needsPassword
        case connecting
        case ready
        case error(String)

        var text: String {
            switch self {
            case .off: "Off"
            case .notSetUp: "Not set up"
            case .needsPassword: "Needs the Tapo password"
            case .connecting: "Connecting…"
            case .ready: "Ready"
            case .error(let m): m
            }
        }
    }

    private(set) var status: Status = .off
    private(set) var info: TapoProtocol.HubInfo?
    /// When the siren we rang stops by itself.
    private(set) var ringingUntil: Date?
    /// The password is in memory for this session (typed, or read from the Keychain).
    var hasPassword: Bool { password != nil }
    var isRinging: Bool { ringingUntil.map { $0 > Date() } ?? false }

    @ObservationIgnored private let camera: CameraController
    @ObservationIgnored private let store: PasswordStore
    @ObservationIgnored private var password: String?
    @ObservationIgnored private var client: TapoHubClient?
    @ObservationIgnored private var tail: Task<Void, Never>?
    @ObservationIgnored private var ringTimer: Task<Void, Never>?

    init(camera: CameraController, store: PasswordStore = KeychainPasswordStore()) {
        self.camera = camera
        self.store = store
    }

    var settings: TapoSettings { camera.settings.tapo }
    var isActive: Bool { settings.enabled && settings.isConfigured && password != nil }

    /// At launch: read the remembered password (off the main actor) and log in to show the hub's status.
    func start() {
        refreshStatus()
        let s = settings
        guard s.enabled, s.isConfigured, s.rememberPassword, password == nil else { return }
        let store = store
        Task {
            let saved = await Task.detached(priority: .utility) { store.password(account: s.email) }.value
            guard let saved, self.password == nil, self.settings.email == s.email else {
                self.refreshStatus()
                return
            }
            self.password = saved
            self.reconnect()
        }
    }

    // MARK: - Alarm

    /// A zone fired and its sound plays (SoundController, armed and not muted).
    func ring(reason: String) {
        guard isActive else { return }
        let s = settings
        Log.hub.notice("ring the Tapo hub (\(reason, privacy: .public)) for \(s.durationSeconds, privacy: .public) s, volume \(s.volume, privacy: .public)")
        markRinging(seconds: s.durationSeconds)
        run { client in
            try await client.ring(duration: s.durationSeconds, volume: s.volume, sound: s.sound)
        } failed: { [weak self] in self?.markRinging(seconds: 0) }
    }

    /// Stop Sound, Disarm, Mute: stops the siren if we rang it.
    func stop() {
        guard isRinging, client != nil else { return }
        Log.hub.notice("stop the Tapo hub siren")
        markRinging(seconds: 0)
        run { client in try await client.stop() }
    }

    /// "Test Hub Alarm": rings for a few seconds with the current settings (armed or not).
    func test(seconds: Int = 5) {
        guard settings.isConfigured else { status = .error(TapoError.notSetUp.localizedDescription); return }
        guard password != nil else { status = .needsPassword; return }
        let s = settings
        markRinging(seconds: seconds)
        run { client in
            try await client.ring(duration: seconds, volume: s.volume, sound: s.sound)
        } failed: { [weak self] in self?.markRinging(seconds: 0) }
    }

    // MARK: - Setup

    /// Settings → Tapo Hub → Connect: log in with these details; on success keep them (and the password,
    /// in the Keychain when `remember`). Returns the error text, nil on success.
    func connect(host: String, email: String, password newPassword: String, remember: Bool) async -> String? {
        let host = TapoHubClient.normalizedHost(host)
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let pw = newPassword.isEmpty && email == settings.email && host == settings.host ? (password ?? "") : newPassword
        guard !host.isEmpty, !email.isEmpty else { return TapoError.notSetUp.localizedDescription }
        guard !pw.isEmpty else { return TapoError.noPassword.localizedDescription }
        status = .connecting
        let candidate = TapoHubClient(login: .init(host: host, email: email, password: pw))
        do {
            let found = try await candidate.info()
            let oldEmail = settings.email
            camera.updateSettings {
                $0.tapo.host = host
                $0.tapo.email = email
                $0.tapo.rememberPassword = remember
                $0.tapo.enabled = true
                if !found.sounds.isEmpty, !$0.tapo.sound.isEmpty, !found.sounds.contains($0.tapo.sound) { $0.tapo.sound = "" }
            }
            await closeClient()
            client = candidate
            password = pw
            info = found
            status = .ready
            Log.hub.notice("Tapo hub at \(host, privacy: .public): \(found.model, privacy: .public), \(found.sounds.count, privacy: .public) siren sounds")
            let store = store
            await Task.detached(priority: .utility) {
                if oldEmail != email, !oldEmail.isEmpty { store.delete(account: oldEmail) }
                if remember { try? store.save(pw, account: email) } else { store.delete(account: email) }
            }.value
            return nil
        } catch {
            await candidate.close()
            let text = error.localizedDescription
            Log.hub.error("Tapo hub at \(host, privacy: .public): \(text, privacy: .public)")
            refreshStatus()
            if status == .ready || status == .needsPassword || status == .notSetUp || status == .off { status = .error(text) }
            return text
        }
    }

    func setEnabled(_ on: Bool) {
        camera.updateSettings { $0.tapo.enabled = on }
        if !on { stop() }
        refreshStatus()
        if on, client == nil, password != nil { reconnect() }
    }

    func update(_ change: (inout TapoSettings) -> Void) {
        camera.updateSettings { change(&$0.tapo); $0.tapo = $0.tapo.sanitized() }
    }

    /// Forget the hub: settings, the password in memory and in the Keychain.
    func forget() {
        let email = settings.email
        stop()
        camera.updateSettings { $0.tapo = TapoSettings() }
        password = nil
        info = nil
        let old = client
        client = nil
        Task { await old?.close() }
        let store = store
        if !email.isEmpty { Task.detached(priority: .utility) { store.delete(account: email) } }
        refreshStatus()
    }

    // MARK: - Internals

    private func reconnect() {
        guard isActive else { refreshStatus(); return }
        status = .connecting
        run { client in
            let found = try await client.info()
            await MainActor.run { self.info = found }
        }
    }

    /// Runs `op` after the previous hub command (one at a time), creating the client when needed.
    private func run(_ op: @escaping @Sendable (TapoHubClient) async throws -> Void, failed: (@MainActor () -> Void)? = nil) {
        guard let pw = password, settings.isConfigured else { return }
        let s = settings
        if client == nil || client?.login != .init(host: s.host, email: s.email, password: pw) {
            let old = client
            Task { await old?.close() }
            client = TapoHubClient(login: .init(host: s.host, email: s.email, password: pw))
        }
        guard let client else { return }
        let previous = tail
        tail = Task {
            await previous?.value
            do {
                try await op(client)
                if case .error = self.status { self.status = .ready } else if self.status == .connecting { self.status = .ready }
            } catch {
                let text = error.localizedDescription
                Log.hub.error("Tapo hub: \(text, privacy: .public)")
                self.status = .error(text)
                failed?()
            }
        }
    }

    private func closeClient() async {
        let old = client
        client = nil
        await old?.close()
    }

    private func markRinging(seconds: Int) {
        ringTimer?.cancel()
        guard seconds > 0 else { ringingUntil = nil; return }
        ringingUntil = Date().addingTimeInterval(TimeInterval(seconds))
        ringTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.ringingUntil = nil
        }
    }

    private func refreshStatus() {
        let s = settings
        if !s.enabled { status = .off }
        else if !s.isConfigured { status = .notSetUp }
        else if password == nil { status = .needsPassword }
        else if case .error = status {} else if status != .connecting { status = .ready }
    }
}
