# Persisted and synced formats

Both apps read and write these exact shapes. Bump the key suffix (`.v2`) for any breaking change, and keep reading the old key until migration is done.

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
    "lastConnected": 788000000.0
  }
]
```

- `authMethod`: `"key"` or `"password"`.
- `keyID`: identifier of a key in the platform key store. It is only meaningful where that key exists, so on a device without the key, fall back to asking.
- `lastConnected`: Apple reference-date seconds (Swift `JSONEncoder` default). Android must convert: `unix = value + 978307200`.
- Optional fields may be absent.

## `knownhosts.v1`: trusted host keys (JSON)

```json
{ "entries": { "pi.local:22": ["ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAA…"] } }
```

Keys are `lowercased-host:port`. Values are OpenSSH public key lines without comments. A server key that is not in a non-empty list is a **changed** key and must get a prominent warning.

## Keys

- Private keys are never put in these JSON stores.
- Interchange format: unencrypted `-----BEGIN OPENSSH PRIVATE KEY-----` (OpenSSH PROTOCOL.key), as produced by `ssh-keygen`.
- Metadata (iOS keychain `kSecAttrGeneric`):

```json
{ "id": "…", "name": "Tern Ed25519", "algorithm": "ed25519", "createdAt": 788000000.0,
  "publicKeyLine": "ssh-ed25519 AAAA… tern@iPad", "fingerprint": "SHA256:…", "synced": true }
```

`algorithm` is one of: `ed25519`, `ecdsaP256`, `ecdsaP384`, `ecdsaP521`, `secureEnclaveP256` (iOS only, never synced).

## Themes

Theme IDs are `tern-dark`, `tern-light`, `solarized-dark`, `dracula`, `nord` and `gruvbox-dark`. The colour tables are in `iOS/TernKit/Sources/TernTerminal/TerminalTheme.swift` and should be copied verbatim to Android.
