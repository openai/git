#!/bin/sh

test_description='merge-ort ordered rename search and serial fallback'

. ./test-lib.sh

case $(uname -s) in
Linux|Darwin)
	test_have_prereq LONG_IS_64BIT || skip_all='requires LP64'
	;;
*)
	skip_all='ordered rename search requires Linux or macOS'
	;;
esac
# The workers communicate through shared anonymous mappings.
if test -n "$SANITIZE_ADDRESS$SANITIZE_LEAK" ||
	{ test -f "$GIT_BUILD_DIR/GIT-CFLAGS" &&
	  grep -q -e "-DNO_MMAP" "$GIT_BUILD_DIR/GIT-CFLAGS"; }
then
	skip_all='requires native shared mappings'
fi
test -z "$skip_all" || test_done

test_expect_success 'set up a packed bare repository with competing destinations' '
	test_seq 100 109 >src &&
	git add src &&
	git commit -m base &&
	git branch base &&
	git switch -c topic &&
	echo 110 >>src &&
	git commit -am edit &&

	git switch -c deleted base &&
	git rm src &&
	mkdir bulk &&
	# The first and last of 256 rows belong to different 64-row batches.
	for i in $(test_seq 254)
	do
		echo noise >bulk/file-$i || return 1
	done &&
	git add bulk &&
	git commit -m delete &&

	git switch -c tied &&
	test_seq 200 204 >bulk/a &&
	test_seq 105 109 >>bulk/a &&
	cp bulk/a bulk/z &&
	git add bulk &&
	git commit -m "two 50 percent matches" &&

	git switch -c better deleted &&
	git show tied:bulk/a >near &&
	mkdir bulk/deep &&
	test_seq 300 301 >bulk/deep/far &&
	test_seq 102 109 >>bulk/deep/far &&
	git add near bulk &&
	git commit -m "80 percent match after a weaker match" &&
	git clone --bare --no-local . packed.git &&
	git -C packed.git repack -ad
'

# Compare the tree, conflict stages, messages, diagnostics and exit status.
check_merge () {
	expect_code=$1 &&
	shift &&
	rm -f trace.0 trace.4 &&
	for workers in 0 4
	do
		scan=0 &&
		if test "$workers" = 4
		then
			scan=${scan_workers:-0}
		fi &&
		test_expect_code "$expect_code" env GIT_TRACE2_EVENT_NESTING=20 \
			GIT_TRACE2_EVENT="$PWD/trace.$workers" git -C packed.git \
			-c merge.renameSearchWorkers=$workers \
			-c merge.deletionScanWorkers=$scan \
			merge-tree --messages -z "$@" <"${input:-/dev/null}" \
			>out.$workers 2>err.$workers || return 1
	done &&
	test_cmp_bin out.0 out.4 &&
	test_cmp err.0 err.4 &&
	test_grep ! -E "(compact|lookahead|score)/" trace.0
}

check_edit () {
	tr "\000" "\n" <out.4 >lines &&
	tree=$(sed -n 1p lines) &&
	git show "$1:$2" >expect &&
	echo 110 >>expect &&
	git -C packed.git show "$tree:$2" >actual &&
	test_cmp expect actual
}

test_expect_success 'only protected configuration can enable a search' '
	test_config -C packed.git merge.renameSearchWorkers 4 &&
	rm -f trace &&
	GIT_TRACE2_EVENT_NESTING=20 GIT_TRACE2_EVENT="$PWD/trace" \
		git -C packed.git merge-tree better topic >actual &&
	test_grep ! -E "(compact|lookahead|score)/" trace &&
	test_must_fail git -C packed.git -c merge.renameSearchWorkers=17 \
		merge-tree better topic 2>err &&
	test_grep "must be between 0 and 16" err
'

test_expect_success 'keep the first tied destination in the original row order' '
	(
		GIT_TEST_ORT_SCORE_CHECK=1 &&
		export GIT_TEST_ORT_SCORE_CHECK &&
		check_merge 0 tied topic &&
		test_trace2_data merge lookahead/workers 3 <trace.4 &&
		test_trace2_data merge compact/omitted "[1-9][0-9]*" <trace.4 &&
		test_trace2_data diff score/verify 1 <trace.4 &&
		test_trace2_data diff score/workers 4 <trace.4 &&
		test_trace2_data diff score/rows 256 <trace.4 &&
		test_trace2_data diff score/survivors 2 <trace.4 &&
		check_edit tied bulk/a
	)
'

test_expect_success 'rank a distant match above an earlier weak match on side two' '
	check_merge 0 topic better &&
	test_trace2_data diff score/rows 256 <trace.4 &&
	check_edit better bulk/deep/far
'

test_expect_success 'discard every row below the requested threshold' '
	check_merge 1 -Xfind-renames=51% tied topic &&
	test_trace2_data diff score/survivors 0 <trace.4
'

test_expect_success 'retry with a complete path map when renameLimit prevents restart' '
	test_config -C packed.git merge.renameLimit 1 &&
	check_merge 1 better topic &&
	test_trace2_data merge compact/retry 1 <trace.4 &&
	test_grep "exhaustive rename detection was skipped" err.4
'

test_expect_success 'leave disabled rename detection alone' '
	check_merge 1 -Xno-renames better topic &&
	test_grep ! -E "(compact|lookahead|score)/" trace.4
'

test_expect_success 'emit attribute diagnostics only from the serial retry' '
	test_when_finished "rm -f packed.git/info/attributes" &&
	echo "* invalid@name" >packed.git/info/attributes &&
	check_merge 0 better topic &&
	test_trace2_data diff score/retry 1 <trace.4 &&
	test_grep "attribute" err.4
'

test_expect_success 'a failing score worker cannot flush buffered merge-tree records' '
	(
		# Permit the 1 MiB merge pool but fail the larger span index.
		GIT_FLUSH=0 GIT_ALLOC_LIMIT=1150000 &&
		export GIT_FLUSH GIT_ALLOC_LIMIT &&
		printf "%s\n" "better topic" "deleted topic" >batch &&
		input=batch &&
		check_merge 0 --stdin &&
		test_trace2_data diff score/retry 1 <trace.4
	)
'

# Check the advertised option independently of the trace assertions so
# a broken deletion scan fails the combined test instead of skipping it.
test_lazy_prereq DELETION_SCAN '
	git help -c >config-keys &&
	grep -Fx merge.deletionScanWorkers config-keys
'

test_expect_success DELETION_SCAN 'order candidates only if the deletion scan cannot exclude them' '
	(
		scan_workers=3 &&
		check_merge 1 deleted topic &&
		test_trace2_data merge proof/result proved <trace.4 &&
		test_grep ! "score/rows" trace.4 &&
		check_merge 0 better topic &&
		test_trace2_data merge proof/result "possible match" <trace.4 &&
		test_trace2_data diff score/rows 256 <trace.4
	)
'

test_done
