# Tern for Android (planned)

This folder will hold the Android app: phones, tablets and foldables. **Microsoft Surface Duo** is a first-class target, with the hosts list on one screen and the terminal on the other, or one terminal spanning both.

Nothing is built here yet. The iOS app defines the behaviour; see [`../docs/ARCHITECTURE.md`](../docs/ARCHITECTURE.md) for the one-to-one mapping and [`../docs/SYNC-FORMAT.md`](../docs/SYNC-FORMAT.md) for the shared data formats.

## Intended stack

- Kotlin, Jetpack Compose, Material 3, minSdk 29 (Surface Duo shipped with Android 10)
- **Terminal**: Termux `terminal-emulator` / `terminal-view` (confirm the licence before adopting)
- **SSH**: [sshj](https://github.com/hierynomus/sshj). It also adds RSA and chacha20, which iOS lacks for now
- **Layout**: `ListDetailPaneScaffold`, plus Jetpack WindowManager `FoldingFeature` so nothing sits under the Duo hinge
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
- [ ] Dual-screen / foldable layouts
- [ ] Startup command (e.g. `tmux new -A -s main`)
