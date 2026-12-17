/***
* Copyright 2017 Marc Stevens <marc@marc-stevens.nl>, Dan Shumow (danshu@microsoft.com)
* Distributed under the MIT Software License.
* See accompanying file LICENSE.txt or copy at
* https://opensource.org/licenses/MIT
***/

#ifndef SHA1DC_HW_H
#define SHA1DC_HW_H

#ifndef SHA1DC_NO_STANDARD_INCLUDES
#include <stddef.h>
#endif
#include "sha1.h"
#include "ubc_check.h"

#define rotate_right(x,n) (((x)>>(n))|((x)<<(32-(n))))
#define rotate_left(x,n)  (((x)<<(n))|((x)>>(32-(n))))

#if !defined(SHA1DC_NO_HW) && !defined(SHA1DC_BIGENDIAN) && \
	(defined(__clang__) || (defined(__GNUC__) && __GNUC__ >= 8))
#include "sha1_simd.h"
#ifdef SHA1_HW_X86
#define SHA1DC_X86
#ifdef __x86_64__
#define SHA1DC_X86_64
#endif
#define SHA1DC_HW
#elif defined(SHA1_HW_ARM64)
#define SHA1DC_HW
#endif
#endif

#ifdef SHA1DC_HW
#ifdef SHA1_HW_ARM64
__attribute__((always_inline))
#endif
static inline int sha1_hw_table_matches(void)
{
	static const unsigned char kb[32][2] = {
		{43,0}, {44,0}, {45,0}, {46,0}, {46,2}, {47,0}, {47,2}, {48,0},
		{48,2}, {49,0}, {49,2}, {50,0}, {50,2}, {51,0}, {51,2}, {52,0},
		{45,0}, {46,0}, {46,2}, {47,0}, {48,0}, {49,0}, {49,2}, {50,0},
		{50,2}, {51,0}, {51,2}, {52,0}, {53,0}, {54,0}, {55,0}, {56,0}
	};
	int i;

	for (i = 0; i < 32; i++) {
		const dv_info_t *dv = &sha1_dvs[i];
		if (dv->dvType != (i < 16 ? 1 : 2) ||
		    dv->dvK != kb[i][0] || dv->dvB != kb[i][1] ||
		    dv->testt != (dv->dvK < 50 ? 58 : 65) ||
		    dv->maski || dv->maskb != i)
			return 0;
	}
	return DVMASKSIZE == 1 && !sha1_dvs[i].dvType;
}

static inline int sha1_hw_supported(void)
{
	static int supported = -1;
	int ret = __atomic_load_n(&supported, __ATOMIC_RELAXED);
	if (ret < 0) {
		ret = sha1_hw_table_matches() ? sha1_simd_probe() : 0;
		__atomic_store_n(&supported, ret, __ATOMIC_RELAXED);
	}
	return ret;
}

#endif

#if defined(SHA1DC_HW) || defined(SHA1DC_CHECK_UBC)
enum ubc_order { UBC_FORWARD, UBC_REVERSE };

struct ubc_planes {
	uint32_t b1, b4, b6, b29;
};

#ifdef SHA1DC_X86
#if defined(SHA1DC_HW) && defined(__OPTIMIZE__)
#define UBC_INLINE __attribute__((always_inline)) static inline
#else
#define UBC_INLINE static inline
#endif

UBC_INLINE struct ubc_planes ubc_join(struct ubc_planes lo, struct ubc_planes hi)
{
	struct ubc_planes result = {
		lo.b1 | hi.b1 << 16, lo.b4 | hi.b4 << 16,
		lo.b6 | hi.b6 << 16, lo.b29 | hi.b29 << 16
	};
	return result;
}

__attribute__((target("ssse3")))
UBC_INLINE struct ubc_planes ubc_ssse3(__m128i x, __m128i y, __m128i z, __m128i w,
					       enum ubc_order order)
{
	__m128i sel = order == UBC_REVERSE
		? _mm_setr_epi8(12, 8, 4, 0, 15, 11, 7, 3, 0, 0, 0, 0, 0, 0, 0, 0)
		: _mm_setr_epi8(0, 4, 8, 12, 3, 7, 11, 15, 0, 0, 0, 0, 0, 0, 0, 0);
	__m128i a = _mm_unpacklo_epi32(_mm_shuffle_epi8(x, sel), _mm_shuffle_epi8(y, sel));
	__m128i b = _mm_unpacklo_epi32(_mm_shuffle_epi8(z, sel), _mm_shuffle_epi8(w, sel));
	__m128i lo = _mm_unpacklo_epi64(a, b), hi = _mm_unpackhi_epi64(a, b);
	struct ubc_planes result = {
		(uint32_t)_mm_movemask_epi8(_mm_slli_epi16(lo, 6)),
		(uint32_t)_mm_movemask_epi8(_mm_slli_epi16(lo, 3)),
		(uint32_t)_mm_movemask_epi8(_mm_slli_epi16(lo, 1)),
		(uint32_t)_mm_movemask_epi8(_mm_slli_epi16(hi, 2))
	};
	return result;
}

__attribute__((target("ssse3")))
UBC_INLINE struct ubc_planes ubc_gather_half(const uint32_t *w)
{
	return ubc_ssse3(_mm_loadu_si128((const __m128i_u *)w),
			 _mm_loadu_si128((const __m128i_u *)(w + 4)),
			 _mm_loadu_si128((const __m128i_u *)(w + 8)),
			 _mm_loadu_si128((const __m128i_u *)(w + 12)), UBC_FORWARD);
}

__attribute__((target("ssse3")))
UBC_INLINE struct ubc_planes ubc_gather(const uint32_t *w)
{
	return ubc_join(ubc_gather_half(w + 32), ubc_gather_half(w + 48));
}

#undef UBC_INLINE
#else
static inline uint8x16_t ubc_neon_half(const uint32x4_t m[4])
{
	uint8x16_t weights = { 1, 2, 4, 8, 16, 32, 64, 128, 1, 2, 4, 8, 16, 32, 64, 128 };
	uint16x8_t a = vreinterpretq_u16_u32(m[0]), b = vreinterpretq_u16_u32(m[1]);
	uint16x8_t c = vreinterpretq_u16_u32(m[2]), d = vreinterpretq_u16_u32(m[3]);
	uint8x16_t lo = vuzp1q_u8(vreinterpretq_u8_u16(vuzp1q_u16(a, b)),
				  vreinterpretq_u8_u16(vuzp1q_u16(c, d)));
	uint8x16_t hi = vuzp2q_u8(vreinterpretq_u8_u16(vuzp2q_u16(a, b)),
				  vreinterpretq_u8_u16(vuzp2q_u16(c, d)));
#define PLANE(byte, n) vandq_u8(weights, vtstq_u8(byte, vdupq_n_u8(1u << ((n) % 8))))
	return vpaddq_u8(vpaddq_u8(PLANE(lo, 1), PLANE(lo, 4)),
			 vpaddq_u8(PLANE(lo, 6), PLANE(hi, 29)));
#undef PLANE
}

static inline struct ubc_planes ubc_neon(const uint8x16_t halves[2])
{
	uint16x8_t h = vreinterpretq_u16_u8(vpaddq_u8(halves[0], halves[1]));
	uint32x4_t v = vreinterpretq_u32_u16(vzip1q_u16(h, vextq_u16(h, h, 4)));
	struct ubc_planes result = {
		vgetq_lane_u32(v, 0), vgetq_lane_u32(v, 1),
		vgetq_lane_u32(v, 2), vgetq_lane_u32(v, 3)
	};
	return result;
}

static inline struct ubc_planes ubc_gather(const uint32_t *w)
{
	uint32x4_t m[8] = {
		vld1q_u32(w + 32), vld1q_u32(w + 36),
		vld1q_u32(w + 40), vld1q_u32(w + 44),
		vld1q_u32(w + 48), vld1q_u32(w + 52),
		vld1q_u32(w + 56), vld1q_u32(w + 60),
	};
	uint8x16_t halves[2] = { ubc_neon_half(m), ubc_neon_half(m + 4) };

	return ubc_neon(halves);
}
#endif

/* Plane bit i belongs to W[32+i]. Candidates are grouped by DV type, B, then K. */
__attribute__((always_inline))
static inline uint32_t ubc_candidates(struct ubc_planes v)
{
#define SPAN(lo, hi) ((1u << ((hi) + 1)) - (1u << (lo)))
	uint32_t same = ~(v.b29 ^ (v.b29 >> 1)), flip = v.b4 ^ (v.b4 >> 2);
	uint32_t match3 = ~(v.b4 ^ (v.b29 >> 3)), match4 = ~(v.b4 ^ (v.b29 >> 4));
	uint32_t pair = match3 & (match3 >> 2) & flip;
	uint32_t match23 = match3 & (same >> 2);
	uint32_t i0 = pair & (pair >> 4) & (flip >> 2) & (same >> 9) &
		((same >> 2) | SPAN(5, 5));
	uint32_t ii0 = match4 & ((match4 >> 13) | SPAN(15, 15)) &
		((match23 & match4) >> 5) & (match23 | SPAN(4, 5)) &
		((match23 >> 11) | SPAN(14, 15)) &
		(((match3 >> 13) & (flip >> 11)) | SPAN(12, 15)) &
		((flip << 7) | SPAN(4, 11));
	uint32_t p = v.b1 ^ (v.b6 >> 1), q = ~(v.b6 ^ (v.b1 >> 1)), r = ~(v.b6 ^ (v.b6 >> 2));
	uint32_t i2 = p & (p >> 4) & (r >> 5) & (r >> 7) & (r >> 9) & (q >> 11) &
		(((p << 3) & (q >> 1)) | SPAN(3, 5));
	uint32_t ii2 = p & (p >> 5) & (p >> 11) & (q >> 6) & (q >> 14) & (r >> 12) &
		((q >> 1) | SPAN(4, 4));
	return ((i0 & SPAN(5, 14)) >> 5) | ((ii0 & SPAN(4, 15)) << 6) |
		((i2 & SPAN(3, 8)) << 19) | ((ii2 & SPAN(4, 4)) << 24) |
		((ii2 & SPAN(7, 9)) << 22);
#undef SPAN
}

#ifdef SHA1DC_X86
#define SHA1DC_W(w, i) ((w)[79 - (i)])
#else
#define SHA1DC_W(w, i) ((w)[(i)])
#endif

#if defined(__clang__) && defined(SHA1DC_X86) && defined(__OPTIMIZE__)
__attribute__((always_inline))
#endif
static inline uint32_t ubc_finish(const uint32_t *w, uint32_t candidates, enum ubc_order order)
{
	uint32_t result = 0;

#define WORD(i) w[order == UBC_REVERSE ? 79 - (i) : (i)]
#define NE(i, a, j, b) (((WORD(i) >> (a)) ^ (WORD(j) >> (b))) & 1u)
#define EQ(i, a, j, b) (NE(i, a, j, b) ^ 1u)
#define DV(n, bit, tests) case n: result |= (tests) << (bit); break
	while (__builtin_expect(!!candidates, 0)) {
		switch (__builtin_ctz(candidates)) {
		DV(0, 0, NE(58, 0, 63, 30) & EQ(59, 5, 63, 30) & NE(61, 1, 62, 6));
		DV(1, 1, NE(59, 0, 64, 30) & EQ(60, 5, 64, 30) & NE(62, 1, 63, 6));
		DV(2, 2, EQ(35, 4, 39, 29) & NE(60, 0, 61, 5) & NE(63, 1, 64, 6));
		DV(3, 3, EQ(36, 4, 40, 29) & NE(61, 0, 62, 5));
		DV(4, 5, EQ(37, 4, 40, 29) & EQ(40, 29, 41, 29) & NE(62, 0, 63, 5));
		DV(5, 7, EQ(35, 4, 39, 29) & EQ(38, 4, 41, 29) & EQ(40, 29, 41, 29) & EQ(41, 29, 42, 29) & NE(63, 0, 64, 5));
		DV(6, 9, EQ(36, 4, 40, 29) & EQ(39, 4, 42, 29) & EQ(41, 29, 42, 29) & EQ(42, 29, 43, 29));
		DV(7, 11, NE(36, 4, 37, 4) & EQ(37, 4, 41, 29) & EQ(40, 4, 43, 29) & EQ(42, 29, 43, 29) & EQ(43, 29, 44, 29));
		DV(8, 13, EQ(35, 3, 39, 28) & NE(37, 4, 38, 4) & EQ(38, 4, 42, 29) & EQ(41, 4, 44, 29) & EQ(43, 29, 44, 29) & EQ(44, 29, 45, 29));
		DV(9, 15, NE(38, 4, 39, 4) & EQ(39, 4, 43, 29) & EQ(42, 4, 45, 29) & EQ(44, 29, 45, 29) & EQ(45, 29, 46, 29));
		DV(10, 16, NE(60, 0, 61, 5) & NE(63, 1, 64, 6));
		DV(11, 17, EQ(37, 4, 40, 29) & NE(61, 0, 62, 5));
		DV(12, 19, EQ(35, 3, 39, 28) & EQ(35, 4, 39, 29) & NE(62, 0, 63, 5));
		DV(13, 20, NE(35, 30, 40, 28) & EQ(36, 3, 40, 28) & EQ(36, 4, 40, 29) & NE(63, 0, 64, 5));
		DV(14, 21, NE(36, 30, 41, 28) & EQ(37, 3, 41, 28) & EQ(37, 4, 41, 29));
		DV(15, 23, NE(37, 30, 42, 28) & EQ(38, 3, 42, 28) & EQ(38, 4, 42, 29));
		DV(16, 25, NE(38, 30, 43, 28) & EQ(39, 3, 43, 28) & EQ(39, 4, 43, 29));
		DV(17, 27, NE(36, 4, 38, 4) & NE(39, 30, 44, 28) & EQ(40, 3, 44, 28) & EQ(40, 4, 44, 29));
		DV(18, 28, EQ(37, 4, 40, 29) & EQ(41, 3, 45, 28) & EQ(41, 4, 45, 29) & NE(58, 29, 61, 29));
		DV(19, 29, NE(36, 4, 38, 4) & EQ(38, 4, 41, 29) & EQ(42, 3, 46, 28) & EQ(42, 4, 46, 29));
		DV(20, 30, NE(37, 4, 39, 4) & EQ(37, 4, 40, 29) & EQ(39, 4, 42, 29) & EQ(43, 3, 47, 28) & EQ(43, 4, 47, 29) & EQ(57, 4, 59, 29));
		DV(21, 31, NE(38, 4, 40, 4) & EQ(38, 4, 41, 29) & EQ(40, 4, 43, 29) & EQ(40, 29, 41, 29) & EQ(44, 3, 48, 28) & EQ(44, 4, 48, 29) & EQ(60, 4, 64, 29));
		DV(22, 4, NE(61, 2, 62, 7));
		DV(23, 6, NE(62, 2, 63, 7));
		DV(24, 8, NE(63, 2, 64, 7));
		DV(25, 10, 1u);
		DV(26, 12, 1u);
		DV(27, 14, EQ(35, 5, 39, 30) & EQ(37, 1, 37, 6));
		DV(28, 18, NE(61, 2, 62, 7));
		DV(29, 22, NE(36, 0, 41, 30) & EQ(37, 5, 41, 30));
		DV(30, 24, NE(37, 0, 42, 30) & EQ(38, 5, 42, 30));
		DV(31, 26, NE(38, 0, 43, 30) & EQ(39, 5, 43, 30));
		}
		candidates &= candidates - 1;
	}
#undef DV
#undef EQ
#undef WORD
#undef NE
	return result;
}

#ifdef SHA1DC_X86
static inline uint32_t ubc_finish_reverse(const uint32_t *w, uint32_t candidates)
{
	return ubc_finish(w, candidates, UBC_REVERSE);
}
#endif
#endif

#ifdef SHA1DC_HW
struct sha1_block_state {
	uint32_t snap[3][4];
#ifdef SHA1DC_X86_64
	__m128i abcd, e;
#endif
};

#ifdef SHA1DC_X86_64
SHA1_SIMD_TARGET __attribute__((always_inline))
static inline void sha1_load_ihv(const SHA1_CTX *ctx, struct sha1_block_state *s)
{
	s->abcd = sha1_load_abcd(ctx->ihv);
	s->e = sha1_load_e(ctx->ihv);
}

SHA1_SIMD_TARGET __attribute__((always_inline))
static inline void sha1_store_ihv(SHA1_CTX *ctx, const struct sha1_block_state *s)
{
	sha1_store_abcd(ctx->ihv, s->abcd);
	sha1_store_e(ctx->ihv, s->e);
}
#else
#define sha1_load_ihv(ctx, s) ((void)(ctx), (void)(s))
#define sha1_store_ihv(ctx, s) ((void)(ctx), (void)(s))
#endif

#ifdef SHA1DC_X86
#ifdef SHA1DC_X86_64
#define SHA1DC_ABCD(ctx, s) ((s)->abcd)
#define SHA1DC_E(ctx, s) ((s)->e)
#define SHA1DC_SET_ABCD(ctx, s, v) ((s)->abcd = (v))
#define SHA1DC_SET_E(ctx, s, v) ((s)->e = (v))
#else
#define SHA1DC_ABCD(ctx, s) sha1_load_abcd((ctx)->ihv)
#define SHA1DC_E(ctx, s) sha1_load_e((ctx)->ihv)
#define SHA1DC_SET_ABCD(ctx, s, v) sha1_store_abcd((ctx)->ihv, (v))
#define SHA1DC_SET_E(ctx, s, v) sha1_store_e((ctx)->ihv, (v))
#endif

SHA1_SIMD_TARGET __attribute__((always_inline))
static inline uint32_t sha1_hw_compress(SHA1_CTX *ctx, const unsigned char *block,
					struct sha1_block_state *s)
{
	uint32_t *W = ctx->m1;
	__m128i start = SHA1DC_ABCD(ctx, s);
	__m128i e = SHA1DC_E(ctx, s);
	__m128i abcd = start, prev = start, m[8];
	uint32_t mask = 0;
	unsigned i;

#pragma GCC unroll 20
	for (i = 0; i < 20; i++) {
		__m128i w, input;
		if (i >= 14 && i < 17)
			_mm_storeu_si128((__m128i_u *)s->snap[i - 14], abcd);
		if (i < 4) {
			w = sha1_load4(block + 16 * i);
		} else if (i < 8) {
			w = sha1_expand4(m[i - 4], m[i - 3], m[i - 2], m[i - 1]);
		} else {
			w = sha1_expand4_alt(m[(i + 6) % 8], m[(i + 7) % 8],
					     m[i % 8], m[(i + 1) % 8], m[(i + 4) % 8]);
		}
		m[i % 8] = w;
		_mm_storeu_si128((__m128i_u *)(W + 76 - 4 * i), w);
		if (i == 15) {
			struct ubc_planes lo = ubc_ssse3(m[0], m[1], m[2], m[3], UBC_REVERSE);
			struct ubc_planes hi = ubc_ssse3(m[4], m[5], m[6], m[7], UBC_REVERSE);
			mask = ubc_candidates(ubc_join(lo, hi));
		}
		input = i ? _mm_sha1nexte_epu32(prev, w) : _mm_add_epi32(e, w);
		prev = abcd;
		abcd = sha1_rounds4(abcd, input, 4 * i);
	}
	SHA1DC_SET_ABCD(ctx, s, _mm_add_epi32(start, abcd));
	SHA1DC_SET_E(ctx, s, _mm_sha1nexte_epu32(prev, e));
#ifdef SHA1DC_X86_64
	if (__builtin_expect(!mask, 1))
		return 0;
#endif
	return ubc_finish_reverse(W, mask);
}

#else
SHA1_SIMD_TARGET __attribute__((always_inline))
static inline uint32_t sha1_hw_compress(SHA1_CTX *ctx, const unsigned char *block,
					struct sha1_block_state *s)
{
	uint32_t *W = ctx->m1, *ihv = ctx->ihv;
	uint32x4_t start = vld1q_u32(ihv);
	uint32x4_t abcd = start, m[4];
	uint8x16_t halves[2];
	uint32_t e = ihv[4];
	unsigned i;

#pragma GCC unroll 20
	for (i = 0; i < 20; i++) {
		uint32x4_t w;
		uint32_t next_e = vsha1h_u32(vgetq_lane_u32(abcd, 0));
		if (i >= 14 && i < 17)
			vst1q_u32(s->snap[i - 14], abcd);
		if (i < 4) {
			w = sha1_load4(block + 16 * i);
		} else {
			w = sha1_expand4(m[i % 4], m[(i + 1) % 4],
					 m[(i + 2) % 4], m[(i + 3) % 4]);
		}
		m[i % 4] = w;
		if (i == 11 || i == 15)
			halves[(i - 11) / 4] = ubc_neon_half(m);
		vst1q_u32(W + 4 * i, w);
		abcd = sha1_rounds4(abcd, e, w, 4 * i);
		e = next_e;
	}
	vst1q_u32(ihv, vaddq_u32(start, abcd));
	ihv[4] += e;
	return ubc_finish(W, ubc_candidates(ubc_neon(halves)), UBC_FORWARD);
}
#endif

static inline void sha1_order_schedule(uint32_t W[80])
{
#ifdef SHA1DC_X86
	unsigned i;
	for (i = 0; i < 40; i++) {
		uint32_t tmp = W[i];
		W[i] = W[79 - i];
		W[79 - i] = tmp;
	}
#else
	(void)W;
#endif
}

/*
 * With the partner's schedule each round is bijective. From the shared
 * state, run to step 80, subtract it from the required output to get
 * the only possible input, then run forward to the shared state again.
 * Its E must equal A four rounds earlier rotated right by two.
 * Align 58 to 60 and 65 to 64 by undoing the original schedule's
 * contribution and applying the partner's instead.
 */
static inline unsigned sha1_partner_state(const SHA1_CTX *ctx, const dv_info_t *dv,
					  const struct sha1_block_state *state, uint32_t at[5])
{
#ifdef SHA1DC_X86
	enum { D, C, B, A };
#else
	enum { A, B, C, D };
#endif
	const uint32_t *w = ctx->m1, *dm = dv->dm;
	const uint32_t *s = state->snap[dv->testt == 58 ? 1 : 2];

	at[A] = s[A];
	at[B] = s[B];
	at[C] = s[C];
	at[D] = s[D];

	if (dv->testt == 58) {
		at[4] = rotate_right(state->snap[0][A], 2);
		at[B] += (SHA1DC_W(w, 58) ^ dm[58]) - SHA1DC_W(w, 58);
		at[A] += rotate_left(at[B], 5) - rotate_left(state->snap[1][B], 5)
			+ (SHA1DC_W(w, 59) ^ dm[59]) - SHA1DC_W(w, 59);
		return 60;
	}

	at[4] = rotate_right(state->snap[1][A], 2) + SHA1DC_W(w, 64) - (SHA1DC_W(w, 64) ^ dm[64]);
	return 64;
}

#ifdef SHA1DC_X86
SHA1_SIMD_TARGET
static inline int sha1_hw_recompress(const SHA1_CTX *ctx, const dv_info_t *dv,
				     const struct sha1_block_state *state)
{
	uint32_t at[5];
	__m128i abcd, e, start, prev;
	unsigned first = sha1_partner_state(ctx, dv, state, at);
	unsigned t;

	start = _mm_set_epi32(at[3], at[2], at[1], at[0]);
	prev = abcd = start;
	e = _mm_set_epi32(at[4], 0, 0, 0);

#pragma GCC unroll 21
	for (t = 60; t < 144; t += 4) {
		unsigned i = t % 80;
		__m128i w, dm;

		if (t < first || t >= first + 80)
			continue;
		if (t == first + 76 &&
		    (uint32_t)_mm_cvtsi128_si32(_mm_srli_si128(abcd, 12)) != rotate_left(at[4], 2))
			return 0;
		if (t == 80) {
			abcd = _mm_sub_epi32(SHA1DC_ABCD(ctx, state), abcd);
			e = _mm_sub_epi32(SHA1DC_E(ctx, state),
					  _mm_sha1nexte_epu32(prev, _mm_setzero_si128()));
		}
		w = _mm_loadu_si128((const __m128i_u *)(ctx->m1 + 76 - i));
		dm = _mm_loadu_si128((const __m128i_u *)(dv->dm + i));
		w = _mm_xor_si128(w, _mm_shuffle_epi32(dm, 0x1b));
		w = t == first || t == 80 ? _mm_add_epi32(e, w) : _mm_sha1nexte_epu32(prev, w);
		prev = abcd;
		abcd = sha1_rounds4(abcd, w, i);
	}
	return _mm_movemask_epi8(_mm_cmpeq_epi32(abcd, start)) == 0xffff;
}
#else
SHA1_SIMD_TARGET
static inline int sha1_hw_recompress(const SHA1_CTX *ctx, const dv_info_t *dv,
				     const struct sha1_block_state *state)
{
	uint32_t at[5], e;
	uint32x4_t abcd, start;
	unsigned first = sha1_partner_state(ctx, dv, state, at);
	unsigned t;

	start = abcd = vld1q_u32(at);
	e = at[4];

#pragma GCC unroll 21
	for (t = 60; t < 144; t += 4) {
		unsigned i = t % 80;
		uint32x4_t w = veorq_u32(vld1q_u32(ctx->m1 + i), vld1q_u32(dv->dm + i));
		uint32_t next_e;

		if (t < first || t >= first + 80)
			continue;
		if (t == 80) {
			abcd = vsubq_u32(vld1q_u32(ctx->ihv), abcd);
			e = ctx->ihv[4] - e;
		}
		next_e = vsha1h_u32(vgetq_lane_u32(abcd, 0));
		abcd = sha1_rounds4(abcd, e, w, i);
		e = next_e;
	}
	return e == at[4] && !vmaxvq_u32(veorq_u32(abcd, start));
}
#endif
#endif /* SHA1DC_HW */
#undef SHA1DC_W
#undef SHA1DC_SET_E
#undef SHA1DC_SET_ABCD
#undef SHA1DC_E
#undef SHA1DC_ABCD
#endif /* SHA1DC_HW_H */
