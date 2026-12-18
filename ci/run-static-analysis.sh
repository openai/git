#!/bin/sh
#
# Perform various static code analysis checks
#

. ${0%/*}/lib.sh

cbmc_log=$(mktemp) || exit 1
for arch in SHA1DC_X86 SHA1DC_ARM64
do
	cbmc -D"$arch" --little-endian --unwind 81 \
		--unwindset ubc_finish.0:33 --unwinding-assertions \
		--bounds-check --pointer-check --undefined-shift-check \
		--signed-overflow-check --verbosity 4 \
		sha1dc/tests/check-ubc.c sha1dc/ubc_check.c >"$cbmc_log" || {
		sed '/: SUCCESS$/d' "$cbmc_log"
		rm -f "$cbmc_log"
		exit 1
	}
	grep -F "hardware filter matches the portable SHA1DC mask: SUCCESS" "$cbmc_log" || exit 1
done
rm -f "$cbmc_log"

make coccicheck

set +x

fail=
for cocci_patch in tools/coccinelle/*.patch
do
	if test -s "$cocci_patch"
	then
		echo "$(tput setaf 1)Coccinelle suggests the following changes in '$cocci_patch':$(tput sgr0)"
		cat "$cocci_patch"
		fail=UnfortunatelyYes
	fi
done

if test -n "$fail"
then
	echo "$(tput setaf 1)error: Coccinelle suggested some changes$(tput sgr0)"
	exit 1
fi

make check-headers ||
exit 1

make check-pot

${0%/*}/check-unsafe-assertions.sh

save_good_tree
