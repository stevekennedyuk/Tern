# Architecture

Tern is split so that the iOS and Android apps share **behaviour and data formats**, not code. Each platform uses its own native stack, but the module boundaries, state machine and persisted JSON are the same. A change made on one platform therefore has an obvious place to land on the other.

```
┌──────────────────────── App (SwiftUI / Compose) ────────────────────────┐
│ Sidebar (hosts + sessions) · Tab strip · Host editor · Keys · Settings  │
│ AppModel: open/close/switch sessions, prompts (host key, password)      │
└───────────────┬───────────────────────────────────────┬─────────────────┘
                │                                       │
┌───────────────▼──────────────┐        ┌───────────────▼────────────────┐
│ Terminal layer               │        │ Stores                          │
│ TerminalSession              │        │ Keys      → iCloud Keychain     │
│  • owns the terminal view    │        │            (Android: Keystore)  │
│  • bridges view ⇄ shell      │        │ Hosts     → iCloud Keychain     │
│ TerminalTheme (shared table) │        │ KnownHosts→ iCloud Keychain     │
└───────────────┬──────────────┘        └────────────────────────────────┘
                │
┌───────────────▼──────────────────────────────────────────────────────────┐
│ Core (TernKit)                                                           │
│ SSHShellSession: TCP → SSH transport → session channel + PTY + shell     │
│   states: idle → connecting → connected → closed(reason)                 │
│ OpenSSHKeyFormat: parse/serialise "OPENSSH PRIVATE KEY"                  │
│ SSHKeyPair, SSHFingerprint (SHA256, OpenSSH-compatible)                  │
│ HostProfile, KnownHostsDatabase (TOFU)                                   │
└──────────────────────────────────────────────────────────────────────────┘
```

## iOS specifics

| Concern | Choice | Why |
|---|---|---|
| Terminal emulation and rendering | SwiftTerm | Mature xterm emulation, CoreText rendering, built-in iOS key accessory bar |
| SSH | SwiftNIO SSH | Pure Swift, no OpenSSL or libssh2 to bundle |
| Networking | NIO Transport Services (Network.framework) | Correct cellular, VPN and Wi-Fi handover behaviour on iOS |
| Threads | One event loop for all sessions | SSH is I/O bound, so more threads only add overhead |
| Output path | Bytes are coalesced under a lock, then one `DispatchQueue.main.async` per batch | A flood of output can't starve the UI |
| Session switching | Each `TerminalSession` owns its `TerminalView`. SwiftUI only re-parents it | Scrollback and state are kept, and switching costs no work |
| Foldable (iPhone Duo) | `GeometryProxy.reservedRegions(kind: .division / .occlusion)` in the workspace; panes are laid out either side of the fold and inset clear of cameras | `ArrangementView` is meant to sit outside a `NavigationSplitView`, and the terminal lives in the split view's detail column, so the workspace reads the regions itself. The split view already handles the fold for the sidebar |
| Resize during folding | Window-change requests are debounced (80 ms) | The hinge animates through many sizes; the server only needs the final one |
| Key sync | `kSecAttrSynchronizable` keychain items | Apple's E2E-encrypted iCloud Keychain, with no CloudKit schema or server |
| Host sync | One synchronizable keychain item per host and per known host (`KeychainSyncedValue`) | End-to-end encrypted like the keys; per-record items merge edits from several devices. Keychain sends no change notifications, so the app re-reads it when it becomes active and every 20 s while open |

### Connection sequence

1. Open TCP, with `TCP_NODELAY` and `SO_KEEPALIVE` set.
2. Do the SSH handshake. `HostKeyDelegate` → `AppModel.verifyHostKey`: if the key is already trusted, carry on; otherwise ask the user.
3. Authenticate. `UserAuthDelegate` offers the key first if one is set, then the password: the saved one on the first try, after that a prompt, with up to 3 attempts.
4. Open a session channel, then send `env` (LANG, COLORTERM, TERM_PROGRAM), `pty-req` (xterm-256color, current grid size) and `shell`.
5. Every resize of the view sends a `window-change` (deduplicated).
6. Exit status and close events become `closed(reason:)`. The UI offers Reconnect.

## Android plan (mirrors the above)

| iOS | Android |
|---|---|
| SwiftUI `NavigationSplitView` | Compose `ListDetailPaneScaffold` (adaptive) |
| Reserved-region fold split | Jetpack WindowManager `FoldingFeature` (bounds + orientation), feeding the same two-pane rule |
| SwiftTerm `TerminalView` | Termux `terminal-emulator` + `terminal-view` libraries (check their licence before adopting) |
| SwiftNIO SSH | sshj (Apache 2.0): Ed25519, ECDSA, RSA, chacha20-poly1305 |
| `SSHShellSession` | `ShellSession` Kotlin class with the same states and callbacks, on a coroutine `Dispatchers.IO` |
| iCloud Keychain | Android Keystore wraps a per-key AES key, and the encrypted key blob lives in app storage. Cross-device: Google Block Store for small payloads, or a passphrase-encrypted export |
| iCloud Keychain hosts | Same host JSON records (see SYNC-FORMAT.md), encrypted with a Keystore key; backup via Android Auto Backup |
| `TerminalTheme` table | Same 16-colour tables, copied verbatim |

Keys can move between platforms today: iOS **Export Private Key** produces a standard OpenSSH file, which the Android app (or any OpenSSH client) imports.
