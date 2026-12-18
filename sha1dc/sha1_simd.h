/***
* Copyright 2017 Marc Stevens <marc@marc-stevens.nl>, Dan Shumow (danshu@microsoft.com)
* Distributed under the MIT Software License.
* See accompanying file LICENSE.txt or copy at
* https://opensource.org/licenses/MIT
***/

#ifndef SHA1_SIMD_H
#define SHA1_SIMD_H

#if (defined(__cplusplus) || (defined(__STDC_VERSION__) && __STDC_VERSION__ >= 199901L)) && \
	!defined(_MSC_VER) && defined(__has_include) && \
	((defined(__clang__) && __clang_major__ >= 10) || \
	 (defined(__GNUC__) && __GNUC__ >= 7))

#define SHA1_SIMD_INLINE SHA1_SIMD_TARGET __attribute__((always_inline)) static inline

#if defined(__SSE2__) && (defined(__x86_64__) || defined(__i386__)) && \
	__has_include(<cpuid.h>) && __has_include(<immintrin.h>)
#include <cpuid.h>
#include <immintrin.h>
#ifdef bit_SHA
#ifndef SHA1DC_NO_STANDARD_INCLUDES
#include <stdint.h>
#endif
#define SHA1_HW_X86
#define SHA1_SIMD_TARGET __attribute__((target("sha,ssse3")))
#define SHA1_SIMD_WIDE __attribute__((target("sha,ssse3,avx512f,avx512vl")))

enum {
	SHA1_SIMD_SHA = 1,
	SHA1_SIMD_SHA_AVX512
};

static inline int sha1_ssse3_available(unsigned *ecx)
{
	const unsigned required = bit_SSE3 | bit_SSSE3;
	unsigned a, b, d;

	return __get_cpuid(1, &a, &b, ecx, &d) && (*ecx & required) == required;
}

static inline int sha1_filter_simd_available(void)
{
	unsigned ecx;

	return sha1_ssse3_available(&ecx);
}

static inline int sha1_simd_probe(void)
{
	const unsigned avx = bit_SSE4_1 | bit_SSE4_2 | bit_POPCNT |
			     bit_XSAVE | bit_OSXSAVE | bit_AVX;
	const unsigned wide = bit_AVX512F | bit_AVX512VL;
	unsigned a, b, c, d, ecx, xcr0;

	if (!sha1_ssse3_available(&ecx) ||
	    !__get_cpuid_count(7, 0, &a, &b, &c, &d) || !(b & bit_SHA))
		return 0;
	if ((ecx & avx) != avx || !(b & bit_AVX2))
		return SHA1_SIMD_SHA;
	__asm__ volatile("xgetbv" : "=a"(xcr0), "=d"(d) : "c"(0));
	if ((xcr0 & 0xe6) == 0xe6 && (b & wide) == wide &&
	    (ecx & (bit_FMA | bit_F16C)) == (bit_FMA | bit_F16C))
		return SHA1_SIMD_SHA_AVX512;
	return SHA1_SIMD_SHA;
}

SHA1_SIMD_INLINE __m128i sha1_load_abcd(const uint32_t h[5])
{
	return _mm_shuffle_epi32(_mm_loadu_si128((const __m128i_u *)h), 0x1b);
}

SHA1_SIMD_INLINE __m128i sha1_load_e(const uint32_t h[5])
{
	return _mm_set_epi32(h[4], 0, 0, 0);
}

SHA1_SIMD_INLINE void sha1_store_abcd(uint32_t h[5], __m128i abcd)
{
	_mm_storeu_si128((__m128i_u *)h, _mm_shuffle_epi32(abcd, 0x1b));
}

SHA1_SIMD_INLINE void sha1_store_e(uint32_t h[5], __m128i e)
{
	h[4] = (uint32_t)_mm_cvtsi128_si32(_mm_srli_si128(e, 12));
}

SHA1_SIMD_INLINE __m128i sha1_load4(const unsigned char *p)
{
	const __m128i reverse = _mm_set_epi8(0, 1, 2, 3, 4, 5, 6, 7,
					     8, 9, 10, 11, 12, 13, 14, 15);
	__m128i w = _mm_loadu_si128((const __m128i_u *)p);

	return _mm_shuffle_epi8(w, reverse);
}

#define sha1_expand4(a, b, c, d) \
	_mm_sha1msg2_epu32(_mm_xor_si128(_mm_sha1msg1_epu32((a), (b)), (c)), (d))

/* For t >= 32, W[t] = rol2(W[t-32] ^ W[t-28] ^ W[t-16] ^ W[t-6]). */
SHA1_SIMD_INLINE __m128i sha1_expand4_alt(__m128i w8, __m128i w4,
					  __m128i w32, __m128i w28, __m128i w16)
{
	typedef uint32_t words4 __attribute__((vector_size(16)));
	__m128i t = _mm_alignr_epi8(w8, w4, 8);
	__m128i w = _mm_xor_si128(w32, w28);
	words4 x = (words4)_mm_xor_si128(w, _mm_xor_si128(w16, t));

	return (__m128i)((x << 2) | (x >> 30));
}

SHA1_SIMD_INLINE __m128i sha1_rounds4(__m128i abcd, __m128i ew, unsigned t)
{
	if (t < 20)
		return _mm_sha1rnds4_epu32(abcd, ew, 0);
	else if (t < 40)
		return _mm_sha1rnds4_epu32(abcd, ew, 1);
	else if (t < 60)
		return _mm_sha1rnds4_epu32(abcd, ew, 2);
	else
		return _mm_sha1rnds4_epu32(abcd, ew, 3);
}
#endif

#elif defined(__AARCH64EL__) && defined(__ARM_NEON) && __has_include(<arm_neon.h>) && \
	(!defined(__clang__) || __clang_major__ >= 16 || defined(__ARM_FEATURE_SHA2))

#if !defined(__clang__) && __GNUC__ < 13
/* These GCC versions declare even the SHA-1 intrinsics with target("+crypto"). */
#define SHA1_ARM_NEEDS_CRYPTO
#define SHA1_SIMD_TARGET __attribute__((target("+crypto")))
#elif !defined(__ARM_FEATURE_SHA2)
#define SHA1_SIMD_TARGET __attribute__((target("+sha2")))
#else
#define SHA1_SIMD_TARGET
#endif

#if defined(__linux__) && __has_include(<sys/auxv.h>) && __has_include(<asm/hwcap.h>)
#include <sys/auxv.h>
#include <asm/hwcap.h>
#if defined(HWCAP_ASIMD) && defined(HWCAP_SHA1) && defined(HWCAP_SHA2) && \
	(!defined(SHA1_ARM_NEEDS_CRYPTO) || (defined(HWCAP_AES) && defined(HWCAP_PMULL)))
#define SHA1_HW_ARM64
#define SHA1_ARM_HWCAP
static inline int sha1_simd_probe(void)
{
	unsigned long required = HWCAP_ASIMD | HWCAP_SHA1 | HWCAP_SHA2;

#ifdef SHA1_ARM_NEEDS_CRYPTO
	required |= HWCAP_AES | HWCAP_PMULL;
#endif
	return (getauxval(AT_HWCAP) & required) == required;
}
#endif
#elif defined(_WIN32)
#include <windows.h>
#ifdef PF_ARM_V8_CRYPTO_INSTRUCTIONS_AVAILABLE
#define SHA1_HW_ARM64
static inline int sha1_simd_probe(void)
{
	return !!IsProcessorFeaturePresent(PF_ARM_V8_CRYPTO_INSTRUCTIONS_AVAILABLE);
}
#endif
#elif defined(__ARM_FEATURE_CRYPTO) || (defined(__ARM_FEATURE_SHA2) && !defined(SHA1_ARM_NEEDS_CRYPTO))
#define SHA1_HW_ARM64
static inline int sha1_simd_probe(void)
{
	return 1;
}
#endif

#undef SHA1_ARM_NEEDS_CRYPTO

#ifdef SHA1_HW_ARM64
#include <arm_neon.h>

static inline int sha1_filter_simd_available(void)
{
#ifdef SHA1_ARM_HWCAP
	return !!(getauxval(AT_HWCAP) & HWCAP_ASIMD);
#else
	return 1;
#endif
}

SHA1_SIMD_INLINE uint32x4_t sha1_load4(const unsigned char *p)
{
	uint8x16_t bytes = vld1q_u8(p);

	return vreinterpretq_u32_u8(vrev32q_u8(bytes));
}

SHA1_SIMD_INLINE uint32x4_t sha1_expand4(uint32x4_t a, uint32x4_t b,
					    uint32x4_t c, uint32x4_t d)
{
	return vsha1su1q_u32(vsha1su0q_u32(a, b, c), d);
}

SHA1_SIMD_INLINE uint32x4_t sha1_rounds4(uint32x4_t abcd, uint32_t e,
					    uint32x4_t w, unsigned t)
{
	if (t < 20)
		return vsha1cq_u32(abcd, e, vaddq_u32(w, vdupq_n_u32(0x5A827999)));
	else if (t < 40)
		return vsha1pq_u32(abcd, e, vaddq_u32(w, vdupq_n_u32(0x6ED9EBA1)));
	else if (t < 60)
		return vsha1mq_u32(abcd, e, vaddq_u32(w, vdupq_n_u32(0x8F1BBCDC)));
	else
		return vsha1pq_u32(abcd, e, vaddq_u32(w, vdupq_n_u32(0xCA62C1D6)));
}
#endif
#endif

#undef SHA1_SIMD_INLINE
#endif
#endif
