# Tern for Android

There will be an Android port of Tern here. Nothing has been built yet: the app is available for iPhone, iPad and iPhone Duo only, from the [`iOS`](../iOS) folder.

The port will cover Android phones, tablets and foldables, and work the same way as the iOS app. That includes the iPhone Duo behaviour on foldables: when the device is partly folded, there's one terminal pane each side of the fold.

The iOS app defines the behaviour. See [`../docs/ARCHITECTURE.md`](../docs/ARCHITECTURE.md) for how each iOS part maps to Android, and [`../docs/SYNC-FORMAT.md`](../docs/SYNC-FORMAT.md) for the data formats both apps will share.

## Intended stack

- Kotlin, Jetpack Compose, Material 3, minSdk 29
- **Terminal**: Termux `terminal-emulator` / `terminal-view` (confirm the licence before adopting)
- **SSH**: [sshj](https://github.com/hierynomus/sshj), which also brings RSA and chacha20
- **Layout**: `ListDetailPaneScaffold`, plus Jetpack WindowManager `FoldingFeature`, so terminal panes split at the hinge as they do on iPhone Duo
- **Keys and hosts**: encrypted with an Android Keystore key. Keys import and export in OpenSSH format, so a key exported from the iOS app works here

## Planned layout

```
Android/
  settings.gradle.kts
  app/                      Compose UI (hosts, tabs, keys, settings)
  core/                     ShellSession, OpenSSH key format, HostProfile, KnownHosts
  core/src/test/            Same fixtures as the iOS TernKit tests (shared ssh-keygen keys)
```

## What the port needs to match

- [ ] Hosts list and editor, using the host record format in SYNC-FORMAT.md
- [ ] Several sessions at once, with tabs and unseen-output badges
- [ ] Trust-on-first-use host keys, with a warning when a key changes
- [ ] Generate Ed25519 and ECDSA keys; import OpenSSH keys, with or without a passphrase; export; copy or share the public key
- [ ] Themes (same colour tables), text size, hardware-keyboard shortcuts (Ctrl+Shift+T/W, Ctrl+1–9)
- [ ] Split panes, both by hand and automatically at the fold
- [ ] A startup command for each host, such as `tmux new -A -s main`
