#include "unit-test.h"
#include "hex.h"
#include "strbuf.h"

#if defined(platform_SHA_IS_SHA1DC) && !defined(DC_SHA1_EXTERNAL) && !defined(DC_SHA1_SUBMODULE)
#define TEST_SHA1DC
#include "sha1dc/ubc_check.h"
#include "sha1dc/sha1_hw.h"
#endif

static void check_hash_data(const void *data, size_t data_length,
			    const char *expected_hashes[])
{
	cl_assert(data != NULL);

	for (size_t i = 1; i < ARRAY_SIZE(hash_algos); i++) {
		struct git_hash_ctx ctx;
		unsigned char hash[GIT_MAX_HEXSZ];
		const struct git_hash_algo *algop = &hash_algos[i];

		git_hash_init(&ctx, algop);
		git_hash_update(&ctx, data, data_length);
		git_hash_final(hash, &ctx);

		cl_assert_equal_s(hash_to_hex_algop(hash,algop), expected_hashes[i - 1]);
	}
}

/* Works with a NUL terminated string. Doesn't work if it should contain a NUL character. */
#define TEST_HASH_STR(data, expected_sha1, expected_sha256) do { \
		const char *expected_hashes[] = { expected_sha1, expected_sha256 }; \
		check_hash_data(data, strlen(data), expected_hashes); \
	} while (0)

/* Only works with a literal string, useful when it contains a NUL character. */
#define TEST_HASH_LITERAL(literal, expected_sha1, expected_sha256) do { \
		const char *expected_hashes[] = { expected_sha1, expected_sha256 }; \
		check_hash_data(literal, (sizeof(literal) - 1), expected_hashes); \
	} while (0)

#ifdef TEST_SHA1DC
static const uint32_t single_vector_seeds[] = {
	2733, 9960, 1134, 296, 351, 3504, 332, 6782,
	101, 25241, 313, 18479, 433, 32739, 817, 101717,
	111, 3404, 88, 6676, 566, 52, 99, 47428,
	132, 456, 975, 47525, 27051, 720, 11653, 68881,
};

static uint32_t generate_block(unsigned char block[64], uint32_t seed)
{
	for (unsigned j = 0; j < 64; j++) {
		seed = seed * 1664525u + 1013904223u;
		block[j] = seed >> 24;
	}
	return seed;
}
#endif

void test_hash__sha1dc_blocks(void)
{
#ifdef TEST_SHA1DC
	SHA1_CTX ctx, reference;
	unsigned char data[64 + 15];
	unsigned char actual[20], expected[20];
	uint32_t seed = 1;

	SHA1DCInit(&ctx);
	SHA1DCInit(&reference);
	SHA1DCSetUseUBC(&reference, 0);

	for (unsigned i = 0; i < 256; i++) {
		unsigned char *block = data + (i % 16);
		size_t split = i < 16 ? 0 : i % 64;
		uint32_t mask[DVMASKSIZE];

		if (i < ARRAY_SIZE(single_vector_seeds))
			seed = single_vector_seeds[i];

		seed = generate_block(block, seed);
		SHA1DCUpdate(&reference, (const char *)block, 64);
		SHA1DCUpdate(&ctx, (const char *)block, split);
		SHA1DCUpdate(&ctx, (const char *)block + split, 64 - split);
		cl_assert(!memcmp(ctx.ihv, reference.ihv, sizeof(ctx.ihv)));
		ubc_check(reference.m1, mask);
		if (i < ARRAY_SIZE(single_vector_seeds)) {
			SHA1_CTX portable;

			cl_assert(mask[0] == ((uint32_t)1 << i));
			SHA1DCInit(&portable);
			SHA1DCSetDetectReducedRoundCollision(&portable, 1);
			SHA1DCUpdate(&portable, (const char *)block, 64);
			for (unsigned j = 0; j < ARRAY_SIZE(portable.m2); j++)
				cl_assert_equal_u(reference.m1[j] ^ sha1_dvs[i].dm[j],
						  portable.m2[j]);
		}
#ifdef SHA1DC_HW
		if (sha1_hw_supported())
			sha1_order_schedule(reference.m1);
#endif
		cl_assert(!memcmp(ctx.m1, reference.m1, sizeof(ctx.m1)));
	}
	cl_assert(!SHA1DCFinal(actual, &ctx));
	cl_assert(!SHA1DCFinal(expected, &reference));
	cl_assert(!memcmp(actual, expected, sizeof(actual)));
#else
	cl_skip();
#endif
}

#ifdef SHA1DC_HW
SHA1_SIMD_TARGET
static uint32_t compress_block(SHA1_CTX *ctx, const unsigned char *block,
			       struct sha1_block_state *s)
{
	uint32_t mask;

	SHA1DCInit(ctx);
	sha1_load_ihv(ctx, s);
	mask = sha1_hw_compress(ctx, block, s);
	sha1_store_ihv(ctx, s);
	return mask;
}

SHA1_SIMD_TARGET
static int recompress_block(const SHA1_CTX *ctx, const dv_info_t *dv,
			    struct sha1_block_state *s)
{
	sha1_load_ihv(ctx, s);
	return sha1_hw_recompress(ctx, dv, s);
}
#endif

void test_hash__sha1dc_vectors(void)
{
#ifdef SHA1DC_HW
	SHA1_CTX ctx, ref;
	struct sha1_block_state state;
	uint32_t words[16], mask[DVMASKSIZE];
	unsigned char block[64];

	if (!sha1_simd_probe())
		cl_skip();
	cl_assert(sha1_hw_supported());

	for (unsigned i = 0; i < ARRAY_SIZE(single_vector_seeds); i++) {
		generate_block(block, single_vector_seeds[i]);
		SHA1DCInit(&ref);
		SHA1DCSetDetectReducedRoundCollision(&ref, 1);
		SHA1DCUpdate(&ref, (const char *)block, sizeof(block));
		ubc_check(ref.m1, mask);
		cl_assert_equal_u(mask[0], (uint32_t)1 << i);

		/* Only the portable compressor writes the round-58 checkpoint. */
		SHA1DCInit(&ctx);
		ctx.states[58][0] = ~ref.states[58][0];
		SHA1DCUpdate(&ctx, (const char *)block, sizeof(block));
		cl_assert_equal_u(ctx.states[58][0], ~ref.states[58][0]);
		cl_assert(!memcmp(ctx.ihv, ref.ihv, sizeof(ctx.ihv)));
		cl_assert_equal_u(mask[0], compress_block(&ctx, block, &state));

		for (unsigned j = 0; j < ARRAY_SIZE(words); j++)
			words[j] = htonl(ref.m2[j]);
		sha1_compression_states(ref.ihv2, words, ref.m1, ref.states);
		cl_assert(!memcmp(ref.m1, ref.m2, sizeof(ref.m1)));
		memcpy(ctx.ihv, ref.ihv2, sizeof(ctx.ihv));
		cl_assert(recompress_block(&ctx, &sha1_dvs[i], &state));
		for (unsigned j = 0; j < 160; j++) {
			ctx.ihv[j / 32] ^= (uint32_t)1 << (j % 32);
			cl_assert(!recompress_block(&ctx, &sha1_dvs[i], &state));
			ctx.ihv[j / 32] ^= (uint32_t)1 << (j % 32);
		}

		for (unsigned j = 0; j < 512; j++) {
			block[j / 8] ^= 1u << (j % 8);
			memcpy(words, block, sizeof(words));
			SHA1DCInit(&ref);
			sha1_compression_states(ref.ihv, words, ref.m1, ref.states);
			ubc_check(ref.m1, mask);
			cl_assert_equal_u(mask[0], compress_block(&ctx, block, &state));
			cl_assert(!memcmp(ctx.ihv, ref.ihv, sizeof(ctx.ihv)));
			block[j / 8] ^= 1u << (j % 8);
		}
	}
#else
	cl_skip();
#endif
}

void test_hash__sha1dc_safe_hash(void)
{
#ifdef TEST_SHA1DC
	/* Resume t/t0013/sha-mbles-1.bin at byte 576 and append a zero block. */
	static const uint32_t prefix[] = {
		0x72d42d69, 0xa661589d, 0x73fc2017, 0x3d1dce01, 0x4c7813bc
	};
	static const char blocks[128] =
		"\x4d\x41\xfd\xd9\x5c\xf2\x45\x96\x64\xa2\xad\x03\x2d\x1d\xa6\x0a"
		"\x73\x26\x40\x75\xd7\xf1\xe0\xd6\xc1\x40\x3a\xe7\xa0\xd8\x61\xdf"
		"\x3f\xe5\x70\x71\x88\xdd\x5e\x07\xd1\x58\x9b\x9f\x8b\x66\x30\x55"
		"\x3f\x8f\xc3\x52\xb3\xe0\xc2\x7d\xa8\x0b\xdd\xba\x4c\x64\x02\x0d";
	SHA1_CTX ctx = { 0 }, reference;

	SHA1DCInit(&ctx);
	SHA1DCSetSafeHash(&ctx, 1);
	ctx.total = 576;
	memcpy(ctx.ihv, prefix, sizeof(prefix));
	reference = ctx;
	SHA1DCSetUseUBC(&reference, 0);

	SHA1DCUpdate(&ctx, blocks, sizeof(blocks));
	SHA1DCUpdate(&reference, blocks, sizeof(blocks));
	cl_assert(reference.found_collision);
	cl_assert(ctx.found_collision);
	for (size_t i = 0; i < ARRAY_SIZE(ctx.ihv); i++)
		cl_assert_equal_u(reference.ihv[i], ctx.ihv[i]);
#else
	cl_skip();
#endif
}

void test_hash__empty_string(void)
{
	TEST_HASH_STR("",
		"da39a3ee5e6b4b0d3255bfef95601890afd80709",
		"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855");
}

void test_hash__single_character(void)
{
	TEST_HASH_STR("a",
		"86f7e437faa5a7fce15d1ddcb9eaeaea377667b8",
		"ca978112ca1bbdcafac231b39a23dc4da786eff8147c4e72b9807785afee48bb");
}

void test_hash__multi_character(void)
{
	TEST_HASH_STR("abc",
		"a9993e364706816aba3e25717850c26c9cd0d89d",
		"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
}

void test_hash__message_digest(void)
{
	TEST_HASH_STR("message digest",
		"c12252ceda8be8994d5fa0290a47231c1d16aae3",
		"f7846f55cf23e14eebeab5b4e1550cad5b509e3348fbc4efa3a1413d393cb650");
}

void test_hash__alphabet(void)
{
	TEST_HASH_STR("abcdefghijklmnopqrstuvwxyz",
		"32d10c7b8cf96570ca04ce37f2a19d84240d3a89",
		"71c480df93d6ae2f1efad1447c66c9525e316218cf51fc8d9ed832f2daf18b73");
}

void test_hash__aaaaaaaaaa_100000(void)
{
	struct strbuf aaaaaaaaaa_100000 = STRBUF_INIT;
	strbuf_addstrings(&aaaaaaaaaa_100000, "aaaaaaaaaa", 100000);
	TEST_HASH_STR(aaaaaaaaaa_100000.buf,
		"34aa973cd4c4daa4f61eeb2bdbad27316534016f",
		"cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0");
	strbuf_release(&aaaaaaaaaa_100000);
}

void test_hash__alphabet_100000(void)
{
	struct strbuf alphabet_100000 = STRBUF_INIT;
	strbuf_addstrings(&alphabet_100000, "abcdefghijklmnopqrstuvwxyz", 100000);
	TEST_HASH_STR(alphabet_100000.buf,
		"e7da7c55b3484fdf52aebec9cbe7b85a98f02fd4",
		"e406ba321ca712ad35a698bf0af8d61fc4dc40eca6bdcea4697962724ccbde35");
	strbuf_release(&alphabet_100000);
}

void test_hash__zero_blob_literal(void)
{
	TEST_HASH_LITERAL("blob 0\0",
		"e69de29bb2d1d6434b8b29ae775ad8c2e48c5391",
		"473a0f4c3be8a93681a267e3b1e9a7dcda1185436fe141f7749120a303721813");
}

void test_hash__three_blob_literal(void)
{
	TEST_HASH_LITERAL("blob 3\0abc",
		"f2ba8f84ab5c1bce84a7b441cb1959cfc7093b7f",
		"c1cf6e465077930e88dc5136641d402f72a229ddd996f627d60e9639eaba35a6");
}

void test_hash__zero_tree_literal(void)
{
	TEST_HASH_LITERAL("tree 0\0",
		"4b825dc642cb6eb9a060e54bf8d69288fbee4904",
		"6ef19b41225c5369f1c104d45d8d85efa9b057b53b14b4b9b939dd74decc5321");
}

void test_hash__block_sha1_checksums(void)
{
#ifdef SHA1_BLK_UNSAFE
	unsigned char data[1024], expect[GIT_SHA1_RAWSZ], actual[GIT_SHA1_RAWSZ];

	for (size_t i = 0; i < sizeof(data); i++)
		data[i] = i % 251;

	for (size_t len = 0; len <= sizeof(data); len++) {
		const unsigned char *buf = data + sizeof(data) - len;
		struct git_hash_ctx primary;
		blk_SHA_CTX start = { 0 };
		size_t split = len / 3;
		int preferred;

		git_hash_init(&primary, &hash_algos[GIT_HASH_SHA1]);
		git_hash_update(&primary, buf, len);
		git_hash_final(expect, &primary);

		blk_SHA1_Init(&start);
		preferred = start.use_hw;
		start.use_hw = 0;
		blk_SHA1_Update(&start, buf, split);
		for (int hw = 0; hw <= preferred; hw++) {
			blk_SHA_CTX ctx = start;

			ctx.use_hw = hw;
			blk_SHA1_Update(&ctx, buf + split, len - split);
			blk_SHA1_Final(actual, &ctx);
			cl_assert(!memcmp(expect, actual, sizeof(expect)));
		}
	}
#else
	cl_skip();
#endif
}
