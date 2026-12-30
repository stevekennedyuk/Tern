# Tern SSH – App Store Connect & TestFlight

## Identity

| Item | Value |
|---|---|
| App name (App Store) | Tern SSH. The home-screen name stays "Tern". |
| Publisher / seller | NetTek Ltd |
| Team ID | BWY5VL5Y24 |
| Bundle ID | `uk.nettek.Tern` |
| Apple ID (App Store Connect) | 6849854987 |
| Version / build | App Store version **1.2** is prepared but not submitted for review; its attached build 5 has expired, so attach a current build before submitting. TestFlight has 1.2 (6), (7), (8), which adds the SFTP file browser, local port forwarding, jump hosts and keep-alives, and **(9)**, which opens a host's files without a terminal. The project holds 1.2 (10), the next unused build. `tools/appstore/testflight.py <build> <notes.txt>` hands an uploaded build to testers. Bump it straight after each confirmed upload. |
| Copyright | © 2026 NetTek Ltd |
| Primary category | Developer Tools |
| Secondary category | Utilities |
| Age rating | 4+: answer "None" or "No" to every content question. Tern is not a web browser, so "Unrestricted Web Access" is No. |
| Price | Free |
| Devices | iPhone, iPad, iPhone Duo (iOS 17+) |

## URLs (nettek.uk)

| Item | URL |
|---|---|
| Support URL | https://nettek.uk/tern/#support |
| Marketing URL | https://nettek.uk/tern/ |
| Privacy Policy URL | https://nettek.uk/tern/privacy/ |
| Feedback / contact email | support@nettek.uk |
| Public TestFlight link | https://testflight.apple.com/join/7SEwtqcV |

Upload the contents of `Website/tern/` to `/tern/` in the nettek.uk web root, so both pages resolve before you submit for review. `make_promo.py` writes `social_1200x630.png`; copy it there as `social.png` for link previews.

## App Privacy (App Store Connect → App Privacy)

**Data Not Collected.**
- Tern has no accounts, analytics, ads or tracking, and it never contacts a NetTek server.
- The SSH connections the user starts go directly to the user's own servers. Apple doesn't count that as collection, because the developer never receives the data.
- Hosts and trusted host keys sync through the user's own iCloud key-value storage.
- Keys and saved passwords sync through iCloud Keychain.
- `PrivacyInfo.xcprivacy` declares no tracking and no collected data. Its only required-reason API is UserDefaults (CA92.1).

## Export compliance

`ITSAppUsesNonExemptEncryption = NO` is set, and usesNonExemptEncryption = false is recorded for build 1. Tern uses only standard SSH encryption: Apple CryptoKit through SwiftNIO SSH, with no proprietary algorithms.

## Subtitle (30)

Fast terminal for your servers

## Promotional text (170)

Connect to your servers from iPhone, iPad and iPhone Duo. A fast, modern terminal with multiple sessions, split panes and SSH keys that sync through iCloud Keychain.

## Description

Tern is a fast, modern SSH terminal for iPhone, iPad and iPhone Duo. It's built to be light: no accounts, no subscriptions, no tracking. Just a great terminal and your servers.

A REAL TERMINAL
• Full xterm emulation with 256 colours and true colour
• Mouse reporting for vim, tmux, htop and friends
• Six themes: Tern Dark, Tern Light, Solarized Dark, Dracula, Nord and Gruvbox Dark
• Adjustable text size, and full hardware keyboard support

MANY SESSIONS AT ONCE
• Keep several servers open and switch with a tap, or with ⌘1–⌘9
• Split the screen to see two sessions side by side (⌘D)
• Duplicate a session or reconnect with one shortcut

KEYS ON EVERY DEVICE
• Generate Ed25519 or ECDSA keys, or import the OpenSSH keys you already use
• Keys are stored in iCloud Keychain, so the same key works on your iPhone and iPad
• Secure Enclave keys never leave the device that made them
• Copy or share your public key to add it to authorized_keys

HOSTS THAT FOLLOW YOU
• Saved servers sync through iCloud, so a new device is ready to go
• Server identity is checked every time, with a clear warning if a host key changes

MADE FOR IPHONE DUO
• Fold-aware layout: when the Duo is partly folded, Tern puts a terminal on each side of the fold instead of letting text run across it

PRIVATE BY DESIGN
• Connects only to the servers you add, directly from your device
• No accounts, ads or analytics. Nothing is ever sent to us
• Open source on GitHub

## Keywords (100)

ssh,terminal,shell,server,sysadmin,devops,console,linux,unix,remote,ed25519,keys,command line

(93 characters. Don't repeat "Tern" or "SSH" from the name, as Apple already indexes those.)

## What's New (1.0)

First release.

## TestFlight

**Beta App Description**
A fast, modern SSH terminal for iPhone, iPad and iPhone Duo. Multiple sessions, split panes, and Ed25519/ECDSA keys that sync through iCloud Keychain.

**What to Test**
- Add a server (+), connect with a password, then generate a key in Keys, add its public key to `~/.ssh/authorized_keys`, and connect with the key.
- Import an existing Ed25519 or ECDSA OpenSSH private key (paste, or Choose File…).
- Open several sessions and switch between them. With a keyboard, try ⌘T, ⌘W, ⌘1–⌘9, ⌘D (split) and ⌘] (other pane).
- Sign in to a second device with the same Apple Account: check that hosts, known hosts and iCloud Keychain keys appear there.
- Try vim, tmux and htop, and resize by rotating and splitting.
- iPhone Duo: fold partly, unfold and close the device, and check the split at the fold (Settings → Split at the fold).

**Feedback email:** support@nettek.uk

**Beta App Review contact:** Steve Karmeinsky, NetTek Ltd.

## Notes for review (App Store Connect → App Review Information)

Tern needs an SSH server to show anything beyond setup, and App Review usually expects to be able to try the main feature. Set up a restricted demo account before submitting, for example a locked-down user on the Ubuntu server, and put its details under **Sign-in required**.

> Tern is an SSH client: it connects to SSH servers the user owns or administers. No account with us is needed. To test: tap +, enter the demo server below (host, port 22, user name), tap Save, then tap the server and enter the password when asked. Keys → + → Generate New Key creates an Ed25519 key; Copy Public Key shows what would go into ~/.ssh/authorized_keys. Nothing is sent to the developer; all connections go directly to the server entered.

## Screenshots (`screenshots/`, from `tools/screenshots/take-screenshots.sh`)

`Tern-1.0-AppStore-Screenshots.zip` holds every set, labelled by device size. 18 of them are already uploaded through the API (`tools/appstore/asc.py screenshots`):

| App Store Connect slot | Count |
|---|---|
| iPhone 6.9" (1320 × 2868) | 10 |
| iPhone 6.3" (1206 × 2622) | 10 |
| iPad 13" (2064 × 2752) | 6 |

The iPhone Duo screenshots, preview videos, and header and search artwork go through the Asset Library API. The API has a placement for each of them, including `IPHONE_DUO_PROFILE`. All of them were uploaded and placed on version 1.0 on 20 Dec 2026:

| Placement | Group | Files |
|---|---|---|
| iPhone Duo screenshots | `IPHONE_DUO_PROFILE` | 10: `duo-open-*`, `duo-book-*` and `duo-closed-*` |
| App preview, iPhone 6.9" | `IPHONE_DYNAMIC_ISLAND_LARGE_PROFILE` | `Tern-preview-iPhone-886x1920.mp4` |
| App preview, iPad 13" | `IPAD_13_PROFILE` | `Tern-preview-iPad-1200x1600.mp4` |
| Product page header | `DEFAULT_PROFILE` | `promo/header_3840x1646.png` |
| Search results | `DEFAULT_PROFILE` | `promo/search_3840x2560.png` |

```sh
export ASC_KEY_ID=… ASC_ISSUER_ID=…
python3 tools/appstore/asc.py metadata docs/appstore-metadata.json      # store text, URLs, categories, copyright, build
python3 tools/appstore/asc.py place PRODUCT_PAGE_HEADER_ASSET DEFAULT_PROFILE screenshots/promo/header_3840x1646.png --replace
python3 tools/appstore/asc.py place APP_STORE_SEARCH_RESULTS_ASSET DEFAULT_PROFILE screenshots/promo/search_3840x2560.png --replace
python3 tools/appstore/asc.py place APP_PREVIEW IPHONE_DYNAMIC_ISLAND_LARGE_PROFILE screenshots/Tern-preview-iPhone-886x1920.mp4 --replace
python3 tools/appstore/asc.py placements                                 # check what is placed
```

Preview videos are recorded with `TERN_VIDEO=1 tools/screenshots/take-screenshots.sh`.

## Product page header, search results and social (`screenshots/promo/`)

Regenerate with `python3 tools/appstore/make_promo.py`. Upload under **Product Page Information → Header and Search Results**.

| Placement | Size | File |
|---|---|---|
| Product page header (21:9) | 3840 × 1646 | `header_3840x1646.png` |
| Search results (3:2) | 3840 × 2560 (or 1920 × 1280) | `search_3840x2560.png` / `search_1920x1280.png` |
| One image for both (16:9) | 5244 × 2950 | `universal_5244x2950.png` |
| Link preview / social card | 1200 × 630 | `social_1200x630.png` |
| App icon for web/press | 1024 × 1024 | `appstore_icon_1024x1024.png` |

- Use either the dedicated header and search images, or the universal image with **Use header asset in search results** turned on.
- The universal image keeps the text and devices inside the area that both crops show.
- All the images are opaque RGB PNGs, as Apple requires.

## Still to do before submitting

1. Untick France under Pricing and Availability (encryption declaration).
2. Answer the age rating questions and fill in App Review contact details in App Store Connect.
3. Publish `Website/tern/` to nettek.uk/tern/.
4. Create the demo SSH account for App Review.
