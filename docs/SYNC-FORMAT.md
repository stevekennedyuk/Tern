# Persisted and synced formats

Both apps read and write these exact shapes.

## Where synced data lives (iOS)

Since 1.2, everything Tern syncs is in **iCloud Keychain**, which is end-to-end encrypted. Each record is a synchronizable generic-password item (`kSecAttrAccessibleWhenUnlocked`):

| Data | `kSecAttrService` | `kSecAttrAccount` | Item data |
|---|---|---|---|
| Host | `uk.nettek.Tern.host` | host `id` (UUID string) | one host profile, JSON |
| Known host | `uk.nettek.Tern.knownhost` | `lowercased-host:port` | array of key lines, JSON |
| Private key | `uk.nettek.Tern.sshkey` | key `id` | raw key bytes; metadata in `kSecAttrGeneric` |
| Saved password | `uk.nettek.Tern.password` | host `id` | UTF-8 password |

One item per record means two devices can change different hosts at once, and a deletion reaches every device. Record JSON is written with sorted keys and **Unix-epoch** dates (`secondsSince1970`).

Versions 1.0 and 1.1 kept the whole host list and known-hosts database as single JSON blobs in iCloud key-value storage under `hosts.v1` and `knownhosts.v1` (dates as Apple reference-date seconds). 1.2 moves anything it finds there into the keychain, adding only records the keychain doesn't already have, and then removes the old keys.

The shapes below are the legacy blobs; a keychain record is one element of `hosts.v1`, or one entry's value from `knownhosts.v1`.

## `hosts.v1`: array of host profiles (JSON)

```json
[
  {
    "id": "6F1C2B0E-8D7A-4C1E-9F3B-2A4D5E6F7A8B",
    "name": "Pi in the loft",
    "hostname": "pi.local",
    "port": 22,
    "username": "steve",
    "authMethod": "key",
    "keyID": "0B9E…",
    "startupCommand": "tmux new -A -s main",
    "themeID": "nord",
    "lastConnected": 788000000.0,
    "verboseLog": true,
    "keepAliveSeconds": 60,
    "jumpHostID": "2A41C8D9-…",
    "forwards": [
      { "id": "9F0E…", "localPort": 8080, "remoteHost": "localhost", "remotePort": 80, "isEnabled": true }
    ]
  }
]
```

- `authMethod`: `"key"` or `"password"`.
- `keyID`: identifier of a key in the platform key store. It is only meaningful where that key exists, so on a device without the key, fall back to asking.
- `lastConnected`: in the legacy blob, Apple reference-date seconds (Swift `JSONEncoder` default; `unix = value + 978307200`). In keychain records, Unix seconds.
- `verboseLog`: show each connection step in the terminal (Tern 1.2 (7) and later). Absent means off.
- `keepAliveSeconds` (1.2 (8) and later): 0, 15, 30, 60 or 120. Absent, or any other value, means 30.
- `jumpHostID` (1.2 (8) and later): the `id` of another host to connect through. Absent means direct. A host that is itself used as a jump host connects directly.
- `forwards` (1.2 (8) and later): local port forwards. `localPort` is 1024–65535 and is only ever bound on 127.0.0.1; `remoteHost` is as seen from the server. When two enabled forwards use the same local port, the first one wins.
- Optional fields may be absent.

## `knownhosts.v1`: trusted host keys (JSON)

```json
{ "entries": { "pi.local:22": ["ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAA…"] } }
```

Keys are `lowercased-host:port`. Values are OpenSSH public key lines without comments. A server key that is not in a non-empty list is a **changed** key and must get a prominent warning.

## Keys

- Private keys are never put in host or known-host records.
- Interchange format: unencrypted `-----BEGIN OPENSSH PRIVATE KEY-----` (OpenSSH PROTOCOL.key), as produced by `ssh-keygen`.
- Metadata (iOS keychain `kSecAttrGeneric`):

```json
{ "id": "…", "name": "Tern Ed25519", "algorithm": "ed25519", "createdAt": 788000000.0,
  "publicKeyLine": "ssh-ed25519 AAAA… tern@iPad", "fingerprint": "SHA256:…", "synced": true }
```

`algorithm` is one of: `ed25519`, `ecdsaP256`, `ecdsaP384`, `ecdsaP521`, `secureEnclaveP256` (iOS only, never synced).

## Themes

Theme IDs are `tern-dark`, `tern-light`, `solarized-dark`, `dracula`, `nord` and `gruvbox-dark`. The colour tables are in `iOS/TernKit/Sources/TernTerminal/TerminalTheme.swift` and should be copied verbatim to Android.
