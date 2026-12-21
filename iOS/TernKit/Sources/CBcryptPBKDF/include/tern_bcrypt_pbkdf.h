/* Tern's interface to OpenSSH's bcrypt_pbkdf (the KDF of passphrase-protected OpenSSH keys). */
#ifndef TERN_BCRYPT_PBKDF_H
#define TERN_BCRYPT_PBKDF_H

#include <stddef.h>
#include <stdint.h>

/* SHA-512 is supplied by the caller (CryptoKit on Apple platforms, swift-crypto on Linux), so this
 * module carries no hash implementation of its own. Set it once before calling tern_bcrypt_pbkdf. */
typedef void (*tern_sha512_fn)(uint8_t *out64, const uint8_t *in, unsigned long long inlen);
void tern_bcrypt_set_sha512(tern_sha512_fn fn);

/* Derives keylen bytes from the passphrase and salt. Returns 0 on success, -1 on bad arguments. */
int tern_bcrypt_pbkdf(const char *pass, size_t passlen, const uint8_t *salt, size_t saltlen,
                      uint8_t *key, size_t keylen, unsigned int rounds);

#endif
