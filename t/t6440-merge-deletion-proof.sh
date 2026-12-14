#!/bin/sh

test_description='merge-ort deletion proof and fallback to rename detection'

. ./test-lib.sh

# The scan uses fork, shared anonymous mappings and LP64 atomics.
case $(uname -s) in
Linux|Darwin)
	test_have_prereq LONG_IS_64BIT || skip_all='requires LP64'
	;;
*)
	skip_all='deletion probe is only tested on Linux and macOS'
	;;
esac
# The Makefile disables mmap in address and leak sanitizer builds.
if test -n "$SANITIZE_ADDRESS$SANITIZE_LEAK" ||
	{ test -f "$GIT_BUILD_DIR/GIT-CFLAGS" &&
	  grep -q -e "-DNO_MMAP" "$GIT_BUILD_DIR/GIT-CFLAGS"; }
then
	skip_all='requires native shared mappings'
fi
test -z "$skip_all" || test_done

test_expect_success 'set up a packed bare repository with one-sided changes' '
	mkdir old &&
	test_seq 100 109 >src &&
	test_seq 500 509 >old/file &&
	test_seq 700 709 >unrelated &&
	git add src old/file unrelated &&
	git commit -m base &&
	git branch base &&

	git switch -c topic &&
	echo 110 >>src &&
	git commit -am edit &&
	git switch -c renamed &&
	git mv src dst &&
	git commit -m rename &&
	git switch -c tied &&
	cp dst other &&
	git add other &&
	git commit -m "two equally similar destinations" &&
	git switch -c multiple renamed &&
	git mv old/file second &&
	git commit -m "move both deleted files" &&
	git switch -c nested renamed &&
	mkdir old/fresh &&
	git mv dst old/fresh/dst &&
	git commit -m "move into a wholly new subdirectory" &&
	git switch -c with-addition renamed &&
	echo new >old/new &&
	git add old/new &&
	git commit -m "add a file under the removed directory" &&
	git switch -c location base &&
	echo topic >old/new &&
	git add old/new &&
	git commit -m add &&

	git switch -c deletion base &&
	git rm src old/file &&
	mkdir bulk &&
	git mv unrelated bulk/moved &&
	# Force ort to restart with cached renames after an ordinary walk.
	for i in $(test_seq 32)
	do
		echo noise >bulk/file-$i || return 1
	done &&
	git add bulk &&
	git commit -m deletion &&

	git switch -c boundary &&
	test_seq 200 204 >near &&
	test_seq 105 109 >>near &&
	git add near &&
	git commit -m "50 percent match" &&
	git switch -c better &&
	mkdir bulk/remote &&
	test_seq 300 301 >bulk/remote/dst &&
	test_seq 102 109 >>bulk/remote/dst &&
	git add bulk &&
	git commit -m "80 percent match" &&
	git switch -c moved-dir deletion &&
	git show base:old/file >bulk/file &&
	git add bulk/file &&
	git commit -m "move the old directory to bulk" &&
	git clone --bare --no-local . packed.git &&
	git -C packed.git repack -ad
'

# Compare the result tree, conflict stages, messages, stderr and exit status.
check_merge_in () {
	local repo="$1" &&
	shift &&
	rm -f trace &&
	for workers in 0 3
	do
		test_expect_code "$1" env GIT_TRACE2_EVENT_NESTING=10 \
			GIT_TRACE2_EVENT="$PWD/trace" git -C "$repo" \
			-c merge.deletionScanWorkers="$workers" \
			-c merge.renameLimit="${5:-7000}" merge-tree --write-tree \
			--messages "$3" "$4" >out.$workers 2>err.$workers || return 1
	done &&
	test_cmp out.0 out.3 &&
	test_cmp err.0 err.3 &&
	test_trace2_data merge proof/result "$2" <trace &&
	tree=$(sed -n 1p out.3)
}

check_merge () {
	check_merge_in packed.git "$@"
}

test_expect_success 'unrelated exact rename does not prevent proving the deletion' '
	check_merge 1 proved deletion topic
'

test_expect_success 'prove a deletion using a packed alternate' '
	git clone --bare --shared packed.git shared.git &&
	check_merge_in shared.git 1 proved deletion topic
'

test_expect_success 'a loose destination in front of a packed alternate still gets the edit' '
	test_seq 800 801 >dst &&
	test_seq 102 109 >>dst &&
	oid=$(git -C shared.git hash-object -w --stdin <dst) &&
	git ls-tree deletion:bulk >entries &&
	printf "100644 blob %s\tdst\n" "$oid" >>entries &&
	bulk=$(git -C shared.git mktree <entries) &&
	printf "040000 tree %s\tbulk\n" "$bulk" >entries &&
	root=$(git -C shared.git mktree <entries) &&
	target=$(git -C shared.git commit-tree -m move -p base "$root") &&
	check_merge_in shared.git 0 "possible match" "$target" topic &&
	git -C shared.git show "$tree:bulk/dst" >actual &&
	echo 110 >>dst &&
	test_cmp dst actual
'

test_expect_success 'do not bypass a corrupt loose copy in front of a packed alternate' '
	git clone --bare --shared packed.git corrupt.git &&
	oid=$(git rev-parse deletion:bulk/file-1) &&
	path=corrupt.git/objects/$(test_oid_to_path "$oid") &&
	mkdir -p "$(dirname "$path")" &&
	>"$path" &&
	check_merge_in corrupt.git 1 worker deletion topic &&
	test_grep "is empty" err.3
'

test_expect_success 'local configuration cannot opt into worker processes' '
	test_when_finished "git -C packed.git config --unset merge.deletionScanWorkers" &&
	git -C packed.git config merge.deletionScanWorkers 3 &&
	rm -f trace &&
	test_expect_code 1 env GIT_TRACE2_EVENT_NESTING=10 \
		GIT_TRACE2_EVENT="$PWD/trace" git -C packed.git merge-tree \
		deletion topic >actual &&
	test_grep ! "proof/result" trace
'

test_expect_success 'reject worker counts outside the supported range' '
	for n in -1 17
	do
		test_must_fail git -C packed.git -c merge.deletionScanWorkers=$n \
			merge-tree deletion topic 2>err &&
		test_grep "must be between 0 and 16" err || return 1
	done
'

test_expect_success 'a non-bare merge-tree uses ordinary rename detection' '
	rm -f trace &&
	test_expect_code 1 env GIT_TRACE2_EVENT_NESTING=10 \
		GIT_TRACE2_EVENT="$PWD/trace" git -c merge.deletionScanWorkers=3 \
		merge-tree deletion topic >actual &&
	test_grep ! "proof/result" trace
'

test_expect_success 'skip speculative reads with replacement objects or attribute trees' '
	git -C packed.git replace deletion:bulk/file-1 base:src &&
	test_when_finished "git -C packed.git replace -d deletion:bulk/file-1" &&
	# The replacement turns a deletion into a clean rename.
	git -C packed.git merge-tree deletion topic >expect &&
	rm -f trace &&
	GIT_TRACE2_EVENT_NESTING=10 GIT_TRACE2_EVENT="$PWD/trace" \
		git -C packed.git -c merge.deletionScanWorkers=3 \
		merge-tree deletion topic >actual &&
	test_cmp expect actual &&
	test_grep ! "proof/result" trace &&
	rm -f trace &&
	test_expect_code 1 env GIT_TRACE2_EVENT_NESTING=10 \
		GIT_TRACE2_EVENT="$PWD/trace" git -C packed.git \
		--no-replace-objects --attr-source=base \
		-c merge.deletionScanWorkers=3 merge-tree deletion topic &&
	test_grep ! "proof/result" trace
'

test_expect_success 'rank a candidate rename after proving the target deletion' '
	check_merge 1 "proved target" deletion renamed &&
	test_trace2_data merge proof/side_result counted <trace &&
	test_grep "CONFLICT (rename/delete)" out.3
'

test_expect_success 'rank multiple moves with the target on the second side' '
	check_merge 1 "proved target" multiple deletion &&
	test_trace2_data merge proof/sources 2 <trace &&
	test_grep "CONFLICT (rename/delete).*src" out.3 &&
	test_grep "CONFLICT (rename/delete).*old/file" out.3
'

test_expect_success 'leave equally similar candidate destinations to diffcore' '
	check_merge 1 "proved target" deletion tied &&
	test_grep "CONFLICT (rename/delete)" out.3
'

test_expect_success 'fall back when either side may exceed the rename limit' '
	check_merge 1 "rename limit" deletion renamed 1 &&
	check_merge 0 "rename limit" deletion tied 1 &&
	test_grep "exhaustive rename detection was skipped" err.3
'

test_expect_success 'a directory with no rename votes keeps the new file in place' '
	check_merge 0 proved deletion location &&
	test_trace2_data merge proof/location 1 <trace &&
	git -C packed.git cat-file -e "$tree:old/new"
'

test_expect_success 'prove target directory voters before ranking candidate renames' '
	check_merge 1 "proved target" deletion with-addition &&
	test_trace2_data merge proof/location 1 <trace &&
	git -C packed.git cat-file -e "$tree:old/new"
'

test_expect_success 'a real directory vote needs ordinary target detection' '
	check_merge 1 "possible match" moved-dir with-addition &&
	test_grep "CONFLICT (file location)" out.3 &&
	git -C packed.git cat-file -e "$tree:bulk/new"
'

test_expect_success 'a new candidate subtree cannot cast a vote for its removed parent' '
	check_merge 1 "proved target" moved-dir nested &&
	test_trace2_data merge proof/new_candidate_dirs 1 <trace &&
	test_grep "CONFLICT (rename/delete)" out.3 &&
	git -C packed.git cat-file -e "$tree:old/fresh/dst" &&
	check_merge 1 "possible match" moved-dir with-addition
'

test_expect_success 'a deletion can also be on the second side' '
	check_merge 1 proved topic deletion
'

test_expect_success 'a match at the 50 percent boundary receives the edit' '
	check_merge 0 "possible match" boundary topic &&
	git -C packed.git show "$tree:near" >actual &&
	git show boundary:near >expect &&
	echo 110 >>expect &&
	test_cmp expect actual
'

test_expect_success 'a distant edited move beats the nearer match' '
	check_merge 0 "possible match" better topic &&
	git -C packed.git show "$tree:bulk/remote/dst" >actual &&
	git show better:bulk/remote/dst >expect &&
	echo 110 >>expect &&
	test_cmp expect actual
'

test_expect_success 'a small rename limit can prevent the ordinary restart' '
	check_merge 1 "rename limit" deletion topic 1
'

read_attr_batch () {
	GIT_TRACE2_EVENT_NESTING=10 \
	GIT_TRACE2_EVENT="$PWD/trace" git -C packed.git \
		-c merge.deletionScanWorkers="$1" -c core.attributesFile=/dev/stdin \
		merge-tree --stdin \
		--messages -z >out.$1 2>err.$1
}

test_expect_success 'a worker does not read attributes from the merge input pipe' '
	rm -f trace &&
	printf "%s\n" "deletion topic" "deletion topic" | read_attr_batch 0 &&
	printf "%s\n" "deletion topic" "deletion topic" | read_attr_batch 3 &&
	test_grep ! "proof/result" trace &&
	test_cmp_bin out.0 out.3 &&
	test_cmp err.0 err.3
'

test_expect_success 'a worker avoids attributes that alias redirected standard input' '
	rm -f trace &&
	printf "%s\n" "deletion topic" "deletion topic" >batch &&
	read_attr_batch 0 <batch &&
	read_attr_batch 3 <batch &&
	test_grep ! "proof/result" trace &&
	test_cmp_bin out.0 out.3 &&
	test_cmp err.0 err.3
'

test_expect_success 'a failing worker cannot flush buffered merge-tree records' '
	# Permit the 1 MiB merge pool but fail the larger span index allocation.
	printf "%s\n" "deletion topic" "deletion topic" >batch &&
	rm -f trace &&
	for workers in 0 3
	do
		GIT_FLUSH=0 GIT_ALLOC_LIMIT=1150000 \
		GIT_TRACE2_EVENT_NESTING=10 \
		GIT_TRACE2_EVENT="$PWD/trace" git -C packed.git \
			-c merge.deletionScanWorkers="$workers" merge-tree \
			--stdin --messages -z <batch >out.$workers 2>err.$workers ||
			return 1
	done &&
	test_trace2_data merge proof/result worker <trace &&
	test_cmp_bin out.0 out.3 &&
	test_cmp err.0 err.3
'

test_expect_success 'read removed trees even though they cannot supply additions' '
	check_merge 1 proved deletion topic &&
	test_trace2_data merge proof/checked_removed 1 <trace
'

test_expect_success 'preserve an error under a wholly removed directory' '
	missing=$(echo absent | git hash-object --stdin) &&
	printf "040000 tree %s\tchild\n" "$missing" >entries &&
	broken=$(git -C packed.git mktree --missing <entries) &&
	for ref in base topic
	do
		git -C packed.git ls-tree "$ref" >entries &&
		printf "040000 tree %s\tremoved\n" "$broken" >>entries &&
		git -C packed.git mktree <entries >"$ref.tree" || return 1
	done &&
	rm -f trace &&
	for workers in 0 3
	do
		test_expect_code 128 env \
			GIT_TRACE2_EVENT_NESTING=10 GIT_TRACE2_EVENT="$PWD/trace" \
			git -C packed.git -c merge.deletionScanWorkers="$workers" \
			merge-tree --write-tree --messages \
			--merge-base="$(cat base.tree)" deletion "$(cat topic.tree)" \
			>out.$workers 2>err.$workers || return 1
	done &&
	test_trace2_data merge proof/result tree <trace &&
	test_cmp out.0 out.3 &&
	test_cmp err.0 err.3 &&
	test_grep "unable to read tree" err.3
'

test_expect_success 'preserve a non-adjacent file and directory duplicate' '
	blob=$(git rev-parse deletion:bulk/file-1) &&
	dir=$(git rev-parse base:old) &&
	git ls-tree deletion:bulk >entries &&
	printf "100644 blob %s\tdup\n" "$blob" >>entries &&
	printf "100644 blob %s\tdup.ext\n" "$blob" >>entries &&
	printf "040000 tree %s\tdup\n" "$dir" >>entries &&
	broken=$(git -C packed.git mktree <entries) &&
	printf "040000 tree %s\tbulk\n" "$broken" >entries &&
	target=$(git -C packed.git mktree <entries) &&
	rm -f trace &&
	for workers in 0 3
	do
		test_expect_code 128 env \
			GIT_TRACE2_EVENT_NESTING=10 GIT_TRACE2_EVENT="$PWD/trace" \
			git -C packed.git -c merge.deletionScanWorkers="$workers" \
			merge-tree --merge-base=base "$target" topic \
			>out.$workers 2>err.$workers || return 1
	done &&
	test_trace2_data merge proof/result tree <trace &&
	test_cmp out.0 out.3 &&
	test_cmp err.0 err.3 &&
	test_grep "duplicate entries" err.3
'

test_done
