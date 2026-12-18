# Tern

A fast, no-frills SSH terminal for iPhone and iPad, with an Android version (including Surface Duo dual-screen) planned alongside it.

<img src="iOS/Tern/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="96" alt="Tern icon">

## Features (iOS / iPadOS)

- **Modern terminal**: xterm-256color with truecolor, mouse reporting, OSC 52 clipboard, OSC 8 hyperlinks and window titles (via [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm)). Includes iTerm2-style themes: Tern Dark/Light, Solarized, Dracula, Nord and Gruvbox.
- **Multiple sessions**: as many as you like, shown in a tab strip and the sidebar. Background tabs flag new output. Scrollback survives switching because each session keeps its own terminal view.
- **Keyboard first on iPad**: ⌘T new session, ⌘W close, ⌘1–⌘9 jump to a session, ⌘⇧[ / ⌘⇧] previous/next, ⌘⇧R reconnect, ⌘⇧D duplicate, ⌘+ / ⌘− / ⌘0 text size. Option works as Meta.
- **Keys sync through iCloud Keychain**: generate or import Ed25519 / ECDSA keys once and they appear on all your devices, end-to-end encrypted by Apple, with no server of ours involved. Secure Enclave keys are also available for keys that must never leave a device.
- **Hosts and trusted host keys sync through iCloud** key-value storage. Saved passwords (optional) go in iCloud Keychain.
- **Trust-on-first-use host key checking**, with a loud warning if a server's key changes.
- **Lean**: one SwiftNIO event-loop thread for every session (Network.framework on iOS), output coalesced to at most one main-thread hop per run-loop turn, and no analytics, accounts or ads.

## Repository layout

```
iOS/
  Tern.xcodeproj         Xcode project (folder-synchronised; just add files under iOS/Tern)
  Tern/                  SwiftUI app: sidebar, tabs, host editor, keys, settings
  Tern.entitlements      iCloud KVS + keychain group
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

Requirements: Xcode 26 or later, iOS 17+ deployment target.

1. Open `iOS/Tern.xcodeproj`.
2. Select the **Tern** target, then **Signing & Capabilities**, and choose your team. Keep the **iCloud → Key-value storage** capability; Xcode registers it for the bundle ID `uk.nettek.Tern`.
3. Build and run on a device or the simulator. iCloud sync needs a real device signed in to iCloud.

The core can be tested without Xcode:

```sh
cd iOS/TernKit
swift test
```

The tests parse real `ssh-keygen` output and check that fingerprints match OpenSSH exactly.

## Current limitations

These come mainly from SwiftNIO SSH, which keeps the app small and pure-Swift:

- **Key types**: Ed25519 and ECDSA only, for both your keys and server host keys. There is no RSA. Servers that only offer RSA host keys (old or embedded devices) won't connect.
- **Ciphers**: AES-GCM only. This is fine for any OpenSSH from the last decade.
- **Authentication**: public key and password. There is no keyboard-interactive yet, which some 2FA setups need.
- **Passphrase-protected keys** can't be imported yet (bcrypt-pbkdf is on the roadmap).
- **Backgrounding**: iOS suspends apps soon after they leave the screen. Tern asks for the short grace period, but long-lived sessions are best run inside `tmux`. Set a host's startup command to `tmux new -A -s main` and reconnecting puts you straight back.

## Roadmap

- Passphrase-protected key import, plus keyboard-interactive auth
- Port forwarding (local/remote), SSH agent forwarding
- Snippets / command palette, custom key bar
- Mosh-style resilient sessions
- Android app (Kotlin + Compose) with Surface Duo / foldable layouts

## Licence

MIT. See [LICENSE](LICENSE). Third-party: SwiftTerm (MIT), SwiftNIO / SwiftNIO SSH / NIO Transport Services / swift-crypto (Apache 2.0).
