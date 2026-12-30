# Tern

A fast, no-frills SSH terminal for iPhone, iPad and the foldable iPhone Duo, with an Android version planned alongside it.

<img src="iOS/Tern/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="96" alt="Tern icon">

**Beta:** join on TestFlight at https://testflight.apple.com/join/7SEwtqcV

## Features (iOS / iPadOS)

- **Modern terminal**: xterm-256color with truecolor, mouse reporting, OSC 52 clipboard, OSC 8 hyperlinks and window titles (via [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm)). Includes iTerm2-style themes: Tern Dark/Light, Solarized, Dracula, Nord and Gruvbox.
- **Multiple sessions**: as many as you like, shown in a tab strip and the sidebar. Background tabs flag new output. Scrollback survives switching because each session keeps its own terminal view.
- **Split panes**: ⌘D splits the workspace in two (side by side or stacked), ⌘] moves between panes, and an empty pane offers a quick host or session launcher.
- **Built for iPhone Duo**: when the phone is partly folded, Tern reads the fold from the system and puts one terminal on each side of it (side by side in book pose, top and bottom in laptop pose), so no line of text runs across the crease. Panes keep clear of the inner and outer cameras. Folding and unfolding happen in place, so sessions, scrollback and the keyboard carry on, and the server gets a single resize once the hinge settles rather than one per animation frame. Toolbar items have icons and titles, so they work in the Duo's vertical side bars.
- **Keyboard first on iPad and Duo**: ⌘T new session, ⌘W close, ⌘1–⌘9 jump to a session, ⌘⇧[ / ⌘⇧] previous/next, ⌘D split, ⌘] other pane, ⌘⇧R reconnect, ⌘⇧D duplicate, ⌘+ / ⌘− / ⌘0 text size. Option works as Meta.
- **Keys sync through iCloud Keychain**: generate or import Ed25519 / ECDSA keys once and they appear on all your devices, end-to-end encrypted by Apple, with no server of ours involved. Secure Enclave keys are also available for keys that must never leave a device.
- **Hosts, trusted host keys and saved passwords sync through iCloud Keychain** too, so everything Tern syncs is end-to-end encrypted. Each host is its own keychain item, so edits on two devices don't overwrite each other.
- **Trust-on-first-use host key checking**, with a loud warning if a server's key changes.
- **Verbose connection log**: switch it on for a host and each step of connecting appears in the terminal, like `ssh -v`. You see the server's version, the algorithms it offers and the ones agreed, its host key, and each login attempt. When a connection fails, Tern says why in plain words (refused, timed out, DNS, or "this server only offers RSA host keys"), and **Copy Log** puts the whole log on the clipboard. Passwords and keys are never logged, and the log isn't saved or sent anywhere.
- **Jump hosts**: pick another saved host to connect through (like `ssh -J`). Tern logs in to it with its own key or password and checks its host key, then runs the real connection inside a tunnel from it.
- **Local port forwarding** (like `ssh -L`): up to 10 forwards per host, listening on `localhost` only, on ports 1024–65535, with common services (web, PostgreSQL, MySQL, Redis, VNC…) one tap away. Forwards work while Tern is open; on iPad, keep Tern beside the app that uses them.
- **Files over SFTP**: browse any saved host's files without opening a terminal (the folder button on each host), or the files of an open session over its existing connection. Open or share files through Quick Look, save them to Files, upload from Files (or drag them in on iPad), and make, rename or delete files and folders, with pipelined transfers.
- **Keep-alives**: off, or every 15 s to 2 minutes (30 s by default), so firewalls don't drop quiet sessions, and a server that stops answering three checks closes the session with a clear message.
- **Lean**: one SwiftNIO event-loop thread for every session (Network.framework on iOS), output coalesced to at most one main-thread hop per run-loop turn, and no analytics, accounts or ads.

## Repository layout

```
iOS/
  Tern.xcodeproj         Xcode project (folder-synchronised; just add files under iOS/Tern)
  Tern/                  SwiftUI app: sidebar, tabs, host editor, keys, settings
  Tern.entitlements      keychain group (+ iCloud KVS, read once to migrate 1.0/1.1 data)
  TernKit/               Swift package
    Sources/TernKit      Platform-neutral core: SSH session, key formats, hosts, known hosts
    Sources/TernTerminal SwiftTerm integration: TerminalSession, themes, SwiftUI surface
    Tests/TernKitTests   Unit tests (run on macOS and Linux)
Android/                 Android app (planned): see Android/README.md
docs/
  ARCHITECTURE.md        How the pieces fit, and how Android mirrors them
  SYNC-FORMAT.md         JSON formats shared by both platforms
```

## Building

Requirements: **Xcode 27.1 or later**, which has the iPhone Duo SDK (fold reserved regions and vertical bars). The deployment target is iOS 17; Duo-specific code is behind `#available(iOS 27.1, *)`. Test fold poses in the iPhone Duo simulator in Device Hub, which has open, close, rotate and fold controls.

1. Open `iOS/Tern.xcodeproj`.
2. Select the **Tern** target, then **Signing & Capabilities**, and choose your team. Keep the **Keychain Sharing** capability, and **iCloud → Key-value storage**, which 1.2 still reads once to move hosts saved by 1.0 and 1.1.
3. Build and run on a device or the simulator. Syncing needs real devices signed in to the same Apple Account with iCloud Keychain turned on.

The core can be tested without Xcode:

```sh
cd iOS/TernKit
swift test
```

The tests parse real `ssh-keygen` output and check that fingerprints match OpenSSH exactly.

## Keys

Import any Ed25519 or ECDSA OpenSSH key, with or without a passphrase. For a protected key, the passphrase is asked for once, at import; the unlocked key is then kept in iCloud Keychain. Protected keys are decrypted with OpenSSH's own `bcrypt_pbkdf` (vendored in `iOS/TernKit/Sources/CBcryptPBKDF`) and AES-CTR or AES-GCM, as written by `ssh-keygen`.

## Current limitations

These come mainly from SwiftNIO SSH, which keeps the app small and pure-Swift:

- **Key types**: Ed25519 and ECDSA only, for both your keys and server host keys. There is no RSA. Servers that only offer RSA host keys (old or embedded devices) won't connect.
- **Ciphers**: AES-GCM only. This is fine for any OpenSSH from the last decade.
- **Authentication**: public key and password. There is no keyboard-interactive yet, which some 2FA setups need.
- **Backgrounding**: iOS suspends apps soon after they leave the screen. Tern asks for the short grace period, but long-lived sessions are best run inside `tmux`. Set a host's startup command to `tmux new -A -s main` and reconnecting puts you straight back. Port forwards stop while Tern is suspended, for the same reason.
- **SCP**: not offered separately, as SFTP does the same job (OpenSSH's own `scp` uses SFTP by default since 9.0).

## Roadmap

- Keyboard-interactive auth, RSA keys and SSH agent forwarding (these need changes to SwiftNIO SSH)
- Remote port forwarding (`ssh -R`)
- Snippets / command palette, custom key bar
- Mosh-style resilient sessions
- Android app (Kotlin + Compose) with the same fold-aware split for Android foldables

## Licence

MIT. See [LICENSE](LICENSE). Third-party: SwiftTerm (MIT), SwiftNIO / SwiftNIO SSH / NIO Transport Services / swift-crypto (Apache 2.0).
