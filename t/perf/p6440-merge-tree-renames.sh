#!/bin/sh

test_description='rename discovery when one side loses an edited file'
. ./perf-lib.sh

test_perf_fresh_repo

emit_additions () {
	awk '{
		print "M 100644 inline bulk/dir" $1 "/file"
		print "data 40"
		printf "%040d\n", $1
	}'
}

# Make the trees and blobs distinct, and keep every addition within the
# size bounds for inexact detection. The only possible match is distant.
test_expect_success 'pack a bare repository with 12000 changed directories' '
	git init --bare repo.git &&
	test_seq 100 109 >original &&
	test_seq 100 110 >edited &&
	test_seq 900 901 >moved &&
	test_seq 102 109 >>moved &&
	orig=$(git -C repo.git hash-object -w ../original) &&
	edit=$(git -C repo.git hash-object -w ../edited) &&
	move=$(git -C repo.git hash-object -w ../moved) &&
	cat >input <<-EOF &&
	commit refs/heads/base
	committer A <a@example.com> 1234567890 +0000
	data 4
	base
	M 100644 $orig src

	commit refs/heads/topic
	committer A <a@example.com> 1234567891 +0000
	data 4
	edit
	from refs/heads/base
	M 100644 $edit src

	commit refs/heads/deleted
	committer A <a@example.com> 1234567892 +0000
	data 6
	delete
	from refs/heads/base
	D src
	EOF
	test_seq 12000 | emit_additions >>input &&
	cat >>input <<-EOF &&

	commit refs/heads/renamed
	committer A <a@example.com> 1234567893 +0000
	data 4
	move
	from refs/heads/deleted
	M 100644 $move bulk/last/dst

	done
	EOF
	git -C repo.git fast-import --quiet <input &&
	git -C repo.git repack -ad &&
	test_expect_code 1 git -C repo.git merge-tree deleted topic &&
	git -C repo.git merge-tree renamed topic
'

# Older binaries silently ignore unknown -c settings. Only time the
# worker configurations advertised by the binary under test.
test_lazy_prereq DELETION_SCAN '
	git help -c >config-keys &&
	grep -Fx merge.deletionScanWorkers config-keys
'

test_lazy_prereq RENAME_SEARCH '
	git help -c >config-keys &&
	grep -Fx merge.renameSearchWorkers config-keys
'

for scan in 0 4
do
	for search in 0 4
	do
		label="scan=$scan search=$search"
		case "$scan,$search" in
		0,0) prereq= ;;
		0,*) prereq=RENAME_SEARCH ;;
		*,0) prereq=DELETION_SCAN ;;
		*) prereq=DELETION_SCAN,RENAME_SEARCH ;;
		esac
		test_perf "edit/delete with $label" --prereq "$prereq" "
			git -C repo.git -c merge.deletionScanWorkers=$scan \
				-c merge.renameSearchWorkers=$search \
				merge-tree deleted topic >/dev/null ||
			test \$? = 1
		"

		test_perf "edit/rename with $label" --prereq "$prereq" "
			git -C repo.git -c merge.deletionScanWorkers=$scan \
				-c merge.renameSearchWorkers=$search \
				merge-tree renamed topic >/dev/null
		"
	done
done

test_expect_success 'read packed objects through an alternate' '
	git clone --bare --shared repo.git shared.git
'

for workers in 0 4
do
	test_perf "edit/delete with a packed alternate and $workers deletion workers" "
		git -C shared.git -c merge.deletionScanWorkers=$workers \
			merge-tree deleted topic >/dev/null ||
		test \$? = 1
	"
done

test_done
