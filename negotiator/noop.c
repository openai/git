#include "git-compat-util.h"
#include "noop.h"
#include "../commit.h"
#include "../fetch-negotiator.h"
#include "../oidset.h"

struct noop_data {
	struct oidset sent;
	struct oidset acked;
};

static void known_common(struct fetch_negotiator *n UNUSED,
			 struct commit *c UNUSED)
{
	/* do nothing */
}

static void add_tip(struct fetch_negotiator *n UNUSED,
		    struct commit *c UNUSED)
{
	/* do nothing */
}

static const struct object_id *next(struct fetch_negotiator *n UNUSED)
{
	return NULL;
}

static int ack(struct fetch_negotiator *n, struct commit *c)
{
	struct noop_data *data = n->data;

	if (!data || !oidset_contains(&data->sent, &c->object.oid))
		BUG("ack for a commit not sent by the noop negotiator");
	return oidset_insert(&data->acked, &c->object.oid);
}

static void have_sent(struct fetch_negotiator *n, struct commit *c)
{
	struct noop_data *data = n->data;

	if (!data)
		n->data = data = xcalloc(1, sizeof(*data));
	oidset_insert(&data->sent, &c->object.oid);
}

static void release(struct fetch_negotiator *n)
{
	struct noop_data *data = n->data;

	if (!data)
		return;
	oidset_clear(&data->sent);
	oidset_clear(&data->acked);
	FREE_AND_NULL(n->data);
}

void noop_negotiator_init(struct fetch_negotiator *negotiator)
{
	negotiator->known_common = known_common;
	negotiator->add_tip = add_tip;
	negotiator->next = next;
	negotiator->ack = ack;
	negotiator->have_sent = have_sent;
	negotiator->release = release;
	negotiator->limit_work = 0;
	negotiator->data = NULL;
}
