#!/bin/sh

test_description='test git wire-protocol version 2'

TEST_NO_CREATE_REPO=1

GIT_TEST_DEFAULT_INITIAL_BRANCH_NAME=main
export GIT_TEST_DEFAULT_INITIAL_BRANCH_NAME

. ./test-lib.sh

# Test protocol v2 with 'git://' transport
#
. "$TEST_DIRECTORY"/lib-git-daemon.sh
start_git_daemon --export-all --enable=receive-pack
daemon_parent=$GIT_DAEMON_DOCUMENT_ROOT_PATH/parent

test_expect_success 'create repo to be served by git-daemon' '
	git init "$daemon_parent" &&
	test_commit -C "$daemon_parent" one
'

test_expect_success 'list refs with git:// using protocol v2' '
	test_when_finished "rm -f log" &&

	GIT_TRACE_PACKET="$(pwd)/log" git -c protocol.version=2 \
		ls-remote --symref "$GIT_DAEMON_URL/parent" >actual &&

	# Client requested to use protocol v2
	test_grep "ls-remote> .*\\\0\\\0version=2\\\0$" log &&
	# Server responded using protocol v2
	test_grep "ls-remote< version 2" log &&

	git ls-remote --symref "$GIT_DAEMON_URL/parent" >expect &&
	test_cmp expect actual
'

test_expect_success 'ref advertisement is filtered with ls-remote using protocol v2' '
	test_when_finished "rm -f log" &&

	GIT_TRACE_PACKET="$(pwd)/log" git -c protocol.version=2 \
		ls-remote "$GIT_DAEMON_URL/parent" main >actual &&

	cat >expect <<-EOF &&
	$(git -C "$daemon_parent" rev-parse refs/heads/main)$(printf "\t")refs/heads/main
	EOF

	test_cmp expect actual
'

test_expect_success 'clone with git:// using protocol v2' '
	test_when_finished "rm -f log" &&

	GIT_TRACE_PACKET="$(pwd)/log" git -c protocol.version=2 \
		clone "$GIT_DAEMON_URL/parent" daemon_child &&

	git -C daemon_child log -1 --format=%s >actual &&
	git -C "$daemon_parent" log -1 --format=%s >expect &&
	test_cmp expect actual &&

	# Client requested to use protocol v2
	test_grep "clone> .*\\\0\\\0version=2\\\0$" log &&
	# Server responded using protocol v2
	test_grep "clone< version 2" log
'

test_expect_success 'fetch with git:// using protocol v2' '
	test_when_finished "rm -f log" &&

	test_commit -C "$daemon_parent" two &&

	GIT_TRACE_PACKET="$(pwd)/log" git -C daemon_child -c protocol.version=2 \
		fetch &&

	git -C daemon_child log -1 --format=%s origin/main >actual &&
	git -C "$daemon_parent" log -1 --format=%s >expect &&
	test_cmp expect actual &&

	# Client requested to use protocol v2
	test_grep "fetch> .*\\\0\\\0version=2\\\0$" log &&
	# Server responded using protocol v2
	test_grep "fetch< version 2" log
'

test_expect_success 'fetch by hash without tag following with protocol v2 does not list refs' '
	test_when_finished "rm -f log" &&

	test_commit -C "$daemon_parent" two_a &&
	git -C "$daemon_parent" rev-parse two_a >two_a_hash &&

	GIT_TRACE_PACKET="$(pwd)/log" git -C daemon_child -c protocol.version=2 \
		fetch --no-tags origin $(cat two_a_hash) &&

	test_grep "fetch< version 2" log &&
	test_grep ! "fetch> command=ls-refs" log
'

test_expect_success 'pull with git:// using protocol v2' '
	test_when_finished "rm -f log" &&

	GIT_TRACE_PACKET="$(pwd)/log" git -C daemon_child -c protocol.version=2 \
		pull &&

	git -C daemon_child log -1 --format=%s >actual &&
	git -C "$daemon_parent" log -1 --format=%s >expect &&
	test_cmp expect actual &&

	# Client requested to use protocol v2
	test_grep "fetch> .*\\\0\\\0version=2\\\0$" log &&
	# Server responded using protocol v2
	test_grep "fetch< version 2" log
'

test_expect_success 'push with git:// and a config of v2 does not request v2' '
	test_when_finished "rm -f log" &&

	# Till v2 for push is designed, make sure that if a client has
	# protocol.version configured to use v2, that the client instead falls
	# back and uses v0.

	test_commit -C daemon_child three &&

	# Push to another branch, as the target repository has the
	# main branch checked out and we cannot push into it.
	GIT_TRACE_PACKET="$(pwd)/log" git -C daemon_child -c protocol.version=2 \
		push origin HEAD:client_branch &&

	git -C daemon_child log -1 --format=%s >actual &&
	git -C "$daemon_parent" log -1 --format=%s client_branch >expect &&
	test_cmp expect actual &&

	# Client requested to use protocol v2
	test_grep ! "push> .*\\\0\\\0version=2\\\0$" log &&
	# Server responded using protocol v2
	test_grep ! "push< version 2" log
'

stop_git_daemon

# Test protocol v2 with 'file://' transport
#
test_expect_success 'create repo to be served by file:// transport' '
	git init file_parent &&
	test_commit -C file_parent one
'

test_expect_success 'list refs with file:// using protocol v2' '
	test_when_finished "rm -f log" &&

	GIT_TRACE_PACKET="$(pwd)/log" git -c protocol.version=2 \
		ls-remote --symref "file://$(pwd)/file_parent" >actual &&

	# Server responded using protocol v2
	test_grep "ls-remote< version 2" log &&

	git ls-remote --symref "file://$(pwd)/file_parent" >expect &&
	test_cmp expect actual
'

test_expect_success 'ref advertisement is filtered with ls-remote using protocol v2' '
	test_when_finished "rm -f log" &&

	GIT_TRACE_PACKET="$(pwd)/log" git -c protocol.version=2 \
		ls-remote "file://$(pwd)/file_parent" main >actual &&

	cat >expect <<-EOF &&
	$(git -C file_parent rev-parse refs/heads/main)$(printf "\t")refs/heads/main
	EOF

	test_cmp expect actual
'

test_expect_success 'server-options are sent when using ls-remote' '
	test_when_finished "rm -f log" &&

	GIT_TRACE_PACKET="$(pwd)/log" git -c protocol.version=2 \
		ls-remote -o hello -o world "file://$(pwd)/file_parent" main >actual &&

	cat >expect <<-EOF &&
	$(git -C file_parent rev-parse refs/heads/main)$(printf "\t")refs/heads/main
	EOF

	test_cmp expect actual &&
	test_grep "server-option=hello" log &&
	test_grep "server-option=world" log
'

test_expect_success 'server-options from configuration are used by ls-remote' '
	test_when_finished "rm -rf log myclone" &&
	git clone "file://$(pwd)/file_parent" myclone &&
	cat >expect <<-EOF &&
	$(git -C file_parent rev-parse refs/heads/main)$(printf "\t")refs/heads/main
	EOF

	# Default server options from configuration are used
	git -C myclone config --add remote.origin.serverOption foo &&
	git -C myclone config --add remote.origin.serverOption bar &&
	GIT_TRACE_PACKET="$(pwd)/log" git -C myclone -c protocol.version=2 \
		ls-remote origin main >actual &&
	test_cmp expect actual &&
	test_grep "ls-remote> server-option=foo" log &&
	test_grep "ls-remote> server-option=bar" log &&
	rm -f log &&

	# Empty value of remote.<name>.serverOption clears the list
	git -C myclone config --add remote.origin.serverOption "" &&
	git -C myclone config --add remote.origin.serverOption tar &&
	GIT_TRACE_PACKET="$(pwd)/log" git -C myclone -c protocol.version=2 \
		ls-remote origin main >actual &&
	test_cmp expect actual &&
	test_grep "ls-remote> server-option=tar" log &&
	test_grep ! "ls-remote> server-option=foo" log &&
	test_grep ! "ls-remote> server-option=bar" log &&
	rm -f log &&

	# Server option from command line overrides those from configuration
	GIT_TRACE_PACKET="$(pwd)/log" git -C myclone -c protocol.version=2 \
		ls-remote -o hello -o world origin main >actual &&
	test_cmp expect actual &&
	test_grep "ls-remote> server-option=hello" log &&
	test_grep "ls-remote> server-option=world" log &&
	test_grep ! "ls-remote> server-option=tar" log
'

test_expect_success 'warn if using server-option with ls-remote with legacy protocol' '
	test_must_fail env GIT_TEST_PROTOCOL_VERSION=0 git -c protocol.version=0 \
		ls-remote -o hello -o world "file://$(pwd)/file_parent" main 2>err &&

	test_grep "see protocol.version in" err &&
	test_grep "server options require protocol version 2 or later" err
'

test_expect_success 'clone with file:// using protocol v2' '
	test_when_finished "rm -f log" &&

	GIT_TRACE_PACKET="$(pwd)/log" git -c protocol.version=2 \
		clone "file://$(pwd)/file_parent" file_child &&

	git -C file_child log -1 --format=%s >actual &&
	git -C file_parent log -1 --format=%s >expect &&
	test_cmp expect actual &&

	# Server responded using protocol v2
	test_grep "clone< version 2" log &&

	# Client sent ref-prefixes to filter the ref-advertisement
	test_grep "ref-prefix HEAD" log &&
	test_grep "ref-prefix refs/heads/" log &&
	test_grep "ref-prefix refs/tags/" log
'

test_expect_success 'clone of empty repo propagates name of default branch' '
	test_when_finished "rm -rf file_empty_parent file_empty_child" &&

	GIT_TEST_DEFAULT_INITIAL_BRANCH_NAME= \
	git -c init.defaultBranch=mydefaultbranch init file_empty_parent &&

	GIT_TEST_DEFAULT_INITIAL_BRANCH_NAME= \
	git -c init.defaultBranch=main -c protocol.version=2 \
		clone "file://$(pwd)/file_empty_parent" file_empty_child &&
	echo refs/heads/mydefaultbranch >expect &&
	git -C file_empty_child symbolic-ref HEAD >actual &&
	test_cmp expect actual
'

test_expect_success '...but not if explicitly forbidden by config' '
	test_when_finished "rm -rf file_empty_parent file_empty_child" &&

	GIT_TEST_DEFAULT_INITIAL_BRANCH_NAME= \
	git -c init.defaultBranch=mydefaultbranch init file_empty_parent &&
	test_config -C file_empty_parent lsrefs.unborn ignore &&

	GIT_TEST_DEFAULT_INITIAL_BRANCH_NAME= \
	git -c init.defaultBranch=main -c protocol.version=2 \
		clone "file://$(pwd)/file_empty_parent" file_empty_child &&
	echo refs/heads/main >expect &&
	git -C file_empty_child symbolic-ref HEAD >actual &&
	test_cmp expect actual
'

test_expect_success 'bare clone propagates empty default branch' '
	test_when_finished "rm -rf file_empty_parent file_empty_child.git" &&

	GIT_TEST_DEFAULT_INITIAL_BRANCH_NAME= \
	git -c init.defaultBranch=mydefaultbranch init file_empty_parent &&

	GIT_TEST_DEFAULT_INITIAL_BRANCH_NAME= \
	git -c init.defaultBranch=main -c protocol.version=2 \
		clone --bare \
		"file://$(pwd)/file_empty_parent" file_empty_child.git &&
	echo "refs/heads/mydefaultbranch" >expect &&
	git -C file_empty_child.git symbolic-ref HEAD >actual &&
	test_cmp expect actual
'

test_expect_success 'clone propagates unborn HEAD from non-empty repo' '
	test_when_finished "rm -rf file_unborn_parent file_unborn_child" &&

	git init file_unborn_parent &&
	(
		cd file_unborn_parent &&
		git checkout -b branchwithstuff &&
		test_commit --no-tag stuff &&
		git symbolic-ref HEAD refs/heads/mydefaultbranch
	) &&

	GIT_TEST_DEFAULT_INITIAL_BRANCH_NAME= \
	git -c init.defaultBranch=main -c protocol.version=2 \
		clone "file://$(pwd)/file_unborn_parent" \
		file_unborn_child 2>stderr &&
	echo "refs/heads/mydefaultbranch" >expect &&
	git -C file_unborn_child symbolic-ref HEAD >actual &&
	test_cmp expect actual &&
	test_grep "warning: remote HEAD refers to nonexistent ref" stderr
'

test_expect_success 'clone propagates object-format from empty repo' '
	test_when_finished "rm -fr src256 dst256" &&

	echo sha256 >expect &&
	git init --object-format=sha256 src256 &&
	git clone src256 dst256 &&
	git -C dst256 rev-parse --show-object-format >actual &&

	test_cmp expect actual
'

test_expect_success 'bare clone propagates unborn HEAD from non-empty repo' '
	test_when_finished "rm -rf file_unborn_parent file_unborn_child.git" &&

	git init file_unborn_parent &&
	(
		cd file_unborn_parent &&
		git checkout -b branchwithstuff &&
		test_commit --no-tag stuff &&
		git symbolic-ref HEAD refs/heads/mydefaultbranch
	) &&

	GIT_TEST_DEFAULT_INITIAL_BRANCH_NAME= \
	git -c init.defaultBranch=main -c protocol.version=2 \
		clone --bare "file://$(pwd)/file_unborn_parent" \
		file_unborn_child.git 2>stderr &&
	echo "refs/heads/mydefaultbranch" >expect &&
	git -C file_unborn_child.git symbolic-ref HEAD >actual &&
	test_cmp expect actual &&
	test_grep ! "warning:" stderr
'

test_expect_success 'defaulted HEAD uses remote branch if available' '
	test_when_finished "rm -rf file_unborn_parent file_unborn_child" &&

	git init file_unborn_parent &&
	(
		cd file_unborn_parent &&
		git config lsrefs.unborn ignore &&
		git checkout -b branchwithstuff &&
		test_commit --no-tag stuff &&
		git symbolic-ref HEAD refs/heads/mydefaultbranch
	) &&

	GIT_TEST_DEFAULT_INITIAL_BRANCH_NAME= \
	git -c init.defaultBranch=branchwithstuff -c protocol.version=2 \
		clone "file://$(pwd)/file_unborn_parent" \
		file_unborn_child 2>stderr &&
	echo "refs/heads/branchwithstuff" >expect &&
	git -C file_unborn_child symbolic-ref HEAD >actual &&
	test_cmp expect actual &&
	test_path_is_file file_unborn_child/stuff.t &&
	test_grep ! "warning:" stderr
'

test_expect_success 'fetch with file:// using protocol v2' '
	test_when_finished "rm -f log" &&

	test_commit -C file_parent two &&

	GIT_TRACE_PACKET="$(pwd)/log" git -C file_child -c protocol.version=2 \
		fetch origin &&

	git -C file_child log -1 --format=%s origin/main >actual &&
	git -C file_parent log -1 --format=%s >expect &&
	test_cmp expect actual &&

	# Server responded using protocol v2
	test_grep "fetch< version 2" log
'

test_expect_success 'ref advertisement is filtered during fetch using protocol v2' '
	test_when_finished "rm -f log" &&

	test_commit -C file_parent three &&
	git -C file_parent branch unwanted-branch three &&

	GIT_TRACE_PACKET="$(pwd)/log" git -C file_child -c protocol.version=2 \
		fetch origin main &&

	git -C file_child log -1 --format=%s origin/main >actual &&
	git -C file_parent log -1 --format=%s >expect &&
	test_cmp expect actual &&

	test_grep "refs/heads/main" log &&
	test_grep ! "refs/heads/unwanted-branch" log
'

test_expect_success 'server-options are sent when fetching' '
	test_when_finished "rm -f log" &&

	test_commit -C file_parent four &&

	GIT_TRACE_PACKET="$(pwd)/log" git -C file_child -c protocol.version=2 \
		fetch -o hello -o world origin main &&

	git -C file_child log -1 --format=%s origin/main >actual &&
	git -C file_parent log -1 --format=%s >expect &&
	test_cmp expect actual &&

	test_grep "server-option=hello" log &&
	test_grep "server-option=world" log
'

test_expect_success 'server-options are sent when fetch multiple remotes' '
	test_when_finished "rm -f log server_options_sent" &&
	git clone "file://$(pwd)/file_parent" child_multi_remotes &&
	git -C child_multi_remotes remote add another "file://$(pwd)/file_parent" &&
	GIT_TRACE_PACKET="$(pwd)/log" git -C child_multi_remotes -c protocol.version=2 \
		fetch -o hello --all &&
	grep "fetch> server-option=hello" log >server_options_sent &&
	test_line_count = 2 server_options_sent
'

test_expect_success 'server-options from configuration are used by git-fetch' '
	test_when_finished "rm -rf log myclone" &&
	git clone "file://$(pwd)/file_parent" myclone &&
	git -C file_parent log -1 --format=%s >expect &&

	# Default server options from configuration are used
	git -C myclone config --add remote.origin.serverOption foo &&
	git -C myclone config --add remote.origin.serverOption bar &&
	GIT_TRACE_PACKET="$(pwd)/log" git -C myclone -c protocol.version=2 \
		fetch origin main &&
	git -C myclone log -1 --format=%s origin/main >actual &&
	test_cmp expect actual &&
	test_grep "fetch> server-option=foo" log &&
	test_grep "fetch> server-option=bar" log &&
	rm -f log &&

	# Empty value of remote.<name>.serverOption clears the list
	git -C myclone config --add remote.origin.serverOption "" &&
	git -C myclone config --add remote.origin.serverOption tar &&
	GIT_TRACE_PACKET="$(pwd)/log" git -C myclone -c protocol.version=2 \
		fetch origin main &&
	git -C myclone log -1 --format=%s origin/main >actual &&
	test_cmp expect actual &&
	test_grep "fetch> server-option=tar" log &&
	test_grep ! "fetch> server-option=foo" log &&
	test_grep ! "fetch> server-option=bar" log &&
	rm -f log &&

	# Server option from command line overrides those from configuration
	GIT_TRACE_PACKET="$(pwd)/log" git -C myclone -c protocol.version=2 \
		fetch -o hello -o world origin main &&
	git -C myclone log -1 --format=%s origin/main >actual &&
	test_cmp expect actual &&
	test_grep "fetch> server-option=hello" log &&
	test_grep "fetch> server-option=world" log &&
	test_grep ! "fetch> server-option=tar" log
'

test_expect_success 'warn if using server-option with fetch with legacy protocol' '
	test_when_finished "rm -rf temp_child" &&

	git init temp_child &&

	test_must_fail env GIT_TEST_PROTOCOL_VERSION=0 git -C temp_child -c protocol.version=0 \
		fetch -o hello -o world "file://$(pwd)/file_parent" main 2>err &&

	test_grep "see protocol.version in" err &&
	test_grep "server options require protocol version 2 or later" err
'

test_expect_success 'server-options are sent when cloning' '
	test_when_finished "rm -rf log myclone" &&

	GIT_TRACE_PACKET="$(pwd)/log" git -c protocol.version=2 \
		clone --server-option=hello --server-option=world \
		"file://$(pwd)/file_parent" myclone &&

	test_grep "server-option=hello" log &&
	test_grep "server-option=world" log
'

test_expect_success 'server-options from configuration are used by git-clone' '
	test_when_finished "rm -rf log myclone" &&

	# Default server options from configuration are used
	GIT_TRACE_PACKET="$(pwd)/log" git -c protocol.version=2 \
		-c remote.origin.serverOption=foo -c remote.origin.serverOption=bar \
		clone "file://$(pwd)/file_parent" myclone &&
	test_grep "clone> server-option=foo" log &&
	test_grep "clone> server-option=bar" log &&
	rm -rf log myclone &&

	# Empty value of remote.<name>.serverOption clears the list
	GIT_TRACE_PACKET="$(pwd)/log" git -c protocol.version=2 \
		-c remote.origin.serverOption=foo -c remote.origin.serverOption=bar \
		-c remote.origin.serverOption= -c remote.origin.serverOption=tar \
		clone "file://$(pwd)/file_parent" myclone &&
	test_grep "clone> server-option=tar" log &&
	test_grep ! "clone> server-option=foo" log &&
	test_grep ! "clone> server-option=bar" log &&
	rm -rf log myclone &&

	# Server option from command line overrides those from configuration
	GIT_TRACE_PACKET="$(pwd)/log" git -c protocol.version=2 \
		-c remote.origin.serverOption=tar \
		clone --server-option=hello --server-option=world \
		"file://$(pwd)/file_parent" myclone &&
	test_grep "clone> server-option=hello" log &&
	test_grep "clone> server-option=world" log &&
	test_grep ! "clone> server-option=tar" log
'

test_expect_success 'warn if using server-option with clone with legacy protocol' '
	test_when_finished "rm -rf myclone" &&

	test_must_fail env GIT_TEST_PROTOCOL_VERSION=0 git -c protocol.version=0 \
		clone --server-option=hello --server-option=world \
		"file://$(pwd)/file_parent" myclone 2>err &&

	test_grep "see protocol.version in" err &&
	test_grep "server options require protocol version 2 or later" err
'

test_expect_success 'server-option configuration with legacy protocol is ok' '
	test_when_finished "rm -rf myclone" &&

	env GIT_TEST_PROTOCOL_VERSION=0 git -c protocol.version=0 \
		-c remote.origin.serverOption=foo -c remote.origin.serverOption=bar \
		clone "file://$(pwd)/file_parent" myclone
'

test_expect_success 'invalid server-option configuration' '
	test_when_finished "rm -rf myclone" &&

	test_must_fail git -c protocol.version=2 \
		-c remote.origin.serverOption \
		clone "file://$(pwd)/file_parent" myclone 2>err &&
	test_grep "error: missing value for '\''remote.origin.serveroption'\''" err
'

test_expect_success 'upload-pack respects config using protocol v2' '
	git init server &&
	write_script server/.git/hook <<-\EOF &&
		touch hookout
		"$@"
	EOF
	test_commit -C server one &&

	test_config_global uploadpack.packobjectshook ./hook &&
	test_path_is_missing server/.git/hookout &&
	git -c protocol.version=2 clone "file://$(pwd)/server" client &&
	test_path_is_file server/.git/hookout
'

test_expect_success 'setup filter tests' '
	rm -rf server client &&
	git init server &&

	# 1 commit to create a file, and 1 commit to modify it
	test_commit -C server message1 a.txt &&
	test_commit -C server message2 a.txt &&
	git -C server config protocol.version 2 &&
	git -C server config uploadpack.allowfilter 1 &&
	git -C server config uploadpack.allowanysha1inwant 1 &&
	git -C server config protocol.version 2
'

test_expect_success 'partial clone' '
	GIT_TRACE_PACKET="$(pwd)/trace" git -c protocol.version=2 \
		clone --filter=blob:none "file://$(pwd)/server" client &&
	test_grep "version 2" trace &&

	# Ensure that the old version of the file is missing
	git -C client rev-list --quiet --objects --missing=print main \
		>observed.oids &&
	test_grep "$(git -C server rev-parse message1:a.txt)" observed.oids &&

	# Ensure that client passes fsck
	git -C client fsck
'

test_expect_success 'dynamically fetch missing object' '
	rm "$(pwd)/trace" &&
	GIT_TRACE_PACKET="$(pwd)/trace" git -C client -c protocol.version=2 \
		cat-file -p $(git -C server rev-parse message1:a.txt) &&
	test_grep "version 2" trace
'

test_expect_success 'when dynamically fetching missing object, do not list refs' '
	test_grep ! "git> command=ls-refs" trace
'

test_expect_success 'partial fetch' '
	rm -rf client "$(pwd)/trace" &&
	git init client &&
	SERVER="file://$(pwd)/server" &&

	GIT_TRACE_PACKET="$(pwd)/trace" git -C client -c protocol.version=2 \
		fetch --filter=blob:none "$SERVER" main:refs/heads/other &&
	test_grep "version 2" trace &&

	# Ensure that the old version of the file is missing
	git -C client rev-list --quiet --objects --missing=print other \
		>observed.oids &&
	test_grep "$(git -C server rev-parse message1:a.txt)" observed.oids &&

	# Ensure that client passes fsck
	git -C client fsck
'

test_expect_success 'do not advertise filter if not configured to do so' '
	SERVER="file://$(pwd)/server" &&

	rm "$(pwd)/trace" &&
	git -C server config uploadpack.allowfilter 1 &&
	GIT_TRACE_PACKET="$(pwd)/trace" git -c protocol.version=2 \
		ls-remote "$SERVER" &&
	test_grep "fetch=.*filter" trace &&

	rm "$(pwd)/trace" &&
	git -C server config uploadpack.allowfilter 0 &&
	GIT_TRACE_PACKET="$(pwd)/trace" git -c protocol.version=2 \
		ls-remote "$SERVER" &&
	grep "fetch=" trace >fetch_capabilities &&
	test_grep ! filter fetch_capabilities
'

test_expect_success 'partial clone warns if filter is not advertised' '
	rm -rf client &&
	git -C server config uploadpack.allowfilter 0 &&
	git -c protocol.version=2 \
		clone --filter=blob:none "file://$(pwd)/server" client 2>err &&
	test_grep "filtering not recognized by server, ignoring" err
'

test_expect_success 'even with handcrafted request, filter does not work if not advertised' '
	git -C server config uploadpack.allowfilter 0 &&

	# Custom request that tries to filter even though it is not advertised.
	test-tool pkt-line pack >in <<-EOF &&
	command=fetch
	object-format=$(test_oid algo)
	0001
	want $(git -C server rev-parse main)
	filter blob:none
	0000
	EOF

	test_must_fail test-tool -C server serve-v2 --stateless-rpc \
		<in >/dev/null 2>err &&
	test_grep "unexpected line: .filter blob:none." err &&

	# Exercise to ensure that if advertised, filter works
	git -C server config uploadpack.allowfilter 1 &&
	test-tool -C server serve-v2 --stateless-rpc <in >/dev/null
'

test_expect_success 'default refspec is used to filter ref when fetching' '
	test_when_finished "rm -f log" &&

	GIT_TRACE_PACKET="$(pwd)/log" git -C file_child -c protocol.version=2 \
		fetch origin &&

	git -C file_child log -1 --format=%s three >actual &&
	git -C file_parent log -1 --format=%s three >expect &&
	test_cmp expect actual &&

	test_grep "ref-prefix refs/heads/" log &&
	test_grep "ref-prefix refs/tags/" log
'

test_expect_success 'set up parent for prefix tests' '
	git init prefix-parent &&
	git -C prefix-parent commit --allow-empty -m foo &&
	git -C prefix-parent tag my-tag &&
	git -C prefix-parent branch unrelated-branch
'

test_expect_success 'empty refspec filters refs when fetching' '
	git init configless-child &&

	test_when_finished "rm -f log" &&
	GIT_TRACE_PACKET="$(pwd)/log" \
		git -C configless-child fetch ../prefix-parent &&
	test_grep ! unrelated-branch log
'

test_expect_success 'exact oid fetch with tag following' '
	git init exact-oid-tags &&

	commit=$(git -C prefix-parent rev-parse --verify HEAD) &&

	test_when_finished "rm -f log" &&
	GIT_TRACE_PACKET="$(pwd)/log" \
		git -C exact-oid-tags fetch ../prefix-parent \
			$commit:refs/heads/exact &&
	test_grep ! unrelated-branch log &&
	git -C exact-oid-tags rev-parse --verify my-tag
'

test_expect_success 'exact oid fetch avoids pointless HEAD request' '
	git init exact-oid-head &&
	git -C exact-oid-head remote add origin ../prefix-parent &&

	commit=$(git -C prefix-parent rev-parse --verify HEAD) &&

	test_when_finished "rm -f log" &&
	GIT_TRACE_PACKET="$(pwd)/log" \
		git -C exact-oid-head fetch --no-tags origin \
			$commit:refs/heads/exact &&
	test_grep ! command=ls-refs log
'

test_expect_success 'fetch supports various ways of have lines' '
	rm -rf server client trace &&
	git init server &&
	test_commit -C server dwim &&
	TREE=$(git -C server rev-parse HEAD^{tree}) &&
	git -C server tag exact \
		$(git -C server commit-tree -m a "$TREE") &&
	git -C server tag dwim-unwanted \
		$(git -C server commit-tree -m b "$TREE") &&
	git -C server tag exact-unwanted \
		$(git -C server commit-tree -m c "$TREE") &&
	git -C server tag prefix1 \
		$(git -C server commit-tree -m d "$TREE") &&
	git -C server tag prefix2 \
		$(git -C server commit-tree -m e "$TREE") &&
	git -C server tag fetch-by-sha1 \
		$(git -C server commit-tree -m f "$TREE") &&
	git -C server tag completely-unrelated \
		$(git -C server commit-tree -m g "$TREE") &&

	git init client &&
	GIT_TRACE_PACKET="$(pwd)/trace" git -C client -c protocol.version=2 \
		fetch "file://$(pwd)/server" \
		dwim \
		refs/tags/exact \
		refs/tags/prefix*:refs/tags/prefix* \
		"$(git -C server rev-parse fetch-by-sha1)" &&

	# Ensure that the appropriate prefixes are sent (using a sample)
	test_grep "fetch> ref-prefix dwim" trace &&
	test_grep "fetch> ref-prefix refs/heads/dwim" trace &&
	test_grep "fetch> ref-prefix refs/tags/prefix" trace &&

	# Ensure that the correct objects are returned
	git -C client cat-file -e $(git -C server rev-parse dwim) &&
	git -C client cat-file -e $(git -C server rev-parse exact) &&
	git -C client cat-file -e $(git -C server rev-parse prefix1) &&
	git -C client cat-file -e $(git -C server rev-parse prefix2) &&
	git -C client cat-file -e $(git -C server rev-parse fetch-by-sha1) &&
	test_must_fail git -C client cat-file -e \
		$(git -C server rev-parse dwim-unwanted) &&
	test_must_fail git -C client cat-file -e \
		$(git -C server rev-parse exact-unwanted) &&
	test_must_fail git -C client cat-file -e \
		$(git -C server rev-parse completely-unrelated)
'

test_expect_success 'fetch supports include-tag and tag following' '
	rm -rf server client trace &&
	git init server &&

	test_commit -C server to_fetch &&
	git -C server tag -a annotated_tag -m message &&

	git init client &&
	GIT_TRACE_PACKET="$(pwd)/trace" git -C client -c protocol.version=2 \
		fetch "$(pwd)/server" to_fetch:to_fetch &&

	test_grep "fetch> ref-prefix to_fetch" trace &&
	test_grep "fetch> ref-prefix refs/tags/" trace &&
	test_grep "fetch> include-tag" trace &&

	git -C client cat-file -e $(git -C client rev-parse annotated_tag)
'

test_expect_success 'upload-pack respects client shallows' '
	rm -rf server client trace &&

	git init server &&
	test_commit -C server base &&
	test_commit -C server client_has &&

	git clone --depth=1 "file://$(pwd)/server" client &&

	# Add extra commits to the client so that the whole fetch takes more
	# than 1 request (due to negotiation)
	test_commit_bulk -C client --id=c 32 &&

	git -C server checkout -b newbranch base &&
	test_commit -C server client_wants &&

	GIT_TRACE_PACKET="$(pwd)/trace" git -C client -c protocol.version=2 \
		fetch origin newbranch &&
	# Ensure that protocol v2 is used
	test_grep "fetch< version 2" trace
'

test_expect_success 'ensure that multiple fetches in same process from a shallow repo works' '
	rm -rf server client trace &&

	test_create_repo server &&
	test_commit -C server one &&
	test_commit -C server two &&
	test_commit -C server three &&
	git clone --shallow-exclude two "file://$(pwd)/server" client &&

	git -C server tag -a -m "an annotated tag" twotag two &&

	# Triggers tag following (thus, 2 fetches in one process)
	GIT_TRACE_PACKET="$(pwd)/trace" git -C client -c protocol.version=2 \
		fetch --shallow-exclude one origin &&
	# Ensure that protocol v2 is used
	test_grep "fetch< version 2" trace
'

test_expect_success 'deepen-relative' '
	rm -rf server client trace &&

	test_create_repo server &&
	test_commit -C server one &&
	test_commit -C server two &&
	test_commit -C server three &&
	git clone --depth 1 "file://$(pwd)/server" client &&
	test_commit -C server four &&

	# Sanity check that only "three" is downloaded
	git -C client log --pretty=tformat:%s main >actual &&
	echo three >expected &&
	test_cmp expected actual &&

	GIT_TRACE_PACKET="$(pwd)/trace" git -C client -c protocol.version=2 \
		fetch --deepen=1 origin &&
	# Ensure that protocol v2 is used
	test_grep "fetch< version 2" trace &&

	git -C client log --pretty=tformat:%s origin/main >actual &&
	cat >expected <<-\EOF &&
	four
	three
	two
	EOF
	test_cmp expected actual
'

setup_negotiate_only () {
	SERVER="$1"
	URI="$2"

	rm -rf "$SERVER" client

	git init "$SERVER"
	test_commit -C "$SERVER" one
	test_commit -C "$SERVER" two

	git clone "$URI" client
	test_commit -C client three
}

test_expect_success 'usage: --negotiate-only without --negotiation-restrict' '
	SERVER="server" &&
	URI="file://$(pwd)/server" &&

	setup_negotiate_only "$SERVER" "$URI" &&

	cat >err.expect <<-\EOF &&
	fatal: --negotiate-only needs one or more --negotiation-restrict=*
	EOF

	test_must_fail git -c protocol.version=2 -C client fetch \
		--negotiate-only \
		origin 2>err.actual &&
	test_cmp err.expect err.actual
'

test_expect_success 'usage: --negotiate-only with --recurse-submodules' '
	cat >err.expect <<-\EOF &&
	fatal: options '\''--negotiate-only'\'' and '\''--recurse-submodules'\'' cannot be used together
	EOF

	test_must_fail git -c protocol.version=2 -C client fetch \
		--negotiate-only \
		--recurse-submodules \
		origin 2>err.actual &&
	test_cmp err.expect err.actual
'

test_expect_success 'file:// --negotiate-only' '
	SERVER="server" &&
	URI="file://$(pwd)/server" &&

	setup_negotiate_only "$SERVER" "$URI" &&

	git -c protocol.version=2 -C client fetch \
		--no-tags \
		--negotiate-only \
		--negotiation-tip=$(git -C client rev-parse HEAD) \
		origin >out &&
	COMMON=$(git -C "$SERVER" rev-parse two) &&
	test_grep "$COMMON" out
'

pack_offset () {
	git -C "$1" verify-pack -v "$PWD/$2" |
	awk -v oid="$3" '$1 == oid { print $5 }'
}

deep_pack_access_between_rounds () {
	awk -v offset="$2" '
		/fetch< (NAK|ACK)/ { after_reply=1; next }
		after_reply && /fetch> command=fetch/ { exit }
		after_reply && $NF == offset { print }
	' "$1"
}

test_expect_success 'negotiate-only does not search history after a NAK before any ACK' '
	git init guard-server &&
	test_commit_bulk -C guard-server --id=trunk 100 &&
	git clone --no-local guard-server guard-client &&
	base=$(git -C guard-client rev-parse HEAD) &&
	deep=$(git -C guard-client rev-parse HEAD~64) &&
	idx=$(echo guard-client/.git/objects/pack/*.idx) &&
	offset=$(pack_offset guard-client "$idx" "$deep") &&
	test -n "$offset" &&
	test_commit_bulk -C guard-client --id=private 16 &&
	test_when_finished "rm -f guard.trace guard.acks guard.deep" &&
	GIT_TRACE_PACKET="$PWD/guard.trace" \
	GIT_TRACE_PACK_ACCESS="$PWD/guard.trace" \
		git -C guard-client -c protocol.version=2 \
		-c core.commitGraph=false -c fetch.negotiationAlgorithm=consecutive \
		fetch --negotiate-only --negotiation-restrict=HEAD \
		"file://$PWD/guard-server" >guard.acks &&
	test_grep "fetch< NAK" guard.trace &&
	test_grep "fetch< ACK $base" guard.trace &&
	deep_pack_access_between_rounds guard.trace "$offset" >guard.deep &&
	test_must_be_empty guard.deep &&
	test_grep "$base" guard.acks
'

test_expect_success 'an ACK for a newer include does not search unparsed history' '
	git init ahead-server &&
	test_commit_bulk -C ahead-server --id=trunk 100 &&
	git clone --no-local ahead-server ahead-client &&
	master=$(git -C ahead-client rev-parse HEAD) &&
	base=$(git -C ahead-client rev-parse HEAD~40) &&
	deep=$(git -C ahead-client rev-parse HEAD~90) &&
	idx=$(echo ahead-client/.git/objects/pack/*.idx) &&
	offset=$(pack_offset ahead-client "$idx" "$deep") &&
	test -n "$offset" &&
	git -C ahead-client checkout -b topic "$base" &&
	test_commit_bulk -C ahead-client --id=private 16 &&
	GIT_TRACE_PACKET="$PWD/ahead.trace" \
	GIT_TRACE_PACK_ACCESS="$PWD/ahead.trace" \
		git -C ahead-client -c protocol.version=2 \
		-c core.commitGraph=false -c fetch.negotiationAlgorithm=consecutive \
		fetch --negotiate-only --negotiation-restrict=HEAD \
		--negotiation-include="$master" origin >ahead.acks &&
	test_grep "$master" ahead.acks &&
	test_grep "$base" ahead.acks &&
	deep_pack_access_between_rounds ahead.trace "$offset" >ahead.deep &&
	test_must_be_empty ahead.deep
'

test_expect_success 'a NAKed include does not hide shared history and is sent once' '
	setup_negotiate_only nak-server "file://$PWD/nak-server" &&
	test_commit_bulk -C client --id=private 20 &&
	git -C nak-server rev-list HEAD >nak.server &&
	include=$(git -C client rev-parse HEAD~3) &&
	for algorithm in consecutive skipping
	do
		rm -f nak.trace &&
		GIT_TRACE_PACKET="$PWD/nak.trace" git -C client -c protocol.version=2 \
			-c fetch.negotiationAlgorithm="$algorithm" fetch --negotiate-only \
			--negotiation-restrict=HEAD --negotiation-include="$include" \
			origin >nak.acks &&
		test -s nak.acks &&
		while read ack
		do
			test_grep "$ack" nak.server || return 1
		done <nak.acks &&
		test_grep "fetch> have $include" nak.trace >nak.includes &&
		test_line_count = 1 nak.includes || return 1
	done
'

test_expect_success 'noop accepts an ACK for an included HAVE' '
	setup_negotiate_only noop-server "file://$PWD/noop-server" &&
	base=$(git -C noop-server rev-parse HEAD) &&
	git -C client -c protocol.version=2 -c fetch.negotiationAlgorithm=noop \
		fetch --negotiate-only --negotiation-restrict=HEAD \
		--negotiation-include="$base" origin >noop.acks &&
	test_grep "$base" noop.acks
'

test_expect_success 'an annotated include is peeled to its commit' '
	setup_negotiate_only tag-server "file://$PWD/tag-server" &&
	base=$(git -C tag-server rev-parse HEAD) &&
	git -C client tag -a -m hint hint "$base" &&
	tag=$(git -C client rev-parse hint) &&
	GIT_TRACE_PACKET="$PWD/tag.trace" git -C client -c protocol.version=2 \
		fetch --negotiate-only --negotiation-restrict=HEAD \
		--negotiation-include=hint origin >tag.acks &&
	test_grep "fetch> have $base" tag.trace &&
	test_grep ! "fetch> have $tag" tag.trace &&
	test_grep "$base" tag.acks
'

test_expect_success 'negotiate-only rejects missing or non-commit hints' '
	setup_negotiate_only include-server "file://$PWD/include-server" &&
	blob=$(git -C client rev-parse HEAD:three.t) &&
	git -C client tag -a -m blob blob-tag "$blob" &&
	for option in negotiation-restrict negotiation-include
	do
		for hint in missing-ref "$blob" blob-tag
		do
			test_must_fail git -C client -c protocol.version=2 fetch \
				--negotiate-only --negotiation-restrict=HEAD \
				--$option="$hint" origin 2>include.err &&
			test_grep -- "--$option=$hint does not name a" include.err || return 1
		done
	done
'

test_expect_success 'negotiate-only has a total HAVE budget before an ACK' '
	git init budget-server &&
	test_commit -C budget-server server &&
	git init budget-client &&
	test_commit_bulk -C budget-client --id=budget 6000 &&
	git -C budget-client remote add origin "file://$PWD/budget-server" &&
	GIT_TRACE_PACKET="$PWD/budget.trace" git -C budget-client \
		-c protocol.version=2 -c fetch.negotiationAlgorithm=consecutive \
		fetch --negotiate-only --negotiation-restrict=HEAD origin >budget.acks &&
	test_must_be_empty budget.acks &&
	grep -c "fetch> have " budget.trace >budget.count &&
	echo 4096 >expect &&
	test_cmp expect budget.count
'

test_expect_success 'skipping stops at the negotiate-only work budget' '
	GIT_TRACE2_EVENT="$PWD/budget.skipping.event" git -C budget-client \
		-c protocol.version=2 -c fetch.negotiationAlgorithm=skipping \
		fetch --negotiate-only --negotiation-restrict=HEAD origin >budget.skipping.acks &&
	test_must_be_empty budget.skipping.acks &&
	test_grep '\''"key":"work_units".*"value":"16384"'\'' budget.skipping.event
'

test_expect_success 'a large merge fan-out stops at the work budget' '
	parent=$(git -C budget-client rev-parse HEAD) &&
	tree=$(git -C budget-client rev-parse HEAD^{tree}) &&
	{
		echo "tree $tree" &&
		test_seq 1 17000 | sed "s/.*/parent $parent/" &&
		echo "author $(git -C budget-client var GIT_AUTHOR_IDENT)" &&
		echo "committer $(git -C budget-client var GIT_COMMITTER_IDENT)" &&
		echo &&
		echo fanout
	} >fanout.commit &&
	fanout=$(git -C budget-client hash-object -t commit -w --stdin <fanout.commit) &&
	GIT_TRACE2_EVENT="$PWD/budget.fanout.event" git -C budget-client \
		-c protocol.version=2 -c fetch.negotiationAlgorithm=consecutive \
		fetch --negotiate-only --negotiation-restrict="$fanout" origin >budget.fanout.acks &&
	test_must_be_empty budget.fanout.acks &&
	test_grep '\''"key":"work_units".*"value":"16384"'\'' budget.fanout.event
'

test_expect_success 'skipping charges priority queue scans to the work budget' '
	git -C budget-client rev-list --max-count=300 HEAD |
		awk '\''{ printf "update refs/heads/queue-%04d %s\n", NR, $1 }'\'' >queue.refs &&
	git -C budget-client update-ref --stdin <queue.refs &&
	parent=$(git -C budget-client rev-parse HEAD~299) &&
	tree=$(git -C budget-client rev-parse HEAD^{tree}) &&
	{
		echo "tree $tree" &&
		test_seq 1 1024 | sed "s/.*/parent $parent/" &&
		echo "author Review <review@example.com> 2000000000 +0000" &&
		echo "committer Review <review@example.com> 2000000000 +0000" &&
		echo &&
		echo scan
	} >scan.commit &&
	scan=$(git -C budget-client hash-object -t commit -w --stdin <scan.commit) &&
	GIT_TRACE_PACKET="$PWD/scan.trace" GIT_TRACE2_EVENT="$PWD/scan.event" \
		git -C budget-client -c protocol.version=2 \
		-c fetch.negotiationAlgorithm=skipping fetch --negotiate-only \
		--negotiation-restrict="refs/heads/queue-*" \
		--negotiation-restrict="$scan" origin >scan.acks &&
	test_must_be_empty scan.acks &&
	grep -c "fetch> have " scan.trace >scan.count &&
	echo 1 >expect &&
	test_cmp expect scan.count &&
	test_grep '\''"key":"work_units".*"value":"16384"'\'' scan.event
'

test_expect_success 'negotiate-only rejects too many restriction roots' '
	{
		echo '\''[remote "origin"]'\'' &&
		test_seq 1 4097 | sed '\''s/.*/negotiationRestrict = HEAD/'\''
	} >>budget-client/.git/config &&
	test_expect_code 2 git -C budget-client -c protocol.version=2 \
		fetch --negotiate-only origin 2>budget.roots.err &&
	test_grep "too many --negotiation-restrict tips" budget.roots.err
'

test_expect_success 'file:// --negotiate-only with protocol v0' '
	SERVER="server" &&
	URI="file://$(pwd)/server" &&

	setup_negotiate_only "$SERVER" "$URI" &&

	test_must_fail git -c protocol.version=0 -C client fetch \
		--no-tags \
		--negotiate-only \
		--negotiation-tip=$(git -C client rev-parse HEAD) \
		origin 2>err &&
	test_grep "negotiate-only requires protocol v2" err
'

test_expect_success 'push with custom path does not request v2' '
	rm -f env.trace &&
	git -C client push \
		--receive-pack="
			echo GIT_PROTOCOL=\$GIT_PROTOCOL >../env.trace
			git-receive-pack" \
		origin HEAD:refs/heads/custom-push-test &&
	echo GIT_PROTOCOL= >expect &&
	test_cmp expect env.trace
'

test_expect_success 'fetch with custom path does request v2' '
	rm -f env.trace &&
	git -C client fetch \
		--upload-pack="
			echo GIT_PROTOCOL=\$GIT_PROTOCOL >../env.trace
			git-upload-pack" \
		origin HEAD &&
	echo GIT_PROTOCOL=version=2 >expect &&
	test_cmp expect env.trace
'

test_expect_success 'archive with custom path does not request v2' '
	rm -f env.trace &&
	git -C client archive \
		--exec="
			echo GIT_PROTOCOL=\$GIT_PROTOCOL >../env.trace
			git-upload-archive" \
		--remote=origin \
		HEAD >/dev/null &&
	echo "GIT_PROTOCOL=" >expect &&
	test_cmp expect env.trace
'

test_expect_success 'reject client packfile-uris if not advertised' '
	{
		packetize command=fetch &&
		packetize object-format=$(test_oid algo) &&
		printf 0001 &&
		packetize packfile-uris https &&
		packetize done &&
		printf 0000
	} >input &&
	test_must_fail env GIT_PROTOCOL=version=2 \
		git upload-pack client <input &&
	test_must_fail env GIT_PROTOCOL=version=2 \
		git -c uploadpack.blobpackfileuri \
		upload-pack client <input &&
	GIT_PROTOCOL=version=2 \
		git -c uploadpack.blobpackfileuri=anything \
		upload-pack client <input
'

test_expect_success 'fetch no-ref-delta requires advertisement' '
	rm -rf no-ref-advertisement &&
	git init no-ref-advertisement &&
	test_commit -C no-ref-advertisement one &&
	env GIT_CONFIG_COUNT=1 \
		GIT_CONFIG_KEY_0=uploadpack.allowNoRefDelta \
		GIT_CONFIG_VALUE_0=true \
		test-tool -C no-ref-advertisement serve-v2 \
		--advertise-capabilities \
		>advertisement &&
	test_grep "fetch=.*no-ref-delta" advertisement &&
	{
		packetize command=fetch &&
		packetize object-format=$(test_oid algo) &&
		printf 0001 &&
		packetize no-ref-delta &&
		packetize "want $(git -C no-ref-advertisement rev-parse HEAD)" &&
		packetize done &&
		printf 0000
	} >input &&
	test_must_fail env GIT_PROTOCOL=version=2 \
		git upload-pack no-ref-advertisement <input &&
	GIT_TRACE2_EVENT="$PWD/no-ref-upload.trace" \
	GIT_PROTOCOL=version=2 \
		git -c uploadpack.allowNoRefDelta=true \
		upload-pack no-ref-advertisement <input >out &&
	test_grep "\"event\":\"child_start\".*\"pack-objects\".*--no-ref-delta" \
		no-ref-upload.trace
'

# Test protocol v2 with 'http://' transport
#
. "$TEST_DIRECTORY"/lib-httpd.sh
enable_cgipassauth
start_httpd

test_expect_success 'create repo to be served by http:// transport' '
	git init "$HTTPD_DOCUMENT_ROOT_PATH/http_parent" &&
	git -C "$HTTPD_DOCUMENT_ROOT_PATH/http_parent" config http.receivepack true &&
	test_commit -C "$HTTPD_DOCUMENT_ROOT_PATH/http_parent" one
'

test_expect_success 'clone with http:// using protocol v2' '
	test_when_finished "rm -f log" &&

	GIT_TRACE_PACKET="$(pwd)/log" GIT_TRACE_CURL="$(pwd)/log" git -c protocol.version=2 \
		clone "$HTTPD_URL/smart/http_parent" http_child &&

	git -C http_child log -1 --format=%s >actual &&
	git -C "$HTTPD_DOCUMENT_ROOT_PATH/http_parent" log -1 --format=%s >expect &&
	test_cmp expect actual &&

	# Client requested to use protocol v2
	test_grep "Git-Protocol: version=2" log &&
	# Server responded using protocol v2
	test_grep "git< version 2" log &&
	# Verify that the chunked encoding sending codepath is NOT exercised
	test_grep ! "Send header: Transfer-Encoding: chunked" log
'

test_expect_success 'clone repository with http:// using protocol v2 with incomplete pktline length' '
	test_when_finished "rm -f log" &&

	git init "$HTTPD_DOCUMENT_ROOT_PATH/incomplete_length" &&
	test_commit -C "$HTTPD_DOCUMENT_ROOT_PATH/incomplete_length" file &&

	test_must_fail env GIT_TRACE_PACKET="$(pwd)/log" GIT_TRACE_CURL="$(pwd)/log" git -c protocol.version=2 \
		clone "$HTTPD_URL/smart/incomplete_length" incomplete_length_child 2>err &&

	# Client requested to use protocol v2
	test_grep "Git-Protocol: version=2" log &&
	# Server responded using protocol v2
	test_grep "git< version 2" log &&
	# Client reported appropriate failure
	test_grep "bytes of length header were received" err
'

test_expect_success 'clone repository with http:// using protocol v2 with incomplete pktline body' '
	test_when_finished "rm -f log" &&

	git init "$HTTPD_DOCUMENT_ROOT_PATH/incomplete_body" &&
	test_commit -C "$HTTPD_DOCUMENT_ROOT_PATH/incomplete_body" file &&

	test_must_fail env GIT_TRACE_PACKET="$(pwd)/log" GIT_TRACE_CURL="$(pwd)/log" git -c protocol.version=2 \
		clone "$HTTPD_URL/smart/incomplete_body" incomplete_body_child 2>err &&

	# Client requested to use protocol v2
	test_grep "Git-Protocol: version=2" log &&
	# Server responded using protocol v2
	test_grep "git< version 2" log &&
	# Client reported appropriate failure
	test_grep "bytes of body are still expected" err
'

test_expect_success 'clone with http:// using protocol v2 and invalid parameters' '
	test_when_finished "rm -f log" &&

	test_must_fail env GIT_TRACE_PACKET="$(pwd)/log" GIT_TRACE_CURL="$(pwd)/log" \
		git -c protocol.version=2 \
		clone --shallow-since=20151012 "$HTTPD_URL/smart/http_parent" http_child_invalid &&

	# Client requested to use protocol v2
	test_grep "Git-Protocol: version=2" log &&
	# Server responded using protocol v2
	test_grep "git< version 2" log
'

test_expect_success 'clone big repository with http:// using protocol v2' '
	test_when_finished "rm -f log" &&

	git init "$HTTPD_DOCUMENT_ROOT_PATH/big" &&
	# Ensure that the list of wants is greater than http.postbuffer below
	for i in $(test_seq 1 1500)
	do
		# do not use here-doc, because it requires a process
		# per loop iteration
		echo "commit refs/heads/too-many-refs-$i" &&
		echo "committer git <git@example.com> $i +0000" &&
		echo "data 0" &&
		echo "M 644 inline bla.txt" &&
		echo "data 4" &&
		echo "bla" || return 1
	done | git -C "$HTTPD_DOCUMENT_ROOT_PATH/big" fast-import &&

	GIT_TRACE_PACKET="$(pwd)/log" GIT_TRACE_CURL="$(pwd)/log" git \
		-c protocol.version=2 -c http.postbuffer=65536 \
		clone "$HTTPD_URL/smart/big" big_child &&

	# Client requested to use protocol v2
	test_grep "Git-Protocol: version=2" log &&
	# Server responded using protocol v2
	test_grep "git< version 2" log &&
	# Verify that the chunked encoding sending codepath is exercised
	test_grep "Send header: Transfer-Encoding: chunked" log
'

test_expect_success 'clone with http:// using protocol v2 rejects invalid unborn symref-target' '
	P="$HTTPD_DOCUMENT_ROOT_PATH/http_unborn_invalid" &&

	git init "$P" &&
	test_commit -C "$P" --no-tag stuff &&
	git -C "$P" config lsrefs.unborn advertise &&
	git -C "$P" symbolic-ref HEAD refs/heads/mydefaultbranch &&

	# Advertise an unborn symref-target HEAD to include invalid characters
	write_script "$HTTPD_ROOT_PATH/one-time-script" <<-\EOF &&
	sed "s/mydefaultbranch/this*is*invalid/" "$1"
	EOF

	GIT_TEST_DEFAULT_INITIAL_BRANCH_NAME= \
	git -c init.defaultBranch=main -c protocol.version=2 \
		clone "$HTTPD_URL/one_time_script/http_unborn_invalid" \
		http_unborn_child 2>stderr &&

	# Client rejects the invalid HEAD and falls back to its default branch name
	echo "refs/heads/main" >expect &&
	git -C http_unborn_child symbolic-ref HEAD >actual &&
	test_cmp expect actual &&
	test_grep "remote advertised invalid symref-target" stderr
'

test_expect_success 'clone with http:// using protocol v2 rejects invalid symref-target' '
	P="$HTTPD_DOCUMENT_ROOT_PATH/http_head_invalid" &&

	git init "$P" &&
	test_commit -C "$P" one &&

	# Advertise a symref-target HEAD to include invalid characters
	write_script "$HTTPD_ROOT_PATH/one-time-script" <<-\EOF &&
	sed "s|symref-target:refs/heads/main|symref-target:refs/heads/ma*n|" "$1"
	EOF

	git -c protocol.version=2 \
		clone "$HTTPD_URL/one_time_script/http_head_invalid" \
		http_head_child 2>stderr &&

	# Client rejects the invalid HEAD and guess_remote_head falls back
	# to a ref matching the OID matching, being refs/heads/main
	echo "refs/heads/main" >expect &&
	git -C http_head_child symbolic-ref HEAD >actual &&
	test_cmp expect actual &&
	test_grep "remote advertised invalid symref-target" stderr
'

test_expect_success 'clone via http:// using protocol v2 rejects invalid ref from ls-refs' '
	P="$HTTPD_DOCUMENT_ROOT_PATH/http_lsref_invalid" &&

	git init "$P" &&
	test_commit -C "$P" one &&
	git -C "$P" checkout -b branchwithstuff &&
	test_commit -C "$P" two &&

	# Inject a ref with invalid characters
	write_script "$HTTPD_ROOT_PATH/one-time-script" <<-\EOF &&
	sed "s| refs/heads/main| refs/heads/ma*n|" "$1"
	EOF

	git -c protocol.version=2 \
		clone "$HTTPD_URL/one_time_script/http_lsref_invalid" \
		http_lsref_child 2>stderr &&

	# The invalid ref name should be rejected with a warning
	git -C http_lsref_child rev-parse refs/remotes/origin/branchwithstuff &&
	test_grep "remote advertised invalid ref name" stderr
'

test_expect_success 'fetch with http:// using protocol v2' '
	test_when_finished "rm -f log" &&

	test_commit -C "$HTTPD_DOCUMENT_ROOT_PATH/http_parent" two &&

	GIT_TRACE_PACKET="$(pwd)/log" git -C http_child -c protocol.version=2 \
		fetch &&

	git -C http_child log -1 --format=%s origin/main >actual &&
	git -C "$HTTPD_DOCUMENT_ROOT_PATH/http_parent" log -1 --format=%s >expect &&
	test_cmp expect actual &&

	# Server responded using protocol v2
	test_grep "git< version 2" log
'

test_expect_success 'fetch with http:// by hash without tag following with protocol v2 does not list refs' '
	test_when_finished "rm -f log" &&

	test_commit -C "$HTTPD_DOCUMENT_ROOT_PATH/http_parent" two_a &&
	git -C "$HTTPD_DOCUMENT_ROOT_PATH/http_parent" rev-parse two_a >two_a_hash &&

	GIT_TRACE_PACKET="$(pwd)/log" git -C http_child -c protocol.version=2 \
		fetch --no-tags origin $(cat two_a_hash) &&

	test_grep "fetch< version 2" log &&
	test_grep ! "fetch> command=ls-refs" log
'

test_expect_success 'fetch from namespaced repo respects namespaces' '
	test_when_finished "rm -f log" &&

	git init "$HTTPD_DOCUMENT_ROOT_PATH/nsrepo" &&
	test_commit -C "$HTTPD_DOCUMENT_ROOT_PATH/nsrepo" one &&
	test_commit -C "$HTTPD_DOCUMENT_ROOT_PATH/nsrepo" two &&
	git -C "$HTTPD_DOCUMENT_ROOT_PATH/nsrepo" \
		update-ref refs/namespaces/ns/refs/heads/main one &&

	GIT_TRACE_PACKET="$(pwd)/log" git -C http_child -c protocol.version=2 \
		fetch "$HTTPD_URL/smart_namespace/nsrepo" \
		refs/heads/main:refs/heads/theirs &&

	# Server responded using protocol v2
	test_grep "fetch< version 2" log &&

	git -C "$HTTPD_DOCUMENT_ROOT_PATH/nsrepo" rev-parse one >expect &&
	git -C http_child rev-parse theirs >actual &&
	test_cmp expect actual
'

test_expect_success 'ls-remote with v2 http sends only one POST' '
	test_when_finished "rm -f log" &&

	git ls-remote "$HTTPD_DOCUMENT_ROOT_PATH/http_parent" >expect &&
	GIT_TRACE_CURL="$(pwd)/log" git -c protocol.version=2 \
		ls-remote "$HTTPD_URL/smart/http_parent" >actual &&
	test_cmp expect actual &&

	grep "Send header: POST" log >posts &&
	test_line_count = 1 posts
'

test_expect_success 'push with http:// and a config of v2 does not request v2' '
	test_when_finished "rm -f log" &&
	# Till v2 for push is designed, make sure that if a client has
	# protocol.version configured to use v2, that the client instead falls
	# back and uses v0.

	test_commit -C http_child three &&

	# Push to another branch, as the target repository has the
	# main branch checked out and we cannot push into it.
	GIT_TRACE_PACKET="$(pwd)/log" git -C http_child -c protocol.version=2 \
		push origin HEAD:client_branch &&

	git -C http_child log -1 --format=%s >actual &&
	git -C "$HTTPD_DOCUMENT_ROOT_PATH/http_parent" log -1 --format=%s client_branch >expect &&
	test_cmp expect actual &&

	# Client did not request to use protocol v2
	test_grep ! "Git-Protocol: version=2" log &&
	# Server did not respond using protocol v2
	test_grep ! "git< version 2" log
'

test_expect_success 'when server sends "ready", expect DELIM' '
	rm -rf "$HTTPD_DOCUMENT_ROOT_PATH/http_parent" http_child &&

	git init "$HTTPD_DOCUMENT_ROOT_PATH/http_parent" &&
	test_commit -C "$HTTPD_DOCUMENT_ROOT_PATH/http_parent" one &&

	git clone "$HTTPD_URL/smart/http_parent" http_child &&

	test_commit -C "$HTTPD_DOCUMENT_ROOT_PATH/http_parent" two &&

	# After "ready" in the acknowledgments section, pretend that a FLUSH
	# (0000) was sent instead of a DELIM (0001).
	write_script "$HTTPD_ROOT_PATH/one-time-script" <<-\EOF &&
	sed "/ready/{n;s/0001/0000/;}" "$1"
	EOF

	test_must_fail git -C http_child -c protocol.version=2 \
		fetch "$HTTPD_URL/one_time_script/http_parent" 2> err &&
	test_grep "expected packfile to be sent after .ready." err
'

test_expect_success 'when server does not send "ready", expect FLUSH' '
	rm -rf "$HTTPD_DOCUMENT_ROOT_PATH/http_parent" http_child log &&

	git init "$HTTPD_DOCUMENT_ROOT_PATH/http_parent" &&
	test_commit -C "$HTTPD_DOCUMENT_ROOT_PATH/http_parent" one &&

	git clone "$HTTPD_URL/smart/http_parent" http_child &&

	test_commit -C "$HTTPD_DOCUMENT_ROOT_PATH/http_parent" two &&

	# Create many commits to extend the negotiation phase across multiple
	# requests, so that the server does not send "ready" in the first
	# request.
	test_commit_bulk -C http_child --id=c 32 &&

	# After the acknowledgments section, pretend that a DELIM
	# (0001) was sent instead of a FLUSH (0000).
	write_script "$HTTPD_ROOT_PATH/one-time-script" <<-\EOF &&
	sed "/acknowledgments/,//{s/0000/0001/;}" "$1"
	EOF

	test_must_fail env GIT_TRACE_PACKET="$(pwd)/log" git -C http_child \
		-c protocol.version=2 \
		fetch "$HTTPD_URL/one_time_script/http_parent" 2> err &&
	test_grep "fetch< .*acknowledgments" log &&
	test_grep ! "fetch< .*ready" log &&
	test_grep "expected no other sections to be sent after no .ready." err
'

configure_exclusion () {
	git -C "$1" hash-object "$2" >objh &&
	git -C "$1" pack-objects "$HTTPD_DOCUMENT_ROOT_PATH/mypack" <objh >packh &&
	git -C "$1" config --add \
		"uploadpack.blobpackfileuri" \
		"$(cat objh) $(cat packh) $HTTPD_URL/dumb/mypack-$(cat packh).pack" &&
	cat objh
}

test_expect_success 'setup authenticated packfile URI' '
	git init "$HTTPD_DOCUMENT_ROOT_PATH/uri-auth" &&
	git -C "$HTTPD_DOCUMENT_ROOT_PATH/uri-auth" config uploadpack.allowsidebandall true &&
	test_commit -C "$HTTPD_DOCUMENT_ROOT_PATH/uri-auth" one &&
	configure_exclusion "$HTTPD_DOCUMENT_ROOT_PATH/uri-auth" one.t >uri-auth-oid &&
	uri_auth_hash=$(cat packh) &&
	mkdir -p "$HTTPD_DOCUMENT_ROOT_PATH/auth/dumb" &&
	cp "$HTTPD_DOCUMENT_ROOT_PATH/mypack-$uri_auth_hash.pack" \
		"$HTTPD_DOCUMENT_ROOT_PATH/auth/dumb/uri-auth.pack" &&
	git -C "$HTTPD_DOCUMENT_ROOT_PATH/uri-auth" config \
		uploadpack.blobpackfileuri \
		"$(cat uri-auth-oid) $uri_auth_hash $HTTPD_URL/auth/dumb/uri-auth.pack" &&
	write_script uri-auth-helper <<-\EOF
	echo "$1" >>"$HOME/uri-auth-operations"
	cat >>"$HOME/uri-auth-input"
	if test "$1" = get
	then
		echo username=user@host
		echo password=pass@host
	fi
	EOF
'

test_expect_success 'packfile URI does not use a helper scoped to the remote host' '
	test_config_global "credential.http://localhost:$LIB_HTTPD_PORT.helper" \
		"!\"$TRASH_DIRECTORY/uri-auth-helper\"" &&
	>uri-auth-operations &&
	test_must_fail env GIT_TEST_SIDEBAND_ALL=1 \
		git -c protocol.version=2 -c fetch.uriprotocols=http \
		clone "http://localhost:$LIB_HTTPD_PORT/smart/uri-auth" uri-auth-other 2>err &&
	test_must_be_empty uri-auth-operations
'

test_expect_success 'packfile URI uses credentials scoped to its own host' '
	test_config_global "credential.$HTTPD_URL.helper" \
		"!\"$TRASH_DIRECTORY/uri-auth-helper\"" &&
	test_config_global credential.useHttpPath true &&
	>uri-auth-operations &&
	>uri-auth-input &&
	GIT_TEST_SIDEBAND_ALL=1 git -c protocol.version=2 -c fetch.uriprotocols=http \
		clone "http://localhost:$LIB_HTTPD_PORT/smart/uri-auth" uri-auth-own-host &&
	test_cmp "$HTTPD_DOCUMENT_ROOT_PATH/uri-auth/one.t" uri-auth-own-host/one.t &&
	printf "get\nstore\n" >expect &&
	test_cmp expect uri-auth-operations &&
	test_grep "^path=auth/dumb/uri-auth.pack$" uri-auth-input
'

test_expect_success 'packfile URI resumes after a credential challenge' '
	test_config_global credential.helper "!\"$TRASH_DIRECTORY/uri-auth-helper\"" &&
	git init uri-auth-resume &&
	mkdir -p uri-auth-resume/.git/objects/pack &&
	dd if="$HTTPD_DOCUMENT_ROOT_PATH/auth/dumb/uri-auth.pack" \
		of="uri-auth-resume/.git/objects/pack/pack-$uri_auth_hash.pack.temp" \
		bs=1 count=12 &&
	>uri-auth-operations &&
	GIT_TEST_SIDEBAND_ALL=1 git -C uri-auth-resume \
		-c protocol.version=2 -c fetch.uriprotocols=http \
		fetch "$HTTPD_URL/smart/uri-auth" HEAD &&
	git -C uri-auth-resume cat-file blob FETCH_HEAD:one.t >actual &&
	test_cmp "$HTTPD_DOCUMENT_ROOT_PATH/uri-auth/one.t" actual &&
	printf "get\nstore\n" >expect &&
	test_cmp expect uri-auth-operations
'

test_expect_success 'part of packfile response provided as URI' '
	P="$HTTPD_DOCUMENT_ROOT_PATH/http_parent" &&
	rm -rf "$P" http_child log trace2 &&

	git init "$P" &&
	git -C "$P" config "uploadpack.allowsidebandall" "true" &&

	echo my-blob >"$P/my-blob" &&
	git -C "$P" add my-blob &&
	echo other-blob >"$P/other-blob" &&
	git -C "$P" add other-blob &&
	git -C "$P" commit -m x &&

	configure_exclusion "$P" my-blob >h &&
	configure_exclusion "$P" other-blob >h2 &&

	GIT_TRACE=1 GIT_TRACE_PACKET="$(pwd)/log" GIT_TEST_SIDEBAND_ALL=1 \
	GIT_TRACE2_EVENT="$(pwd)/trace2" \
	git -c protocol.version=2 \
		-c fetch.uriprotocols=http,https \
		clone "$HTTPD_URL/smart/http_parent" http_child &&

	test_grep \"event\":\"region_enter\".*\"label\":\"packfile-uris\" trace2 &&
	test_grep \"key\":\"packfile-uris/count\",\"value\":\"2\" trace2 &&
	test_grep \"event\":\"region_leave\".*\"label\":\"packfile-uris\" trace2 &&

	# Ensure that my-blob and other-blob are in separate packfiles.
	for idx in http_child/.git/objects/pack/*.idx
	do
		git verify-pack --object-format=$(test_oid algo) --verbose $idx >out &&
		{
			grep -E "^[0-9a-f]{16,} " out || : # lint-ok: data filter
		} >out.objectlist &&
		if test_line_count = 1 out.objectlist
		then
			if grep $(cat h) out
			then
				>hfound
			fi &&
			if grep $(cat h2) out
			then
				>h2found
			fi
		fi || return 1
	done &&
	test -f hfound &&
	test -f h2found &&

	# Ensure that there are exactly 3 packfiles with associated .idx
	ls http_child/.git/objects/pack/*.pack \
	    http_child/.git/objects/pack/*.idx >filelist &&
	test_line_count = 6 filelist
'

test_expect_success 'no-ref-delta URI packs are indexed concurrently' '
	P="$HTTPD_DOCUMENT_ROOT_PATH/http_parent" &&
	rm -rf "$P" http_child-no-ref no-ref-* &&
	git init "$P" &&
	git -C "$P" config uploadpack.allowsidebandall true &&
	git -C "$P" config uploadpack.allowNoRefDelta true &&
	echo one >"$P/one" &&
	echo two >"$P/two" &&
	echo three >"$P/three" &&
	git -C "$P" add one two three &&
	git -C "$P" commit -m objects &&
	# A one-object pack cannot contain a delta.
	configure_exclusion "$P" one >/dev/null &&
	configure_exclusion "$P" two >/dev/null &&
	configure_exclusion "$P" three >/dev/null &&

	GIT_TRACE2_EVENT="$TRASH_DIRECTORY/no-ref-index.trace" \
	GIT_TRACE_PACKET="$TRASH_DIRECTORY/no-ref-packet.trace" \
	GIT_TEST_SIDEBAND_ALL=1 \
	git -c protocol.version=2 -c fetch.uriprotocols=http \
		-c fetch.packfileUriJobs=2 \
		clone --progress "$HTTPD_URL/smart/http_parent" http_child-no-ref \
		2>no-ref-progress &&

	test_grep "> no-ref-delta" no-ref-packet.trace &&
	grep "\"event\":\"child_start\".*\"index-pack\".*--no-ref-delta" \
		no-ref-index.trace >no-ref-indexers &&
	test_line_count = 4 no-ref-indexers &&
	grep "\"event\":\"child_start\".*\"index-pack\".*--no-ref-delta.*--threads=1" \
		no-ref-index.trace >no-ref-uri-indexers &&
	test_line_count = 3 no-ref-uri-indexers &&
	test_grep ! "\"-v\"" no-ref-uri-indexers &&
	bytes=0 &&
	git -C "$P" config --get-all uploadpack.blobpackfileuri >no-ref-uris &&
	while read object pack uri
	do
		size=$(wc -c <"$HTTPD_DOCUMENT_ROOT_PATH/mypack-$pack.pack") &&
		bytes=$((bytes + size)) || return 1
	done <no-ref-uris &&
	test_grep "Fetching packs: 100% (3/3), $bytes bytes |.*done" no-ref-progress &&
	test_grep ! "^bytes " no-ref-progress
'

test_lazy_prereq CURL_RETRY_AFTER '
	version=$(git version --build-options | sed -n "s/^libcurl: //p") &&
	major=${version%%.*} &&
	minor=${version#*.} &&
	minor=${minor%%.*} &&
	{ test "$major" -gt 7 || { test "$major" = 7 && test "$minor" -ge 66; }; }
'

test_expect_success 'set up packfile retries' '
	read object pack_hash uri <no-ref-uris &&
	pack="$HTTPD_DOCUMENT_ROOT_PATH/mypack-$pack_hash.pack" &&
	pack_url="$HTTPD_URL/pack_retry/mypack-$pack_hash.pack" &&
	test_copy_bytes 12 <"$pack" >pack-prefix
'

setup_pack_retry () {
	test_when_finished "rm -rf pack-retry-client" &&
	git init pack-retry-client &&
	printf "%s\n" "$@" >"$HTTPD_ROOT_PATH/pack-retry.responses" &&
	>"$HTTPD_ROOT_PATH/pack-retry.requests"
}

fetch_pack () {
	"$@" git -C pack-retry-client -c http.minSessions=0 http-fetch \
		--packfile="$pack_hash" \
		--index-pack-arg=index-pack --index-pack-arg=--stdin "$pack_url"
}

test_expect_success 'resumed packfile download survives two transient errors' '
	setup_pack_retry 503 502 200 &&
	cp pack-prefix "pack-retry-client/.git/objects/pack/pack-$pack_hash.pack.temp" &&
	fetch_pack &&
	printf "GET|bytes=12-|\nGET|bytes=12-|\nGET|bytes=12-|\n" >expect &&
	test_cmp expect "$HTTPD_ROOT_PATH/pack-retry.requests" &&
	test_cmp "$pack" "pack-retry-client/.git/objects/pack/pack-$pack_hash.pack"
'

for status in 429 503
do
	test_expect_success "exhausted HTTP $status retries preserve the partial pack" '
		setup_pack_retry "$status" "$status" "$status" 200 &&
		test_config_global http.maxRetries 3 &&
		partial="pack-retry-client/.git/objects/pack/pack-$pack_hash.pack.temp" &&
		cp pack-prefix "$partial" &&
		fetch_pack test_must_fail &&
		test_cmp pack-prefix "$partial" &&
		printf "GET|bytes=12-|\nGET|bytes=12-|\nGET|bytes=12-|\n" >expect &&
		test_cmp expect "$HTTPD_ROOT_PATH/pack-retry.requests"
	'
done

for status in 403 429
do
	test_expect_success "HTTP $status is not retried by default" '
		setup_pack_retry "$status" 200 &&
		fetch_pack test_must_fail &&
		test_line_count = 1 "$HTTPD_ROOT_PATH/pack-retry.requests"
	'
done

test_expect_success 'an interrupted response is not retried or truncated' '
	setup_pack_retry truncated 200 &&
	fetch_pack test_must_fail &&
	test_line_count = 1 "$HTTPD_ROOT_PATH/pack-retry.requests" &&
	test_cmp pack-prefix "pack-retry-client/.git/objects/pack/pack-$pack_hash.pack.temp"
'

test_expect_success CURL_RETRY_AFTER 'HTTP 503 honors Retry-After' '
	setup_pack_retry "503 3" 200 &&
	start=$(test-tool date getnanos) &&
	fetch_pack &&
	duration=$(test-tool date getnanos "$start") &&
	test "${duration%.*}" -ge 3 &&
	test_line_count = 2 "$HTTPD_ROOT_PATH/pack-retry.requests" &&
	test_cmp "$pack" "pack-retry-client/.git/objects/pack/pack-$pack_hash.pack"
'

test_expect_success CURL_RETRY_AFTER 'HTTP 503 rejects excessive Retry-After' '
	setup_pack_retry "503 3600" 200 &&
	fetch_pack test_must_fail &&
	test_line_count = 1 "$HTTPD_ROOT_PATH/pack-retry.requests"
'

test_expect_success CGIPASSAUTH 'authentication, HTTP 429 and 5xx retries have separate limits' '
	setup_pack_retry 503 401 429 504 429 200 &&
	test_config_global http.maxRetries 3 &&
	test_config_global credential.helper "!f() {
		cat >/dev/null
		echo capability[]=authtype
		echo authtype=Bearer
		echo credential=pack-token
	}; f" &&
	fetch_pack &&
	printf "%s\n" "GET||" "GET||" \
		"GET||Bearer pack-token" "GET||Bearer pack-token" \
		"GET||Bearer pack-token" "GET||Bearer pack-token" >expect &&
	test_cmp expect "$HTTPD_ROOT_PATH/pack-retry.requests"
'

test_expect_success 'parallel packfile URI fetch completes after HTTP 503 and 429' '
	test_config_global http.maxRetries 3 &&
	read object pack uri <no-ref-uris &&
	test_when_finished "git -C \"$P\" config --replace-all \
		uploadpack.blobpackfileuri \"$object $pack $uri\" \"^$object \"" &&
	git -C "$P" config --replace-all uploadpack.blobpackfileuri \
		"$object $pack $HTTPD_URL/pack_retry/mypack-$pack.pack" "^$object " &&
	printf "%s\n" 503 429 200 >"$HTTPD_ROOT_PATH/pack-retry.responses" &&
	>"$HTTPD_ROOT_PATH/pack-retry.requests" &&
	GIT_TEST_SIDEBAND_ALL=1 git -c protocol.version=2 \
		-c fetch.uriprotocols=http -c fetch.packfileUriJobs=2 \
		clone "$HTTPD_URL/smart/http_parent" http_child-retry &&
	test_line_count = 3 "$HTTPD_ROOT_PATH/pack-retry.requests"
'

test_expect_success 'parallel URI progress respects quiet and no-progress' '
	for option in --quiet --no-progress
	do
		GIT_TEST_SIDEBAND_ALL=1 \
		git -c protocol.version=2 -c fetch.uriprotocols=http \
			-c fetch.packfileUriJobs=2 clone "$option" \
			"$HTTPD_URL/smart/http_parent" "http_child-$option" \
			2>no-ref-progress &&
		test_grep ! -E "Fetching packs|Receiving objects|^bytes " no-ref-progress ||
		return 1
	done
'

test_expect_success 'parallel URI progress preserves worker errors' '
	test_when_finished "mv missing.pack \"$HTTPD_DOCUMENT_ROOT_PATH/mypack-$(cat packh).pack\"" &&
	mv "$HTTPD_DOCUMENT_ROOT_PATH/mypack-$(cat packh).pack" missing.pack &&
	test_must_fail env GIT_TEST_SIDEBAND_ALL=1 \
		git -c protocol.version=2 -c fetch.uriprotocols=http \
		-c fetch.packfileUriJobs=2 clone --progress \
		"$HTTPD_URL/smart/http_parent" http_child-missing \
		2>no-ref-error &&
	test_grep "404" no-ref-error &&
	test_grep ! "Fetching packs: 100%.*done" no-ref-error
'

test_expect_success 'packfile URIs with fetch instead of clone' '
	P="$HTTPD_DOCUMENT_ROOT_PATH/http_parent" &&
	rm -rf "$P" http_child log &&

	git init "$P" &&
	git -C "$P" config "uploadpack.allowsidebandall" "true" &&

	echo my-blob >"$P/my-blob" &&
	git -C "$P" add my-blob &&
	git -C "$P" commit -m x &&

	configure_exclusion "$P" my-blob >h &&

	git init http_child &&

	GIT_TEST_SIDEBAND_ALL=1 \
	git -C http_child -c protocol.version=2 \
		-c fetch.uriprotocols=http,https \
		fetch "$HTTPD_URL/smart/http_parent"
'

test_expect_success 'packfile URI preserves an existing keep file' '
	P="$HTTPD_DOCUMENT_ROOT_PATH/http_parent" &&
	rm -rf "$P" http_child keep.expect &&

	git init "$P" &&
	git -C "$P" config uploadpack.allowsidebandall true &&

	echo my-blob >"$P/my-blob" &&
	git -C "$P" add my-blob &&
	git -C "$P" commit -m x &&
	configure_exclusion "$P" my-blob >h &&

	git init http_child &&
	packhash=$(cat packh) &&
	keep="http_child/.git/objects/pack/pack-$packhash.keep" &&
	echo pre-existing >"$keep" &&
	cp "$keep" keep.expect &&

	GIT_TEST_SIDEBAND_ALL=1 \
	git -C http_child -c protocol.version=2 \
		-c fetch.uriprotocols=http,https \
		fetch "$HTTPD_URL/smart/http_parent" &&

	test_path_is_file \
		"http_child/.git/objects/pack/pack-$packhash.pack" &&
	test_path_is_file \
		"http_child/.git/objects/pack/pack-$packhash.idx" &&
	test_cmp keep.expect "$keep" &&
	git -C http_child cat-file -e "$(cat h)"
'

test_expect_success 'fetching with valid packfile URI but invalid hash fails' '
	P="$HTTPD_DOCUMENT_ROOT_PATH/http_parent" &&
	rm -rf "$P" http_child log &&

	git init "$P" &&
	git -C "$P" config "uploadpack.allowsidebandall" "true" &&

	echo my-blob >"$P/my-blob" &&
	git -C "$P" add my-blob &&
	echo other-blob >"$P/other-blob" &&
	git -C "$P" add other-blob &&
	git -C "$P" commit -m x &&

	configure_exclusion "$P" my-blob >h &&
	# Configure a URL for other-blob. Just reuse the hash of the object as
	# the hash of the packfile, since the hash does not matter for this
	# test as long as it is not the hash of the pack, and it is of the
	# expected length.
	git -C "$P" hash-object other-blob >objh &&
	git -C "$P" pack-objects "$HTTPD_DOCUMENT_ROOT_PATH/mypack" <objh >packh &&
	git -C "$P" config --add \
		"uploadpack.blobpackfileuri" \
		"$(cat objh) $(cat objh) $HTTPD_URL/dumb/mypack-$(cat packh).pack" &&

	test_must_fail env GIT_TEST_SIDEBAND_ALL=1 \
		git -c protocol.version=2 \
		-c fetch.uriprotocols=http,https \
		clone "$HTTPD_URL/smart/http_parent" http_child 2>err &&
	test_grep "pack downloaded from.*does not match expected hash" err
'

test_expect_success 'packfile-uri with transfer.fsckobjects' '
	P="$HTTPD_DOCUMENT_ROOT_PATH/http_parent" &&
	rm -rf "$P" http_child log &&

	git init "$P" &&
	git -C "$P" config "uploadpack.allowsidebandall" "true" &&

	echo my-blob >"$P/my-blob" &&
	git -C "$P" add my-blob &&
	git -C "$P" commit -m x &&

	configure_exclusion "$P" my-blob >h &&

	sane_unset GIT_TEST_SIDEBAND_ALL &&
	git -c protocol.version=2 -c transfer.fsckobjects=1 \
		-c fetch.uriprotocols=http,https \
		clone "$HTTPD_URL/smart/http_parent" http_child &&

	# Ensure that there are exactly 2 packfiles with associated .idx
	ls http_child/.git/objects/pack/*.pack \
	    http_child/.git/objects/pack/*.idx >filelist &&
	test_line_count = 4 filelist
'

test_expect_success 'packfile-uri with transfer.fsckobjects fails on bad object' '
	P="$HTTPD_DOCUMENT_ROOT_PATH/http_parent" &&
	rm -rf "$P" http_child log &&

	git init "$P" &&
	git -C "$P" config "uploadpack.allowsidebandall" "true" &&

	cat >bogus-commit <<-EOF &&
	tree $EMPTY_TREE
	author Bugs Bunny 1234567890 +0000
	committer Bugs Bunny <bugs@bun.ni> 1234567890 +0000

	This commit object intentionally broken
	EOF
	BOGUS=$(git -C "$P" hash-object -t commit -w --stdin --literally <bogus-commit) &&
	git -C "$P" branch bogus-branch "$BOGUS" &&

	echo my-blob >"$P/my-blob" &&
	git -C "$P" add my-blob &&
	git -C "$P" commit -m x &&

	configure_exclusion "$P" my-blob >h &&

	sane_unset GIT_TEST_SIDEBAND_ALL &&
	test_must_fail git -c protocol.version=2 -c transfer.fsckobjects=1 \
		-c fetch.uriprotocols=http,https \
		clone "$HTTPD_URL/smart/http_parent" http_child 2>error &&
	test_grep "invalid author/committer line - missing email" error
'

test_expect_success 'packfile-uri with transfer.fsckobjects succeeds when .gitmodules is separate from tree' '
	P="$HTTPD_DOCUMENT_ROOT_PATH/http_parent" &&
	rm -rf "$P" http_child &&

	git init "$P" &&
	git -C "$P" config "uploadpack.allowsidebandall" "true" &&

	echo "[submodule libfoo]" >"$P/.gitmodules" &&
	echo "path = include/foo" >>"$P/.gitmodules" &&
	echo "url = git://example.com/git/lib.git" >>"$P/.gitmodules" &&
	git -C "$P" add .gitmodules &&
	git -C "$P" commit -m x &&

	configure_exclusion "$P" .gitmodules >h &&

	sane_unset GIT_TEST_SIDEBAND_ALL &&
	git -c protocol.version=2 -c transfer.fsckobjects=1 \
		-c fetch.uriprotocols=http,https \
		clone "$HTTPD_URL/smart/http_parent" http_child &&

	# Ensure that there are exactly 2 packfiles with associated .idx
	ls http_child/.git/objects/pack/*.pack \
	    http_child/.git/objects/pack/*.idx >filelist &&
	test_line_count = 4 filelist
'

test_expect_success 'packfile-uri with transfer.fsckobjects fails when .gitmodules separate from tree is invalid' '
	P="$HTTPD_DOCUMENT_ROOT_PATH/http_parent" &&
	rm -rf "$P" http_child err &&

	git init "$P" &&
	git -C "$P" config "uploadpack.allowsidebandall" "true" &&

	echo "[submodule \"..\"]" >"$P/.gitmodules" &&
	echo "path = include/foo" >>"$P/.gitmodules" &&
	echo "url = git://example.com/git/lib.git" >>"$P/.gitmodules" &&
	git -C "$P" add .gitmodules &&
	git -C "$P" commit -m x &&

	configure_exclusion "$P" .gitmodules >h &&

	sane_unset GIT_TEST_SIDEBAND_ALL &&
	test_must_fail git -c protocol.version=2 -c transfer.fsckobjects=1 \
		-c fetch.uriprotocols=http,https \
		clone "$HTTPD_URL/smart/http_parent" http_child 2>err &&
	test_grep "disallowed submodule name" err
'

test_expect_success 'packfile-uri path redacted in trace' '
	P="$HTTPD_DOCUMENT_ROOT_PATH/http_parent" &&
	rm -rf "$P" http_child log &&

	git init "$P" &&
	git -C "$P" config "uploadpack.allowsidebandall" "true" &&

	echo my-blob >"$P/my-blob" &&
	git -C "$P" add my-blob &&
	git -C "$P" commit -m x &&

	git -C "$P" hash-object my-blob >objh &&
	git -C "$P" pack-objects "$HTTPD_DOCUMENT_ROOT_PATH/mypack" <objh >packh &&
	git -C "$P" config --add \
		"uploadpack.blobpackfileuri" \
		"$(cat objh) $(cat packh) $HTTPD_URL/dumb/mypack-$(cat packh).pack" &&

	GIT_TRACE_PACKET="$(pwd)/log" \
	git -c protocol.version=2 \
		-c fetch.uriprotocols=http,https \
		clone "$HTTPD_URL/smart/http_parent" http_child &&

	test_grep -F "clone< \\1$(cat packh) $HTTPD_URL/<redacted>" log
'

test_expect_success 'packfile-uri path not redacted in trace when GIT_TRACE_REDACT=0' '
	P="$HTTPD_DOCUMENT_ROOT_PATH/http_parent" &&
	rm -rf "$P" http_child log &&

	git init "$P" &&
	git -C "$P" config "uploadpack.allowsidebandall" "true" &&

	echo my-blob >"$P/my-blob" &&
	git -C "$P" add my-blob &&
	git -C "$P" commit -m x &&

	git -C "$P" hash-object my-blob >objh &&
	git -C "$P" pack-objects "$HTTPD_DOCUMENT_ROOT_PATH/mypack" <objh >packh &&
	git -C "$P" config --add \
		"uploadpack.blobpackfileuri" \
		"$(cat objh) $(cat packh) $HTTPD_URL/dumb/mypack-$(cat packh).pack" &&

	GIT_TRACE_PACKET="$(pwd)/log" \
	GIT_TRACE_REDACT=0 \
	git -c protocol.version=2 \
		-c fetch.uriprotocols=http,https \
		clone "$HTTPD_URL/smart/http_parent" http_child &&

	test_grep -F "clone< \\1$(cat packh) $HTTPD_URL/dumb/mypack-$(cat packh).pack" log
'

test_expect_success 'http:// --negotiate-only' '
	SERVER="$HTTPD_DOCUMENT_ROOT_PATH/server" &&
	URI="$HTTPD_URL/smart/server" &&

	setup_negotiate_only "$SERVER" "$URI" &&

	git -c protocol.version=2 -C client fetch \
		--no-tags \
		--negotiate-only \
		--negotiation-tip=$(git -C client rev-parse HEAD) \
		origin >out &&
	COMMON=$(git -C "$SERVER" rev-parse two) &&
	test_grep "$COMMON" out
'

test_expect_success 'http:// --negotiate-only without wait-for-done support' '
	SERVER="server" &&
	URI="$HTTPD_URL/one_time_script/server" &&

	setup_negotiate_only "$SERVER" "$URI" &&

	write_script "$HTTPD_ROOT_PATH/one-time-script" <<-\EOF &&
	sed "s/ wait-for-done/ xxxx-xxx-xxxx/" "$1"
	EOF

	test_must_fail git -c protocol.version=2 -C client fetch \
		--no-tags \
		--negotiate-only \
		--negotiation-tip=$(git -C client rev-parse HEAD) \
		origin 2>err &&
	test_grep "server does not support wait-for-done" err
'

test_expect_success 'http:// --negotiate-only with protocol v0' '
	SERVER="$HTTPD_DOCUMENT_ROOT_PATH/server" &&
	URI="$HTTPD_URL/smart/server" &&

	setup_negotiate_only "$SERVER" "$URI" &&

	test_must_fail git -c protocol.version=0 -C client fetch \
		--no-tags \
		--negotiate-only \
		--negotiation-tip=$(git -C client rev-parse HEAD) \
		origin 2>err &&
	test_grep "negotiate-only requires protocol v2" err
'

# DO NOT add non-httpd-specific tests here, because the last part of this
# test script is only executed when httpd is available and enabled.

test_done
