import Combine
import SwiftUI
import TernKit
import TernTerminal

struct HostKeyPrompt: Identifiable {
    let id = UUID()
    let challenge: HostKeyChallenge
    let verdict: KnownHostsDatabase.Verdict
    let resolve: (Bool) -> Void
}

struct PasswordPrompt: Identifiable {
    let id = UUID()
    let host: HostProfile
    let attempt: Int
    let resolve: (_ password: String?, _ save: Bool) -> Void
}

/// App-wide state: synced hosts and known hosts, keys, open sessions, and pending prompts.
@MainActor
final class AppModel: ObservableObject {
    static let defaultFontSize: CGFloat = 13

    // Synced through iCloud key-value storage.
    let hosts = SyncedValue<[HostProfile]>(key: "hosts.v1", default: [])
    let knownHosts = SyncedValue<KnownHostsDatabase>(key: "knownhosts.v1", default: KnownHostsDatabase())

    // Private keys: iCloud Keychain.
    @Published private(set) var keys: [StoredKey] = []

    @Published private(set) var sessions: [TerminalSession] = []
    @Published var activeSessionID: UUID? { didSet { updateForeground() } }

    @Published var hostKeyPrompts: [HostKeyPrompt] = []
    @Published var passwordPrompts: [PasswordPrompt] = []
    @Published var errorMessage: String?

    @Published var showHostPicker = false
    @Published var editingHost: HostProfile?

    @Published var themeID: String {
        didSet { UserDefaults.standard.set(themeID, forKey: "themeID"); restyleSessions() }
    }
    @Published var fontSize: CGFloat {
        didSet {
            let clamped = min(max(fontSize, 8), 32)
            if clamped != fontSize { fontSize = clamped } // re-assigning inside didSet doesn't recurse
            UserDefaults.standard.set(Double(fontSize), forKey: "fontSize")
            sessions.forEach { $0.apply(fontSize: fontSize) }
        }
    }

    private var cancellables: Set<AnyCancellable> = []
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    init() {
        themeID = UserDefaults.standard.string(forKey: "themeID") ?? TerminalTheme.ternDark.id
        let stored = UserDefaults.standard.double(forKey: "fontSize")
        fontSize = stored > 0 ? CGFloat(stored) : Self.defaultFontSize
        // Re-publish changes from the synced stores so views refresh.
        hosts.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
        knownHosts.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
        reloadKeys()
    }

    var activeSession: TerminalSession? { sessions.first { $0.id == activeSessionID } }
    var theme: TerminalTheme { .named(themeID) }

    func theme(for host: HostProfile) -> TerminalTheme { .named(host.themeID ?? themeID) }

    // MARK: Hosts

    func save(_ host: HostProfile) {
        if let i = hosts.value.firstIndex(where: { $0.id == host.id }) {
            hosts.value[i] = host
        } else {
            hosts.value.append(host)
        }
    }

    func delete(_ host: HostProfile) {
        hosts.value.removeAll { $0.id == host.id }
        PasswordVault.set(nil, for: host.id)
    }

    var sortedHosts: [HostProfile] {
        hosts.value.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    // MARK: Keys

    func reloadKeys() {
        do { keys = try KeychainKeyStore.all() } catch { errorMessage = error.localizedDescription }
    }

    @discardableResult
    func addKey(_ pair: SSHKeyPair, name: String) -> StoredKey? {
        do {
            let stored = try KeychainKeyStore.save(pair, name: name)
            reloadKeys()
            return stored
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func deleteKey(_ key: StoredKey) {
        do { try KeychainKeyStore.delete(key.id) } catch { errorMessage = error.localizedDescription }
        reloadKeys()
    }

    func renameKey(_ key: StoredKey, to name: String) {
        do { try KeychainKeyStore.rename(key, to: name) } catch { errorMessage = error.localizedDescription }
        reloadKeys()
    }

    // MARK: Sessions

    func open(_ host: HostProfile) {
        var updated = host
        updated.lastConnected = Date()
        save(updated)

        let session = TerminalSession(host: host, theme: theme(for: host), fontSize: fontSize) { [unowned self] in
            try self.makeShell(for: host)
        }
        sessions.append(session)
        activeSessionID = session.id
        session.connect()
    }

    func duplicate(_ session: TerminalSession) { open(session.host) }

    func close(_ session: TerminalSession) {
        session.disconnect()
        guard let index = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        sessions.remove(at: index)
        if activeSessionID == session.id {
            activeSessionID = sessions.isEmpty ? nil : sessions[min(index, sessions.count - 1)].id
        }
    }

    func closeActiveSession() {
        if let session = activeSession { close(session) }
    }

    func selectSession(at index: Int) {
        guard sessions.indices.contains(index) else { return }
        activeSessionID = sessions[index].id
    }

    func selectAdjacent(_ delta: Int) {
        guard !sessions.isEmpty else { return }
        let current = sessions.firstIndex { $0.id == activeSessionID } ?? 0
        selectSession(at: (current + delta + sessions.count) % sessions.count)
    }

    private func updateForeground() {
        for s in sessions { s.isForeground = s.id == activeSessionID }
    }

    private func restyleSessions() {
        for s in sessions { s.apply(theme: theme(for: s.host)) }
    }

    private func makeShell(for host: HostProfile) throws -> SSHShellSession {
        let key = try host.authMethod == .key
            ? host.keyID.map { try KeychainKeyStore.keyPair(for: $0).nioPrivateKey() }
            : nil
        let config = SSHConnectionConfig(host: host.hostname, port: host.port, username: host.username, privateKey: key)
        return SSHShellSession(
            config: config,
            hostKeyVerifier: { [weak self] challenge in
                guard let self else { return false }
                return await self.verifyHostKey(challenge)
            },
            passwordProvider: { [weak self] attempt in
                guard let self else { return nil }
                return await self.password(for: host, attempt: attempt)
            })
    }

    // MARK: Prompts (called from the SSH event loop via async hops)

    func verifyHostKey(_ challenge: HostKeyChallenge) async -> Bool {
        let verdict = knownHosts.value.verdict(host: challenge.host, port: challenge.port, keyLine: challenge.keyLine)
        if verdict == .trusted { return true }
        return await withCheckedContinuation { continuation in
            var prompt: HostKeyPrompt!
            prompt = HostKeyPrompt(challenge: challenge, verdict: verdict) { [weak self] trust in
                guard let self else { return continuation.resume(returning: false) }
                self.hostKeyPrompts.removeAll { $0.id == prompt.id }
                if trust {
                    var replacing = false
                    if case .changed = verdict { replacing = true }
                    self.knownHosts.value.trust(host: challenge.host, port: challenge.port,
                                                keyLine: challenge.keyLine, replacingExisting: replacing)
                }
                continuation.resume(returning: trust)
            }
            hostKeyPrompts.append(prompt)
        }
    }

    func password(for host: HostProfile, attempt: Int) async -> String? {
        if attempt == 1, let saved = PasswordVault.password(for: host.id) { return saved }
        return await withCheckedContinuation { continuation in
            var prompt: PasswordPrompt!
            prompt = PasswordPrompt(host: host, attempt: attempt) { [weak self] password, save in
                self?.passwordPrompts.removeAll { $0.id == prompt.id }
                if save, let password { PasswordVault.set(password, for: host.id) }
                continuation.resume(returning: password)
            }
            passwordPrompts.append(prompt)
        }
    }

    // MARK: Background

    /// iOS suspends apps shortly after they leave the screen, which drops TCP connections.
    /// Ask for the short grace period so a quick app switch doesn't kill sessions.
    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .background where !sessions.isEmpty && backgroundTask == .invalid:
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Keep SSH sessions") { [weak self] in
                self?.endBackgroundTask()
            }
        case .active:
            endBackgroundTask()
            reloadKeys() // pick up keys that arrived via iCloud Keychain
        default:
            break
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}
