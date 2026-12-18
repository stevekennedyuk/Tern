# Tern for Android (planned)

This folder will hold the Android app: phones, tablets and foldables. Foldables get the same behaviour as the iOS app on iPhone Duo: when the device is partly folded, there is one terminal pane each side of the fold.

Nothing is built here yet. The iOS app defines the behaviour; see [`../docs/ARCHITECTURE.md`](../docs/ARCHITECTURE.md) for the one-to-one mapping and [`../docs/SYNC-FORMAT.md`](../docs/SYNC-FORMAT.md) for the shared data formats.

## Intended stack

- Kotlin, Jetpack Compose, Material 3, minSdk 29
- **Terminal**: Termux `terminal-emulator` / `terminal-view` (confirm the licence before adopting)
- **SSH**: [sshj](https://github.com/hierynomus/sshj). It also adds RSA and chacha20, which iOS lacks for now
- **Layout**: `ListDetailPaneScaffold`, plus Jetpack WindowManager `FoldingFeature`, so terminal panes split at the hinge exactly as on iPhone Duo
- **Keys**: Android Keystore-wrapped. Import/export is in OpenSSH format, so a key exported from the iOS app works here

## Planned layout

```
Android/
  settings.gradle.kts
  app/                      Compose UI (hosts, tabs, keys, settings)
  core/                     ShellSession, OpenSSH key format, HostProfile, KnownHosts
  core/src/test/            Same fixtures as iOS TernKitTests (shared ssh-keygen keys)
```

## Parity checklist

- [ ] Hosts list, editor, `hosts.v1` JSON
- [ ] Multiple sessions with tabs and unseen-output badges
- [ ] TOFU host keys with changed-key warning (`knownhosts.v1`)
- [ ] Key generate (Ed25519/ECDSA), OpenSSH import/export, copy/share public key
- [ ] Themes (same tables), font size, hardware-keyboard shortcuts (Ctrl+Shift+T/W, Ctrl+1–9)
- [ ] Split panes (manual) and automatic split at the fold
- [ ] Startup command (e.g. `tmux new -A -s main`)
