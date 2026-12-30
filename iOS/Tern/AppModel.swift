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

    // Everything that syncs lives in iCloud Keychain, which is end-to-end encrypted:
    // hosts and known hosts as one record each, private keys and saved passwords as items.
    let hosts = KeychainSyncedValue<[HostProfile]>(
        service: "uk.nettek.Tern.host", label: "Tern host", empty: [],
        toRecords: SyncRecords.records(for:), fromRecords: SyncRecords.hosts(from:),
        legacy: .init(key: "hosts.v1") { try? JSONDecoder().decode([HostProfile].self, from: $0) })
    let knownHosts = KeychainSyncedValue<KnownHostsDatabase>(
        service: "uk.nettek.Tern.knownhost", label: "Tern known host", empty: KnownHostsDatabase(),
        toRecords: SyncRecords.records(for:), fromRecords: SyncRecords.knownHosts(from:),
        legacy: .init(key: "knownhosts.v1") { try? JSONDecoder().decode(KnownHostsDatabase.self, from: $0) })

    @Published private(set) var keys: [StoredKey] = []

    @Published private(set) var sessions: [TerminalSession] = []
    /// The focused session: what the tab strip, sidebar and keyboard shortcuts act on.
    @Published var activeSessionID: UUID? { didSet { activeSessionChanged() } }

    // MARK: Split panes
    // The workspace splits into two panes when iPhone Duo is partly folded (one pane each
    // side of the fold) or when the user asks for a split (⌘D). Each pane shows one session.

    /// User-requested split on a flat display (iPad, open iPhone Duo).
    @Published var manualSplit = false
    /// Split automatically along the fold when iPhone Duo is partly folded.
    @Published var splitAtFold: Bool {
        didSet { UserDefaults.standard.set(splitAtFold, forKey: "splitAtFold") }
    }
    /// Whether the workspace is currently showing two panes (reported by the layout).
    @Published private(set) var isSplit = false
    /// Session shown in each pane while split; nil shows a host launcher in that pane.
    @Published private(set) var paneSessionIDs: [UUID?] = [nil, nil]
    @Published private(set) var focusedPane = 0

    @Published var hostKeyPrompts: [HostKeyPrompt] = []
    @Published var passwordPrompts: [PasswordPrompt] = []
    @Published var errorMessage: String?

    @Published var showHostPicker = false
    @Published var editingHost: HostProfile?
    /// Whose server files are being browsed (SFTP): an open session, or a saved host on its own.
    @Published var browsingFiles: FileBrowserTarget?

    func browseFiles(on host: HostProfile) { browsingFiles = .host(host) }
    func browseFiles(in session: TerminalSession) { browsingFiles = .session(session) }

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
    /// iCloud Keychain sends no change notifications, so look again every so often while open.
    private var syncTimer: Timer?

    init() {
        themeID = UserDefaults.standard.string(forKey: "themeID") ?? TerminalTheme.ternDark.id
        let stored = UserDefaults.standard.double(forKey: "fontSize")
        fontSize = stored > 0 ? CGFloat(stored) : Self.defaultFontSize
        splitAtFold = UserDefaults.standard.object(forKey: "splitAtFold") as? Bool ?? true
        // Re-publish changes from the synced stores so views refresh.
        hosts.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
        knownHosts.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
        reloadKeys()
        #if DEBUG
        DemoMode.seed(self)
        #endif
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
        do {
            let fresh = try KeychainKeyStore.all()
            if fresh != keys { keys = fresh }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Picks up hosts, known hosts and keys that arrived from the user's other devices.
    func refreshFromCloud() {
        hosts.reload()
        knownHosts.reload()
        reloadKeys()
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
        let id = session.id
        session.onFocus = { [weak self] in self?.sessionTookFocus(id) }
        sessions.append(session)
        activeSessionID = session.id
        session.connect()
    }

    func duplicate(_ session: TerminalSession) { open(session.host) }

    func close(_ session: TerminalSession) {
        session.disconnect()
        guard let index = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        sessions.remove(at: index)
        paneSessionIDs = paneSessionIDs.map { $0 == session.id ? nil : $0 }
        if activeSessionID == session.id {
            // Prefer a session that isn't already on screen in the other pane.
            let onScreen: Set<UUID> = isSplit ? Set(paneSessionIDs.compactMap { $0 }) : []
            let next = sessions.first { !onScreen.contains($0.id) } ?? (isSplit ? nil : sessions.last)
            if let next {
                activeSessionID = next.id
            } else {
                activeSessionID = isSplit ? paneSessionIDs[1 - focusedPane] : nil
                if isSplit, activeSessionID != nil { focusedPane = 1 - focusedPane }
            }
        }
        updateForeground()
    }

    func session(_ id: UUID?) -> TerminalSession? {
        guard let id else { return nil }
        return sessions.first { $0.id == id }
    }

    /// Which session a pane shows. With no split, the single pane shows the active session.
    func sessionID(inPane pane: Int) -> UUID? {
        isSplit ? paneSessionIDs[pane] : activeSessionID
    }

    /// Called by the workspace layout whenever the number of panes changes.
    func setSplit(_ split: Bool) {
        guard split != isSplit else { return }
        isSplit = split
        if split {
            focusedPane = 0
            let other = sessions.last { $0.id != activeSessionID }?.id
            paneSessionIDs = [activeSessionID, other]
        }
        updateForeground()
    }

    func focusPane(_ pane: Int) {
        guard isSplit else { return }
        focusedPane = pane
        if let id = paneSessionIDs[pane] { activeSessionID = id }
    }

    /// Opens a host into a specific pane (from the empty-pane launcher).
    func open(_ host: HostProfile, inPane pane: Int) {
        if isSplit { focusedPane = pane }
        open(host)
    }

    func toggleManualSplit() { manualSplit.toggle() }

    private func sessionTookFocus(_ id: UUID) {
        if isSplit, let pane = paneSessionIDs.firstIndex(of: id) { focusedPane = pane }
        if activeSessionID != id { activeSessionID = id }
    }

    private func activeSessionChanged() {
        if isSplit, let id = activeSessionID {
            if let pane = paneSessionIDs.firstIndex(of: id) {
                focusedPane = pane
            } else {
                paneSessionIDs[focusedPane] = id
            }
        }
        updateForeground()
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
        let visible: Set<UUID> = isSplit ? Set(paneSessionIDs.compactMap { $0 }) : Set([activeSessionID].compactMap { $0 })
        for s in sessions { s.isForeground = visible.contains(s.id) }
    }

    private func restyleSessions() {
        for s in sessions { s.apply(theme: theme(for: s.host)) }
    }

    private func privateKey(for host: HostProfile) throws -> SSHPrivateKey? {
        guard host.authMethod == .key else { return nil }
        #if DEBUG
        if let demo = DemoMode.keyPair { return try demo.nioPrivateKey() }
        #endif
        return try host.keyID.map { try KeychainKeyStore.keyPair(for: $0).nioPrivateKey() }
    }

    /// The saved host to connect through, if this host has one that still exists. Jump hosts
    /// connect directly themselves, so there are no chains or loops.
    func jumpHost(for host: HostProfile) -> HostProfile? {
        guard let id = host.jumpHostID, id != host.id else { return nil }
        return hosts.value.first { $0.id == id }
    }

    /// A connection for browsing a host's files only: no shell, terminal or port forwards.
    func makeFilesConnection(for host: HostProfile) throws -> SSHShellSession {
        try makeShell(for: host, purpose: .files)
    }

    private func makeShell(for host: HostProfile, purpose: SSHConnectionPurpose = .shell) throws -> SSHShellSession {
        let jumpHost = jumpHost(for: host)
        let jump = try jumpHost.map {
            SSHJumpConfig(host: $0.hostname, port: $0.port, username: $0.username, privateKey: try privateKey(for: $0))
        }
        let keepAlive = host.effectiveKeepAliveSeconds
        let config = SSHConnectionConfig(host: host.hostname, port: host.port, username: host.username,
                                         privateKey: try privateKey(for: host), jump: jump,
                                         keepAliveInterval: keepAlive > 0 ? .seconds(Int64(keepAlive)) : nil,
                                         forwards: host.portForwards, purpose: purpose)
        var jumpPassword: SSHShellSession.PasswordProvider?
        if let jumpHost {
            jumpPassword = { [weak self] attempt in
                guard let self else { return nil }
                return await self.password(for: jumpHost, attempt: attempt)
            }
        }
        return SSHShellSession(
            config: config,
            hostKeyVerifier: { [weak self] challenge in
                guard let self else { return false }
                return await self.verifyHostKey(challenge)
            },
            passwordProvider: { [weak self] attempt in
                guard let self else { return nil }
                return await self.password(for: host, attempt: attempt)
            },
            jumpPasswordProvider: jumpPassword)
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
        if phase != .active {
            syncTimer?.invalidate()
            syncTimer = nil
        }
        switch phase {
        case .background where !sessions.isEmpty && backgroundTask == .invalid:
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Keep SSH sessions") { [weak self] in
                self?.endBackgroundTask()
            }
        case .active:
            endBackgroundTask()
            refreshFromCloud()
            syncTimer?.invalidate()
            syncTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshFromCloud() }
            }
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

/// What the file browser shows: the server of an open terminal session, or a saved host
/// connected just for files.
struct FileBrowserTarget: Identifiable {
    enum Kind {
        case session(TerminalSession)
        case host(HostProfile)
    }

    let id: String
    let kind: Kind
    let host: HostProfile

    @MainActor static func session(_ session: TerminalSession) -> FileBrowserTarget {
        FileBrowserTarget(id: "session-\(session.id)", kind: .session(session), host: session.host)
    }

    static func host(_ host: HostProfile) -> FileBrowserTarget {
        FileBrowserTarget(id: "host-\(host.id)", kind: .host(host), host: host)
    }

    var isSession: Bool { if case .session = kind { return true }; return false }
}
