#include <stdint.h>
#include <string.h>

typedef uint8_t uint8x16_t __attribute__((vector_size(16)));
typedef uint16_t uint16x8_t __attribute__((vector_size(16)));
typedef uint32_t uint32x4_t __attribute__((vector_size(16)));

#ifdef SHA1DC_X86
typedef uint32x4_t __m128i;
typedef uint8_t __m128i_u[16];
#define _mm_setr_epi8(...) ((__m128i)(uint8x16_t){ __VA_ARGS__ })

static __m128i _mm_loadu_si128(const __m128i_u *p)
{
	__m128i x;

	memcpy(&x, p, sizeof(x));
	return x;
}

static __m128i _mm_unpacklo_epi32(__m128i x, __m128i y)
{
	return (__m128i){ x[0], y[0], x[1], y[1] };
}

static __m128i _mm_unpacklo_epi64(__m128i x, __m128i y)
{
	return (__m128i){ x[0], x[1], y[0], y[1] };
}

static __m128i _mm_unpackhi_epi64(__m128i x, __m128i y)
{
	return (__m128i){ x[2], x[3], y[2], y[3] };
}

static __m128i _mm_shuffle_epi8(__m128i x, __m128i mask)
{
	uint8x16_t a = (uint8x16_t)x, sel = (uint8x16_t)mask, v;

	for (unsigned i = 0; i < 16; i++)
		v[i] = sel[i] & 128 ? 0 : a[sel[i] & 15];
	return (__m128i)v;
}

static __m128i _mm_slli_epi16(__m128i x, unsigned n)
{
	uint16x8_t v = (uint16x8_t)x;

	for (unsigned i = 0; i < 8; i++)
		v[i] = n < 16 ? (uint32_t)v[i] << n : 0;
	return (__m128i)v;
}

static int _mm_movemask_epi8(__m128i x)
{
	uint8x16_t v = (uint8x16_t)x;
	int r = 0;

	for (unsigned i = 0; i < 16; i++)
		r |= (v[i] >> 7) << i;
	return r;
}
#elif defined(SHA1DC_ARM64)
#define vreinterpretq_u16_u32(x) ((uint16x8_t)(x))
#define vreinterpretq_u8_u16(x) ((uint8x16_t)(x))
#define vreinterpretq_u16_u8(x) ((uint16x8_t)(x))
#define vreinterpretq_u32_u16(x) ((uint32x4_t)(x))
#define vgetq_lane_u32(x, i) ((x)[(i)])

static uint8x16_t vdupq_n_u8(uint8_t x)
{
	uint8x16_t v;

	for (unsigned i = 0; i < 16; i++)
		v[i] = x;
	return v;
}

#define LANES(name, ty, count, expression) \
static ty name(ty x, ty y) \
{ \
	ty v; \
	for (unsigned i = 0; i < (count); i++) \
		v[i] = (expression); \
	return v; \
}

LANES(vuzp1q_u8, uint8x16_t, 16, i < 8 ? x[2 * i] : y[2 * i - 16])
LANES(vuzp2q_u8, uint8x16_t, 16, i < 8 ? x[2 * i + 1] : y[2 * i - 15])
LANES(vuzp1q_u16, uint16x8_t, 8, i < 4 ? x[2 * i] : y[2 * i - 8])
LANES(vuzp2q_u16, uint16x8_t, 8, i < 4 ? x[2 * i + 1] : y[2 * i - 7])
LANES(vzip1q_u16, uint16x8_t, 8, i & 1 ? y[i / 2] : x[i / 2])
LANES(vandq_u8, uint8x16_t, 16, x[i] & y[i])
LANES(vtstq_u8, uint8x16_t, 16, (x[i] & y[i]) ? 255 : 0)
LANES(vpaddq_u8, uint8x16_t, 16, i < 8 ? x[2 * i] + x[2 * i + 1] : y[2 * i - 16] + y[2 * i - 15])
#undef LANES

static uint16x8_t vextq_u16(uint16x8_t x, uint16x8_t y, unsigned n)
{
	uint16x8_t r;

	__CPROVER_assert(n < 8, "vextq_u16 lane in range");

	for (unsigned i = 0; i < 8; i++)
		r[i] = i + n < 8 ? x[i + n] : y[i + n - 8];
	return r;
}

static uint32x4_t vld1q_u32(const uint32_t *w)
{
	return (uint32x4_t){ w[0], w[1], w[2], w[3] };
}
#else
#error "Select an architecture to check"
#endif

#define SHA1DC_CHECK_UBC
#define SHA1DC_NO_HW
#include "../sha1_hw.h"

#if DVMASKSIZE != 1
#error "Extend the hardware filter and equivalence check to cover all mask words"
#endif

static struct ubc_planes gather(const uint32_t *w)
{
#ifdef SHA1DC_X86
	uint32x4_t m[8];

	for (unsigned i = 0; i < 32; i++)
		m[i / 4][3 - i % 4] = w[32 + i];
	return ubc_join(ubc_ssse3(m[0], m[1], m[2], m[3], UBC_REVERSE),
			ubc_ssse3(m[4], m[5], m[6], m[7], UBC_REVERSE));
#else
	return ubc_gather(w);
#endif
}

int main(void)
{
	uint32_t w[80], ordered[80], reference, mask;
	struct ubc_planes planes;

	__CPROVER_havoc_object(&w);
	for (unsigned i = 0; i < 80; i++) {
#ifdef SHA1DC_X86
		ordered[79 - i] = w[i];
#else
		ordered[i] = w[i];
#endif
	}

	planes = gather(w);
	for (unsigned i = 0; i < 32; i++) {
		uint32_t word = w[32 + i];

		__CPROVER_assert(((planes.b1 >> i) & 1) == ((word >> 1) & 1), "bit 1");
		__CPROVER_assert(((planes.b4 >> i) & 1) == ((word >> 4) & 1), "bit 4");
		__CPROVER_assert(((planes.b6 >> i) & 1) == ((word >> 6) & 1), "bit 6");
		__CPROVER_assert(((planes.b29 >> i) & 1) == ((word >> 29) & 1), "bit 29");
	}
	ubc_check(w, &reference);
#ifdef SHA1DC_X86
	mask = ubc_finish_reverse(ordered, ubc_candidates(planes));
#else
	mask = ubc_finish(ordered, ubc_candidates(planes), UBC_FORWARD);
#endif
	__CPROVER_assert(mask == reference,
			 "hardware filter matches the portable SHA1DC mask");

	planes = ubc_gather(w);
	__CPROVER_assert(ubc_finish(w, ubc_candidates(planes), UBC_FORWARD) == reference,
			 "filter on a forward schedule matches the portable SHA1DC mask");
	return 0;
}
