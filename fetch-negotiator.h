#ifndef FETCH_NEGOTIATOR_H
#define FETCH_NEGOTIATOR_H

struct commit;
struct repository;

#define FETCH_NEGOTIATION_INVALID_RESTRICT 2
#define FETCH_NEGOTIATION_INVALID_INCLUDE 3
#define FETCH_NEGOTIATION_MAX_ROOTS 4096

/*
 * An object that supplies the information needed to negotiate the contents of
 * the to-be-sent packfile during a fetch.
 *
 * To set up the negotiator, call fetch_negotiator_init(), then known_common()
 * (0 or more times), then add_tip() (0 or more times).
 *
 * Then, when "have" lines are required, call next(). Call ack() to report what
 * the server tells us.
 *
 * Once negotiation is done, call release(). The negotiator then cannot be used
 * (unless reinitialized with fetch_negotiator_init()).
 */
struct fetch_negotiator {
	/*
	 * Before negotiation starts, indicate that the server is known to have
	 * this commit.
	 */
	void (*known_common)(struct fetch_negotiator *, struct commit *);

	/*
	 * Once this function is invoked, known_common() cannot be invoked any
	 * more.
	 *
	 * Indicate that this commit and all its ancestors are to be checked
	 * for commonality with the server.
	 */
	void (*add_tip)(struct fetch_negotiator *, struct commit *);

	/*
	 * Once this function is invoked, known_common() and add_tip() cannot
	 * be invoked any more.
	 *
	 * Return the next commit that the client should send as a "have" line.
	 */
	const struct object_id *(*next)(struct fetch_negotiator *);

	/*
	 * Inform the negotiator that the server has the given commit. This
	 * method must only be called on commits returned by next() or recorded
	 * by have_sent().
	 */
	int (*ack)(struct fetch_negotiator *, struct commit *);

	/*
	 * Inform the negotiator that this commit has already been sent as
	 * a "have" line outside of the negotiator's control. The negotiator
	 * should avoid outputting it from next(). Sending the commit does not
	 * mean that the server has it; only an ACK establishes that fact.
	 */
	void (*have_sent)(struct fetch_negotiator *, struct commit *);

	void (*release)(struct fetch_negotiator *);

	/* internal use */
	void *data;
	unsigned int work_left;
	unsigned limit_work : 1;
};

static inline int fetch_negotiator_work(struct fetch_negotiator *negotiator)
{
	if (!negotiator->limit_work)
		return 1;
	if (!negotiator->work_left)
		return 0;
	negotiator->work_left--;
	return 1;
}

/*
 * Initialize a negotiator based on the repository settings.
 */
void fetch_negotiator_init(struct repository *r,
			   struct fetch_negotiator *negotiator);

/*
 * Initialize a noop negotiator.
 */
void fetch_negotiator_init_noop(struct fetch_negotiator *negotiator);

#endif
