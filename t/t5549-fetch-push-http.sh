#!/bin/sh

test_description='fetch/push functionality using the HTTP protocol'

GIT_TEST_DEFAULT_INITIAL_BRANCH_NAME=main
export GIT_TEST_DEFAULT_INITIAL_BRANCH_NAME

. ./test-lib.sh
. "$TEST_DIRECTORY"/lib-httpd.sh
start_httpd

SERVER="$HTTPD_DOCUMENT_ROOT_PATH/server"
URI="$HTTPD_URL/smart/server"

grep_wrote () {
	object_count=$1
	file_name=$2
	grep 'write_pack_file/wrote.*"value":"'$1'"' $2
}

setup_client_and_server () {
	git init client &&
	test_when_finished 'rm -rf client' &&
	test_commit -C client first_commit &&
	test_commit -C client second_commit &&

	git init "$SERVER" &&
	test_when_finished 'rm -rf "$SERVER"' &&
	test_config -C "$SERVER" http.receivepack true &&
	test_commit -C "$SERVER" unrelated_commit &&
	git -C client push "$URI" first_commit:refs/remotes/origin/first_commit &&
	git -C "$SERVER" config receive.hideRefs refs/remotes/origin/first_commit
}

test_expect_success 'push without negotiation (for comparing object counts with the next test)' '
	setup_client_and_server &&

	GIT_TRACE2_EVENT="$(pwd)/event" git -C client -c protocol.version=2 \
		push "$URI" refs/heads/main:refs/remotes/origin/main &&
	test_when_finished "rm -f event" &&
	grep_wrote 6 event # 2 commits, 2 trees, 2 blobs
'

test_expect_success 'push with negotiation' '
	setup_client_and_server &&

	GIT_TRACE2_EVENT="$(pwd)/event" git -C client -c protocol.version=2 -c push.negotiate=1 \
		push "$URI" refs/heads/main:refs/remotes/origin/main &&
	test_when_finished "rm -f event" &&
	grep_wrote 3 event # 1 commit, 1 tree, 1 blob
'

setup_session_push () {
	setup_client_and_server &&
	git -C client remote add origin "$HTTPD_URL/pando-session/server" &&
	git -C client update-ref refs/remotes/origin/master first_commit &&
	test_commit_bulk -C client --id=private 16
}

first_negotiation_round () {
	awk '/fetch> command=fetch/ { in_round=1 }
		in_round { print }
		in_round && /fetch< (ACK|NAK)/ { exit }' "$1"
}

test_expect_success 'push include reaches first negotiation round through a session redirect' '
	setup_session_push &&
	base=$(git -C client rev-parse refs/remotes/origin/master) &&
	saved=$(git -C client rev-parse second_commit) &&
	tip=$(git -C client rev-parse HEAD) &&
	git -C client config remote.origin.negotiationInclude second_commit &&
	test_when_finished "rm -f packet curl first-round" &&
	GIT_TRACE_PACKET="$PWD/packet" GIT_TRACE_CURL="$PWD/curl" \
		git -C client -c protocol.version=2 \
		-c fetch.negotiationAlgorithm=consecutive -c push.negotiate=false \
		push --negotiation-include="refs/remotes/origin/master^{commit}" \
		origin HEAD:refs/heads/session-topic &&
	first_negotiation_round packet >first-round &&
	test_grep "fetch> have $tip" first-round &&
	test_grep "fetch> have $base" first-round &&
	test_grep ! "fetch> have $saved" first-round &&
	test_grep "fetch< ACK $base" first-round &&
	test_grep "GET /pando-session/server/info/refs?service=git-receive-pack" curl &&
	test_grep "GET /pando-session/server;git-session=test/info/refs?service=git-receive-pack" curl &&
	test_grep "POST /pando-session/server;git-session=test/git-upload-pack" curl &&
	test_grep "POST /pando-session/server;git-session=test/git-receive-pack" curl &&
	test "$tip" = "$(git -C "$SERVER" rev-parse refs/heads/session-topic)"
'

test_expect_success 'skipping accepts an included HAVE outside the pushed history' '
	setup_session_push &&
	git -C client checkout -b ahead first_commit &&
	test_commit -C client advanced &&
	git -C client push "$URI" ahead:refs/remotes/origin/advanced &&
	git -C client update-ref refs/remotes/origin/master ahead &&
	master=$(git -C client rev-parse ahead) &&
	GIT_TRACE_PACKET="$PWD/skipping.packet" git -C client \
		-c protocol.version=2 -c fetch.negotiationAlgorithm=skipping \
		push --negotiation-include=refs/remotes/origin/master \
		origin main:refs/heads/topic 2>skipping.err &&
	test_grep "fetch< ACK $master" skipping.packet &&
	test_grep ! "push negotiation failed" skipping.err
'

test_expect_success 'a session push finds shared topic history beyond the in-vain limit' '
	setup_session_push &&
	git -C "$SERVER" config receive.autogc false &&
	git -C client config gc.auto 0 &&
	test_commit_bulk -C client --id=long 1200 &&
	shared=$(git -C client rev-parse HEAD~800) &&
	git -C client push "$URI" "$shared:refs/heads/shared" &&
	git -C "$SERVER" config --add receive.hideRefs refs/heads/shared &&
	GIT_TRACE2_EVENT="$PWD/long.event" GIT_TRACE_PACKET="$PWD/long.packet" \
		git -C client -c protocol.version=2 -c core.commitGraph=false \
		-c fetch.negotiationAlgorithm=consecutive \
		push --negotiation-include=refs/remotes/origin/master \
		origin HEAD:refs/heads/topic 2>long.err &&
	test_grep ! "push negotiation failed" long.err &&
	test_grep "fetch< ACK $shared" long.packet &&
	grep_wrote 2400 long.event
'

test_expect_success 'saved push include reaches a redirected HTTP negotiation' '
	setup_session_push &&
	base=$(git -C client rev-parse refs/remotes/origin/master) &&
	git -C client config remote.origin.negotiationInclude \
		"refs/remotes/origin/master^{commit}" &&
	test_when_finished "rm -f packet first-round" &&
	GIT_TRACE_PACKET="$PWD/packet" git -C client \
		-c protocol.version=2 -c push.negotiate=true \
		push origin HEAD:refs/heads/configured-topic &&
	first_negotiation_round packet >first-round &&
	test_grep "fetch> have $base" first-round &&
	test_grep "fetch< ACK $base" first-round
'

test_expect_success 'push negotiation tip and restrict replace the default traversal roots' '
	setup_session_push &&
	base=$(git -C client rev-parse first_commit) &&
	second=$(git -C client rev-parse second_commit) &&
	tip=$(git -C client rev-parse HEAD) &&
	test_when_finished "rm -f packet first-round" &&
	GIT_TRACE_PACKET="$PWD/packet" git -C client -c protocol.version=2 \
		push --negotiation-tip=first_commit \
		--negotiation-restrict=second_commit \
		origin HEAD:refs/heads/restricted-topic &&
	first_negotiation_round packet >first-round &&
	test_grep "fetch> have $base" first-round &&
	test_grep "fetch> have $second" first-round &&
	test_grep ! "fetch> have $tip" first-round
'

test_expect_success 'deletion with a saved include does not start negotiation' '
	setup_session_push &&
	git -C client push "$URI" first_commit:refs/heads/to-delete &&
	git -C client config remote.origin.negotiationInclude first_commit &&
	test_when_finished "rm -f delete.trace" &&
	GIT_TRACE2_EVENT="$PWD/delete.trace" git -C client \
		-c protocol.version=2 -c push.negotiate=true \
		push origin :refs/heads/to-delete &&
	test_grep ! "negotiate-only" delete.trace &&
	test_must_fail git -C "$SERVER" show-ref --verify refs/heads/to-delete
'

test_expect_success 'push with negotiation proceeds anyway even if negotiation fails' '
	setup_client_and_server &&

	# Use protocol v0 to make negotiation fail (because protocol v0 does
	# not support the "wait-for-done" capability, which is required for
	# push negotiation)
	GIT_TEST_PROTOCOL_VERSION=0 GIT_TRACE2_EVENT="$(pwd)/event" git -C client -c push.negotiate=1 \
		push "$URI" refs/heads/main:refs/remotes/origin/main 2>err &&
	test_when_finished "rm -f event" &&
	grep_wrote 6 event && # 2 commits, 2 trees, 2 blobs

	cat >warning-expect <<-EOF &&
	warning: --negotiate-only requires protocol v2
	warning: push negotiation failed; proceeding anyway with push
EOF
	grep warning: err >warning-actual &&
	test_cmp warning-expect warning-actual
'

test_done
