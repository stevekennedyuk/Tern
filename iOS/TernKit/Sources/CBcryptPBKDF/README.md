# CBcryptPBKDF

`bcrypt_pbkdf` — the key-derivation function OpenSSH uses for passphrase-protected private keys
(`-----BEGIN OPENSSH PRIVATE KEY-----` with `kdfname "bcrypt"`).

`bcrypt_pbkdf.c`, `blowfish.c` and `blf.h` are OpenSSH's own files from
[openssh-portable](https://github.com/openssh/openssh-portable) `openbsd-compat/` (commit 2998435),
under their original ISC/BSD licences (headers kept in each file). Tern changed only the build
plumbing: OpenSSH's `includes.h`/`HAVE_*` guards removed, the function renamed to
`tern_bcrypt_pbkdf`, and SHA-512 taken from the caller (`tern_bcrypt_set_sha512`) instead of
OpenSSH's own copy — see `tern_compat.h`. The algorithm code is unchanged.

Decryption itself (AES-CTR / AES-GCM) and the key-file parsing are in
`TernKit/OpenSSHKeyDecryption.swift` and `TernKit/OpenSSHKeyFormat.swift`.
