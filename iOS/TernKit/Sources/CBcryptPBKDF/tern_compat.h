/* Glue so OpenSSH's bcrypt_pbkdf.c builds outside OpenSSH (Apple platforms and Linux). */
#ifndef TERN_COMPAT_H
#define TERN_COMPAT_H

#include <stdint.h>
#include <string.h>

#define bcrypt_pbkdf tern_bcrypt_pbkdf

#define crypto_hash_sha512_BYTES 64U
extern tern_sha512_fn tern_sha512;
#define crypto_hash_sha512(out, in, inlen) tern_sha512((uint8_t *)(out), (const uint8_t *)(in), (unsigned long long)(inlen))

/* explicit_bzero isn't in every libc (macOS has memset_s, glibc has explicit_bzero); a volatile
 * function pointer keeps the compiler from dropping the wipe on both. */
static void *(*const volatile tern_memset)(void *, int, size_t) = memset;
#define explicit_bzero(p, n) ((void)tern_memset((p), 0, (n)))

/* OpenBSD's freezero: wipe, then free. */
#include <stdlib.h>
#define freezero(p, n) do { void *tern_fz_p = (p); if (tern_fz_p) { explicit_bzero(tern_fz_p, (n)); free(tern_fz_p); } } while (0)

#endif
