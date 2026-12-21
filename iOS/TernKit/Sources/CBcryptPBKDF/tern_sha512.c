#include "tern_bcrypt_pbkdf.h"

tern_sha512_fn tern_sha512 = 0;

void tern_bcrypt_set_sha512(tern_sha512_fn fn) { tern_sha512 = fn; }
