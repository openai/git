#include "git-compat-util.h"
#include "diffcore.h"
#include "odb.h"
#include "repository.h"

/*
 * Idea here is very simple.
 *
 * Almost all data we are interested in are text, but sometimes we have
 * to deal with binary data.  So we cut them into chunks delimited by
 * LF byte, or 64-byte sequence, whichever comes first, and hash them.
 *
 * For those chunks, if the source buffer has more instances of it
 * than the destination buffer, that means the difference are the
 * number of bytes not copied from source to destination.  If the
 * counts are the same, everything was copied from source to
 * destination.  If the destination has more, everything was copied,
 * and destination added more.
 *
 * We are doing an approximation so we do not really have to waste
 * memory by actually storing the sequence.  We just hash them into
 * somewhere around 2^16 hashbuckets and count the occurrences.
 */

/* Wild guess at the initial hash size */
#define INITIAL_HASH_SIZE 9

/* We leave more room in smaller hash but do not let it
 * grow to have unused hole too much.
 */
#define INITIAL_FREE(sz_log2) ((1<<(sz_log2))*(sz_log2-3)/(sz_log2))

/* A prime rather carefully chosen between 2^16..2^17, so that
 * HASHBASE < INITIAL_FREE(17).  We want to keep the maximum hashtable
 * size under the current 2<<17 maximum, which can hold this many
 * different values before overflowing to hashtable of size 2<<18.
 */
#define HASHBASE 107927

struct spanhash {
	unsigned int hashval;
	unsigned int cnt;
};
struct spanhash_top {
	int alloc_log2;
	int free;
	struct spanhash data[FLEX_ARRAY];
};

static struct spanhash_top *spanhash_rehash(struct spanhash_top *orig)
{
	struct spanhash_top *new_spanhash;
	int i;
	int osz = 1 << orig->alloc_log2;
	int sz = osz << 1;

	new_spanhash = xmalloc(st_add(sizeof(*orig),
			     st_mult(sizeof(struct spanhash), sz)));
	new_spanhash->alloc_log2 = orig->alloc_log2 + 1;
	new_spanhash->free = INITIAL_FREE(new_spanhash->alloc_log2);
	MEMZERO_ARRAY(new_spanhash->data, sz);
	for (i = 0; i < osz; i++) {
		struct spanhash *o = &(orig->data[i]);
		int bucket;
		if (!o->cnt)
			continue;
		bucket = o->hashval & (sz - 1);
		while (1) {
			struct spanhash *h = &(new_spanhash->data[bucket++]);
			if (!h->cnt) {
				h->hashval = o->hashval;
				h->cnt = o->cnt;
				new_spanhash->free--;
				break;
			}
			if (sz <= bucket)
				bucket = 0;
		}
	}
	free(orig);
	return new_spanhash;
}

static struct spanhash_top *add_spanhash(struct spanhash_top *top,
					 unsigned int hashval, int cnt)
{
	int bucket, lim;
	struct spanhash *h;

	lim = (1 << top->alloc_log2);
	bucket = hashval & (lim - 1);
	while (1) {
		h = &(top->data[bucket++]);
		if (!h->cnt) {
			h->hashval = hashval;
			h->cnt = cnt;
			top->free--;
			if (top->free < 0)
				return spanhash_rehash(top);
			return top;
		}
		if (h->hashval == hashval) {
			h->cnt += cnt;
			return top;
		}
		if (lim <= bucket)
			bucket = 0;
	}
}

static int spanhash_cmp(const void *a_, const void *b_)
{
	const struct spanhash *a = a_;
	const struct spanhash *b = b_;

	/* A count of zero compares at the end.. */
	if (!a->cnt)
		return !b->cnt ? 0 : 1;
	if (!b->cnt)
		return -1;
	return a->hashval < b->hashval ? -1 :
		a->hashval > b->hashval ? 1 : 0;
}

/*
 * Git counts byte spans ending at LF, 64 bytes, or end of file. Keep
 * the caller's text/binary classification and the original unsigned
 * length used for hashing. A zero count ends the stream.
 */
struct span_reader {
	const unsigned char *buf;
	unsigned int left;
	int is_text;
};

static inline int next_span(struct span_reader *reader, unsigned int *hashval)
{
	unsigned int accum1 = 0, accum2 = 0;
	int n = 0;

	while (reader->left) {
		unsigned int c = *reader->buf++;
		unsigned int old_1 = accum1;
		reader->left--;

		if (reader->is_text && c == '\r' && reader->left &&
		    *reader->buf == '\n')
			continue;

		accum1 = (accum1 << 7) ^ (accum2 >> 25);
		accum2 = (accum2 << 7) ^ (old_1 >> 25);
		accum1 += c;
		if (++n == 64 || c == '\n')
			break;
	}
	*hashval = (accum1 + accum2 * 0x61) % HASHBASE;
	return n;
}

static struct spanhash_top *hash_chars(struct repository *r,
				       struct diff_filespec *one)
{
	struct span_reader reader = { .buf = one->data, .left = one->size };
	struct spanhash_top *hash;
	unsigned int hashval;
	int i, n;

	reader.is_text = !diff_filespec_is_binary(r, one);
	i = INITIAL_HASH_SIZE;
	hash = xmalloc(st_add(sizeof(*hash),
			      st_mult(sizeof(struct spanhash), (size_t)1 << i)));
	hash->alloc_log2 = i;
	hash->free = INITIAL_FREE(i);
	MEMZERO_ARRAY(hash->data, (size_t)1 << i);

	while ((n = next_span(&reader, &hashval)) != 0)
		hash = add_spanhash(hash, hashval, n);
	QSORT(hash->data, (size_t)1ul << hash->alloc_log2, spanhash_cmp);
	return hash;
}

int diffcore_count_changes(struct repository *r,
			   struct diff_filespec *src,
			   struct diff_filespec *dst,
			   void **src_count_p,
			   void **dst_count_p,
			   unsigned long *src_copied,
			   unsigned long *literal_added)
{
	struct spanhash *s, *d;
	struct spanhash_top *src_count, *dst_count;
	unsigned long sc, la;

	src_count = dst_count = NULL;
	if (src_count_p)
		src_count = *src_count_p;
	if (!src_count) {
		src_count = hash_chars(r, src);
		if (src_count_p)
			*src_count_p = src_count;
	}
	if (dst_count_p)
		dst_count = *dst_count_p;
	if (!dst_count) {
		dst_count = hash_chars(r, dst);
		if (dst_count_p)
			*dst_count_p = dst_count;
	}
	sc = la = 0;

	s = src_count->data;
	d = dst_count->data;
	for (;;) {
		unsigned dst_cnt, src_cnt;
		if (!s->cnt)
			break; /* we checked all in src */
		while (d->cnt) {
			if (d->hashval >= s->hashval)
				break;
			la += d->cnt;
			d++;
		}
		src_cnt = s->cnt;
		dst_cnt = 0;
		if (d->cnt && d->hashval == s->hashval) {
			dst_cnt = d->cnt;
			d++;
		}
		if (src_cnt < dst_cnt) {
			la += dst_cnt - src_cnt;
			sc += src_cnt;
		}
		else
			sc += dst_cnt;
		s++;
	}
	while (d->cnt) {
		la += d->cnt;
		d++;
	}

	if (!src_count_p)
		free(src_count);
	if (!dst_count_p)
		free(dst_count);
	*src_copied = sc;
	*literal_added = la;
	return 0;
}

/*
 * One posting for each source variant containing a given Git span hash.
 * The byte count is exactly the count used by diffcore_count_changes().
 * The probe indexes binary and text interpretations separately. During
 * ordinary scoring a source has only its path-specific interpretation.
 */
struct source_posting {
	unsigned int variant;
	unsigned int bytes;
	/* One-based offset into postings. Zero ends the list. */
	unsigned int next;
};

/*
 * Sources outlive a single destination in the exhaustive search. The
 * destination counts are scratch space, reset at the hashes actually
 * touched, so we never need to sort or retain a destination's histogram.
 */
struct rename_span_index {
	struct source_posting *postings;
	size_t nr, alloc;
	/* One-based offsets. The source byte budget bounds every chain. */
	unsigned int first[HASHBASE];
	unsigned int dst_bytes[HASHBASE];
	unsigned int touched[HASHBASE];
	unsigned int nr_touched;
	/* Remaining bytes we can lose and still meet the minimum score. */
	long allowance;
};

static inline void count_destination_span(struct rename_span_index *idx,
					  unsigned int hash, unsigned int bytes)
{
	if (!idx->first[hash]) {
		idx->allowance -= bytes;
		return;
	}
	if (!idx->dst_bytes[hash])
		idx->touched[idx->nr_touched++] = hash;
	idx->dst_bytes[hash] += bytes;
}

struct rename_span_index *new_rename_span_index(void)
{
	struct rename_span_index *idx;
	CALLOC_ARRAY(idx, 1);
	return idx;
}

void index_rename_source(struct repository *r, struct rename_span_index *idx,
			 struct diff_filespec *one, int src)
{
	struct spanhash_top *table = one->cnt_data;
	struct spanhash *s;

	if (!table)
		one->cnt_data = table = hash_chars(r, one);
	for (s = table->data; s->cnt; s++) {
		struct source_posting *p;
		ALLOC_GROW(idx->postings, idx->nr + 1, idx->alloc);
		p = &idx->postings[idx->nr++];
		p->variant = src;
		p->bytes = s->cnt;
		p->next = idx->first[s->hashval];
		idx->first[s->hashval] = idx->nr;
	}
}

int count_rename_overlap(struct repository *r, struct rename_span_index *idx,
			 struct diff_filespec *two, unsigned long *copied,
			 int threshold, int verify)
{
	/*
	 * Bytes with no hash in ANY compatible source cannot be copied.
	 * If even crediting every remaining byte would miss the threshold,
	 * skip the whole destination. In verification mode compute the
	 * full scores even when the bound rejects the row. The caller's
	 * size limits keep the product exact in both scorers.
	 */
	const uint64_t unit = (uint64_t)MAX_SCORE;

	idx->allowance = two->size -
		((uint64_t)two->size * threshold + unit - 1) / unit;

	if (two->cnt_data) {
		/* Basename matching may already have computed this table. */
		struct spanhash_top *table = two->cnt_data;
		struct spanhash *s;
		for (s = table->data; s->cnt; s++)
			count_destination_span(idx, s->hashval, s->cnt);
	} else {
		struct span_reader reader = { .buf = two->data, .left = two->size };
		unsigned int hash;
		int n;

		reader.is_text = !diff_filespec_is_binary(r, two);
		while ((n = next_span(&reader, &hash)) != 0) {
			count_destination_span(idx, hash, n);
			if (idx->allowance < 0 && !verify)
				break;
		}
	}

	/*
	 * diffcore_count_changes() adds the smaller source and destination
	 * byte count for each shared hash. Visiting by hash lets a single
	 * destination scan compute the same sum for every indexed source.
	 */
	while (idx->nr_touched) {
		unsigned int h = idx->touched[--idx->nr_touched];
		unsigned int pos = idx->first[h], d = idx->dst_bytes[h];
		idx->dst_bytes[h] = 0;
		if (idx->allowance < 0 && !verify)
			continue;
		while (pos) {
			const struct source_posting *p = &idx->postings[pos - 1];
			copied[p->variant] += d < p->bytes ? d : p->bytes;
			pos = p->next;
		}
	}
	return idx->allowance < 0;
}

void free_rename_span_index(struct rename_span_index *idx)
{
	if (!idx)
		return;
	free(idx->postings);
	free(idx);
}

/*
 * For a fixed set of sources a destination can be ruled out by object ID.
 * Account for both CRLF interpretations so that path-specific attributes
 * cannot turn a negative result into a rename. Discard all state when
 * the worker exits. No paths, scores or decisions survive this merge.
 */
struct ort_proof_index {
	struct repository *repo;
	struct oidset exact, ruled_out;
	int threshold;
	size_t variants;
	size_t *sizes;
	unsigned long *copied;
	struct rename_span_index *spans;
};

void ort_proof_index_free(struct ort_proof_index *idx)
{
	if (!idx)
		return;
	oidset_clear(&idx->exact);
	oidset_clear(&idx->ruled_out);
	free_rename_span_index(idx->spans);
	free(idx->sizes);
	free(idx->copied);
	free(idx);
}

/* A failed or missing speculative read must fall back without a fetch. */
static int read_proof_blob(struct repository *r, const struct object_id *oid,
			   size_t *size, void **content)
{
	enum object_type type;
	struct object_info info = {
		.sizep = size,
		.typep = content ? &type : NULL,
		.contentp = content,
	};

	if (odb_read_object_info_extended(r->objects, oid, &info,
					  OBJECT_INFO_FOR_PREFETCH |
					  OBJECT_INFO_QUICK_ALTERNATES))
		return -1;
	if (content && type != OBJ_BLOB) {
		FREE_AND_NULL(*content);
		return -1;
	}
	return 0;
}

static void add_proof_source(struct ort_proof_index *idx, void *data,
			     size_t size, int is_binary)
{
	struct diff_filespec file = {
		.data = data,
		.size = size,
		.is_binary = is_binary,
	};

	index_rename_source(idx->repo, idx->spans, &file, idx->variants);
	free(file.cnt_data);
	idx->sizes[idx->variants++] = size;
}

/* The total source byte budget also bounds the one-based posting offsets. */
struct ort_proof_index *ort_proof_index_new(struct repository *r,
					    const struct object_id *sources,
					    size_t nr, int threshold)
{
	struct ort_proof_index *idx;
	size_t budget = 16 * 1024 * 1024;

	if (!nr || nr > 512 || threshold <= 0 || threshold > MAX_SCORE)
		return NULL;
	CALLOC_ARRAY(idx, 1);
	idx->repo = r;
	idx->spans = new_rename_span_index();
	idx->threshold = threshold;
	CALLOC_ARRAY(idx->sizes, 2 * nr);
	CALLOC_ARRAY(idx->copied, 2 * nr);
	for (size_t i = 0; i < nr; i++) {
		size_t size;
		void *data;

		if (oidset_insert(&idx->exact, &sources[i]))
			continue;
		if (read_proof_blob(r, &sources[i], &size, NULL) ||
		    size > budget ||
		    read_proof_blob(r, &sources[i], &size, &data)) {
			ort_proof_index_free(idx);
			return NULL;
		}
		budget -= size;
		add_proof_source(idx, data, size, 1);
		if (memchr(data, '\r', size))
			add_proof_source(idx, data, size, 0);
		free(data);
	}
	return idx;
}

static int excludes_interpretation(struct ort_proof_index *idx, void *data,
				    size_t size, int text)
{
	struct diff_filespec file = {
		.data = data,
		.size = size,
		.is_binary = !text,
	};

	MEMZERO_ARRAY(idx->copied, idx->variants);
	if (count_rename_overlap(idx->repo, idx->spans, &file, idx->copied,
				 idx->threshold, 0))
		return 1;
	for (size_t i = 0; i < idx->variants; i++) {
		size_t large = size > idx->sizes[i] ? size : idx->sizes[i];
		if ((int)(idx->copied[i] * MAX_SCORE / large) >= idx->threshold)
			return 0;
	}
	return 1;
}

int ort_proof_excludes(struct ort_proof_index *idx, const struct object_id *dst)
{
	size_t i, size;
	void *data;
	int excluded;

	if (oidset_contains(&idx->exact, dst))
		return 0;
	if (oidset_contains(&idx->ruled_out, dst))
		return 1;
	if (read_proof_blob(idx->repo, dst, &size, NULL))
		return -1;
	/* Use the size test in estimate_similarity() before inflation. */
	for (i = 0; i < idx->variants; i++) {
		size_t src = idx->sizes[i];
		size_t large = src > size ? src : size;
		size_t small = src < size ? src : size;
		if (size && large * (MAX_SCORE - idx->threshold) >=
			    (large - small) * MAX_SCORE)
			break;
	}
	if (i == idx->variants)
		goto exclude;
	if (size > 32 * 1024 * 1024 ||
	    read_proof_blob(idx->repo, dst, &size, &data))
		return -1;
	excluded = excludes_interpretation(idx, data, size, 0) &&
		(!memchr(data, '\r', size) ||
		 excludes_interpretation(idx, data, size, 1));
	free(data);
	if (!excluded)
		return 0;

exclude:
	/* Filling the memo only costs repeated work on later duplicates. */
	if (oidset_size(&idx->ruled_out) < 65536)
		oidset_insert(&idx->ruled_out, dst);
	return 1;
}
