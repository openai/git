#ifndef CODEX_PGO_SHA1_H
#define CODEX_PGO_SHA1_H

#include "git-compat-util.h"
#include "sha1dc/sha1_simd.h"

#ifdef SHA1_HW_ARM64
static inline int pgo_sha1_probe(void)
{
	return getenv("GIT_PGO_PORTABLE_SHA1") ? 0 : sha1_simd_probe();
}
#define sha1_simd_probe pgo_sha1_probe
#endif

#endif
