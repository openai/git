/*
 * SHA1 routine optimized to do word accesses rather than byte accesses,
 * and to avoid unnecessary copies into the context array.
 *
 * This was initially based on the Mozilla SHA1 implementation, although
 * none of the original Mozilla code remains.
 */

/* this is only to get definitions for memcpy(), ntohl() and htonl() */
#include "../git-compat-util.h"

#include "sha1.h"

#if defined(SHA1_BLK_UNSAFE) && (defined(__linux__) || defined(__MINGW32__)) && \
	!defined(__i386__)
#include "../sha1dc/sha1_simd.h"
#endif

#define SHA_ROT(X,l,r)	(((X) << (l)) | ((X) >> (r)))
#define SHA_ROL(X,n)	SHA_ROT(X,n,32-(n))
#define SHA_ROR(X,n)	SHA_ROT(X,32-(n),n)

/*
 * If you have 32 registers or more, the compiler can (and should)
 * try to change the array[] accesses into registers. However, on
 * machines with less than ~25 registers, that won't really work,
 * and at least gcc will make an unholy mess of it.
 *
 * So to avoid that mess which just slows things down, we force
 * the stores to memory to actually happen (we might be better off
 * with a 'W(t)=(val);asm("":"+m" (W(t))' there instead, as
 * suggested by Artur Skawina - that will also make gcc unable to
 * try to do the silly "optimize away loads" part because it won't
 * see what the value will be).
 *
 * On ARM we get the best code generation by forcing a full memory barrier
 * between each SHA_ROUND, otherwise gcc happily get wild with spilling and
 * the stack frame size simply explode and performance goes down the drain.
 */

#if defined(__i386__) || defined(__x86_64__)
  #define setW(x, val) (*(volatile unsigned int *)&W(x) = (val))
#elif defined(__GNUC__) && defined(__arm__)
  #define setW(x, val) do { W(x) = (val); __asm__("":::"memory"); } while (0)
#else
  #define setW(x, val) (W(x) = (val))
#endif

/* This "rolls" over the 512-bit array */
#define W(x) (array[(x)&15])

/*
 * Where do we get the source from? The first 16 iterations get it from
 * the input data, the next mix it from the 512-bit array.
 */
#define SHA_SRC(t) get_be32((unsigned char *) block + (t)*4)
#define SHA_MIX(t) SHA_ROL(W((t)+13) ^ W((t)+8) ^ W((t)+2) ^ W(t), 1)

#define SHA_ROUND(t, input, fn, constant, A, B, C, D, E) do { \
	unsigned int TEMP = input(t); setW(t, TEMP); \
	E += TEMP + SHA_ROL(A,5) + (fn) + (constant); \
	B = SHA_ROR(B, 2); } while (0)

#define T_0_15(t, A, B, C, D, E)  SHA_ROUND(t, SHA_SRC, (((C^D)&B)^D) , 0x5a827999, A, B, C, D, E )
#define T_16_19(t, A, B, C, D, E) SHA_ROUND(t, SHA_MIX, (((C^D)&B)^D) , 0x5a827999, A, B, C, D, E )
#define T_20_39(t, A, B, C, D, E) SHA_ROUND(t, SHA_MIX, (B^C^D) , 0x6ed9eba1, A, B, C, D, E )
#define T_40_59(t, A, B, C, D, E) SHA_ROUND(t, SHA_MIX, ((B&C)+(D&(B^C))) , 0x8f1bbcdc, A, B, C, D, E )
#define T_60_79(t, A, B, C, D, E) SHA_ROUND(t, SHA_MIX, (B^C^D) ,  0xca62c1d6, A, B, C, D, E )

static void blk_SHA1_Block(blk_SHA_CTX *ctx, const void *block)
{
	unsigned int A,B,C,D,E;
	unsigned int array[16];

	A = ctx->H[0];
	B = ctx->H[1];
	C = ctx->H[2];
	D = ctx->H[3];
	E = ctx->H[4];

	/* Round 1 - iterations 0-16 take their input from 'block' */
	T_0_15( 0, A, B, C, D, E);
	T_0_15( 1, E, A, B, C, D);
	T_0_15( 2, D, E, A, B, C);
	T_0_15( 3, C, D, E, A, B);
	T_0_15( 4, B, C, D, E, A);
	T_0_15( 5, A, B, C, D, E);
	T_0_15( 6, E, A, B, C, D);
	T_0_15( 7, D, E, A, B, C);
	T_0_15( 8, C, D, E, A, B);
	T_0_15( 9, B, C, D, E, A);
	T_0_15(10, A, B, C, D, E);
	T_0_15(11, E, A, B, C, D);
	T_0_15(12, D, E, A, B, C);
	T_0_15(13, C, D, E, A, B);
	T_0_15(14, B, C, D, E, A);
	T_0_15(15, A, B, C, D, E);

	/* Round 1 - tail. Input from 512-bit mixing array */
	T_16_19(16, E, A, B, C, D);
	T_16_19(17, D, E, A, B, C);
	T_16_19(18, C, D, E, A, B);
	T_16_19(19, B, C, D, E, A);

	/* Round 2 */
	T_20_39(20, A, B, C, D, E);
	T_20_39(21, E, A, B, C, D);
	T_20_39(22, D, E, A, B, C);
	T_20_39(23, C, D, E, A, B);
	T_20_39(24, B, C, D, E, A);
	T_20_39(25, A, B, C, D, E);
	T_20_39(26, E, A, B, C, D);
	T_20_39(27, D, E, A, B, C);
	T_20_39(28, C, D, E, A, B);
	T_20_39(29, B, C, D, E, A);
	T_20_39(30, A, B, C, D, E);
	T_20_39(31, E, A, B, C, D);
	T_20_39(32, D, E, A, B, C);
	T_20_39(33, C, D, E, A, B);
	T_20_39(34, B, C, D, E, A);
	T_20_39(35, A, B, C, D, E);
	T_20_39(36, E, A, B, C, D);
	T_20_39(37, D, E, A, B, C);
	T_20_39(38, C, D, E, A, B);
	T_20_39(39, B, C, D, E, A);

	/* Round 3 */
	T_40_59(40, A, B, C, D, E);
	T_40_59(41, E, A, B, C, D);
	T_40_59(42, D, E, A, B, C);
	T_40_59(43, C, D, E, A, B);
	T_40_59(44, B, C, D, E, A);
	T_40_59(45, A, B, C, D, E);
	T_40_59(46, E, A, B, C, D);
	T_40_59(47, D, E, A, B, C);
	T_40_59(48, C, D, E, A, B);
	T_40_59(49, B, C, D, E, A);
	T_40_59(50, A, B, C, D, E);
	T_40_59(51, E, A, B, C, D);
	T_40_59(52, D, E, A, B, C);
	T_40_59(53, C, D, E, A, B);
	T_40_59(54, B, C, D, E, A);
	T_40_59(55, A, B, C, D, E);
	T_40_59(56, E, A, B, C, D);
	T_40_59(57, D, E, A, B, C);
	T_40_59(58, C, D, E, A, B);
	T_40_59(59, B, C, D, E, A);

	/* Round 4 */
	T_60_79(60, A, B, C, D, E);
	T_60_79(61, E, A, B, C, D);
	T_60_79(62, D, E, A, B, C);
	T_60_79(63, C, D, E, A, B);
	T_60_79(64, B, C, D, E, A);
	T_60_79(65, A, B, C, D, E);
	T_60_79(66, E, A, B, C, D);
	T_60_79(67, D, E, A, B, C);
	T_60_79(68, C, D, E, A, B);
	T_60_79(69, B, C, D, E, A);
	T_60_79(70, A, B, C, D, E);
	T_60_79(71, E, A, B, C, D);
	T_60_79(72, D, E, A, B, C);
	T_60_79(73, C, D, E, A, B);
	T_60_79(74, B, C, D, E, A);
	T_60_79(75, A, B, C, D, E);
	T_60_79(76, E, A, B, C, D);
	T_60_79(77, D, E, A, B, C);
	T_60_79(78, C, D, E, A, B);
	T_60_79(79, B, C, D, E, A);

	ctx->H[0] += A;
	ctx->H[1] += B;
	ctx->H[2] += C;
	ctx->H[3] += D;
	ctx->H[4] += E;
}

/*
 * Each instruction handles four rounds. Advance the message schedule by
 * four words each time. Unrolling lets the compiler keep
 * the schedule in registers and drop the unused updates at the end.
 */
#define TWENTY_ROUNDS(step) do { \
	step; \
	step; \
	step; \
	step; \
	step; \
} while (0)

#ifdef SHA1_HW_X86
static int is_intel_cpu(void)
{
	unsigned a, b, c, d;

	return __get_cpuid(0, &a, &b, &c, &d) && b == signature_INTEL_ebx &&
	       c == signature_INTEL_ecx && d == signature_INTEL_edx;
}

static int have_sha1_hw(void)
{
	static int cached = -1;
	int available = __atomic_load_n(&cached, __ATOMIC_RELAXED);

	/* Avoid serializing each new checksum with CPUID. */
	if (available < 0) {
		available = sha1_simd_probe();
		/* Keep the original schedule on Zen 4 even when AVX-512 is available. */
		if (available == SHA1_SIMD_SHA_AVX512 && !is_intel_cpu())
			available = SHA1_SIMD_SHA;
		__atomic_store_n(&cached, available, __ATOMIC_RELAXED);
	}
	return available;
}

/*
 * SHA1RNDS4 takes E added to the first message word in the high lane.
 * For the next four rounds E is the current A rotated right by two.
 * The register constraints keep Clang from inserting a blend or
 * folding the rotate into a masked add that needs a copy of w.
 */
SHA1_SIMD_WIDE
static inline __m128i sha1_next_wide(__m128i abcd, __m128i w)
{
	unsigned mask = 8;
	__m128i e;

	__asm__("" : "+r"(mask));
	e = _mm_maskz_ror_epi32(mask, abcd, 2);
	__asm__("" : "+v"(e));
	return _mm_add_epi32(e, w);
}

SHA1_SIMD_TARGET __attribute__((always_inline))
static inline __m128i sha1_next_e(__m128i abcd, __m128i w, int wide)
{
	return wide ? sha1_next_wide(abcd, w) : _mm_sha1nexte_epu32(abcd, w);
}

# define FOUR_ROUNDS(t) do { \
	__m128i next = (wide && group >= 4) ? \
		sha1_expand4_alt(w2, w3, p0, p1, w0) : \
		sha1_expand4(w0, w1, w2, w3); \
	group++; \
	prev = abcd; \
	abcd = sha1_rounds4(abcd, ew, t); \
	ew = sha1_next_e(prev, w1, wide); \
	p0 = p1; \
	p1 = p2; \
	p2 = p3; \
	p3 = w0; \
	w0 = w1; \
	w1 = w2; \
	w2 = w3; \
	w3 = next; \
} while (0)

SHA1_SIMD_TARGET __attribute__((always_inline))
static inline void sha1_x86_blocks(uint32_t state[5], const unsigned char *data,
				    size_t blocks, int wide)
{
	__m128i abcd = _mm_loadu_si128((const void *)state);
	__m128i e = _mm_slli_si128(_mm_cvtsi32_si128(state[4]), 12);

	abcd = _mm_shuffle_epi32(abcd, 0x1b);
	while (blocks--) {
		__m128i w0 = sha1_load4(data);
		__m128i w1 = sha1_load4(data + 16);
		__m128i w2 = sha1_load4(data + 32);
		__m128i w3 = sha1_load4(data + 48);
		__m128i p0 = w0, p1 = w1, p2 = w2, p3 = w3;
		__m128i saved = abcd, prev;
		__m128i ew = _mm_add_epi32(e, w0);
		unsigned group = 0;

		TWENTY_ROUNDS(FOUR_ROUNDS(0));
		TWENTY_ROUNDS(FOUR_ROUNDS(20));
		TWENTY_ROUNDS(FOUR_ROUNDS(40));
		TWENTY_ROUNDS(FOUR_ROUNDS(60));

		abcd = _mm_add_epi32(saved, abcd);
		e = sha1_next_e(prev, e, wide);
		data += 64;
	}
	_mm_storeu_si128((void *)state, _mm_shuffle_epi32(abcd, 0x1b));
	state[4] = (uint32_t)_mm_cvtsi128_si32(_mm_srli_si128(e, 12));
}

SHA1_SIMD_TARGET
static void sha1_hw_blocks(uint32_t state[5], const unsigned char *data,
			   size_t blocks)
{
	sha1_x86_blocks(state, data, blocks, 0);
}

SHA1_SIMD_WIDE __attribute__((flatten))
static void sha1_avx512_blocks(uint32_t state[5], const unsigned char *data,
			       size_t blocks)
{
	sha1_x86_blocks(state, data, blocks, 1);
}

#elif defined(SHA1_HW_ARM64)

/* After four rounds E is the old A rotated right by two.
 * The register constraints keep Clang from inserting a blend or
 * folding the rotate into a masked add that needs a copy of w. */
# define FOUR_ROUNDS(t) do { \
	uint32x4_t next = sha1_expand4(w0, w1, w2, w3); \
	uint32_t next_e = vsha1h_u32(vgetq_lane_u32(abcd, 0)); \
	abcd = sha1_rounds4(abcd, e, w0, t); \
	e = next_e; \
	w0 = w1; \
	w1 = w2; \
	w2 = w3; \
	w3 = next; \
} while (0)

SHA1_SIMD_TARGET
static void sha1_hw_blocks(uint32_t state[5], const unsigned char *data,
			   size_t blocks)
{
	uint32x4_t abcd = vld1q_u32(state);
	uint32_t e = state[4];

	while (blocks--) {
		uint32x4_t w0 = sha1_load4(data);
		uint32x4_t w1 = sha1_load4(data + 16);
		uint32x4_t w2 = sha1_load4(data + 32);
		uint32x4_t w3 = sha1_load4(data + 48);
		uint32x4_t saved_abcd = abcd;
		uint32_t saved_e = e;

		TWENTY_ROUNDS(FOUR_ROUNDS(0));
		TWENTY_ROUNDS(FOUR_ROUNDS(20));
		TWENTY_ROUNDS(FOUR_ROUNDS(40));
		TWENTY_ROUNDS(FOUR_ROUNDS(60));

		abcd = vaddq_u32(abcd, saved_abcd);
		e += saved_e;
		data += 64;
	}
	vst1q_u32(state, abcd);
	state[4] = e;
}
#endif

#undef FOUR_ROUNDS
#undef TWENTY_ROUNDS

static void blk_SHA1_Blocks(blk_SHA_CTX *ctx, const unsigned char *data,
			    size_t blocks)
{
#ifdef SHA1_HW_X86
	if (ctx->use_hw == SHA1_SIMD_SHA_AVX512) {
		sha1_avx512_blocks(ctx->H, data, blocks);
		return;
	}
#endif
#if defined(SHA1_HW_X86) || defined(SHA1_HW_ARM64)
	if (ctx->use_hw) {
		sha1_hw_blocks(ctx->H, data, blocks);
		return;
	}
#endif
	while (blocks--) {
		blk_SHA1_Block(ctx, data);
		data += 64;
	}
}

void blk_SHA1_Init(blk_SHA_CTX *ctx)
{
	ctx->size = 0;
#if defined(SHA1_HW_X86)
	ctx->use_hw = have_sha1_hw();
#elif defined(SHA1_HW_ARM64)
	ctx->use_hw = sha1_simd_probe();
#elif defined(SHA1_BLK_UNSAFE)
	ctx->use_hw = 0;
#endif

	/* Initialize H with the magic constants (see FIPS180 for constants) */
	ctx->H[0] = 0x67452301;
	ctx->H[1] = 0xefcdab89;
	ctx->H[2] = 0x98badcfe;
	ctx->H[3] = 0x10325476;
	ctx->H[4] = 0xc3d2e1f0;
}

void blk_SHA1_Update(blk_SHA_CTX *ctx, const void *data, size_t len)
{
	unsigned int lenW = ctx->size & 63;

	ctx->size += len;

	/* Read the data into W and process blocks as they get full */
	if (lenW) {
		unsigned int left = 64 - lenW;
		if (len < left)
			left = len;
		memcpy(lenW + (char *)ctx->W, data, left);
		lenW = (lenW + left) & 63;
		len -= left;
		data = ((const char *)data + left);
		if (lenW)
			return;
		blk_SHA1_Blocks(ctx, (const unsigned char *)ctx->W, 1);
	}
	if (len >= 64) {
		size_t blocks = len / 64;

		blk_SHA1_Blocks(ctx, data, blocks);
		data = (const unsigned char *)data + blocks * 64;
		len %= 64;
	}
	if (len)
		memcpy(ctx->W, data, len);
}

void blk_SHA1_Final(unsigned char hashout[20], blk_SHA_CTX *ctx)
{
	static const unsigned char pad[64] = { 0x80 };
	unsigned int padlen[2];
	int i;

	/* Pad with a binary 1 (ie 0x80), then zeroes, then length */
	padlen[0] = htonl((uint32_t)(ctx->size >> 29));
	padlen[1] = htonl((uint32_t)(ctx->size << 3));

	i = ctx->size & 63;
	blk_SHA1_Update(ctx, pad, 1 + (63 & (55 - i)));
	blk_SHA1_Update(ctx, padlen, 8);

	/* Output hash */
	for (i = 0; i < 5; i++)
		put_be32(hashout + i * 4, ctx->H[i]);
}
