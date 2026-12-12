#!/usr/bin/env bash
# Link the native API statically. Bundled tools such as curl can still
# use ordinary zlib, and users need no extra shared library.
set -euo pipefail

version=2.3.3
sha256=f9c65aa9c852eb8255b636fd9f07ce1c406f061ec19a2e7d508b318ca0c907d1
work=$RUNNER_TEMP
case "$RUNNER_OS" in
macOS)
	# Match Dugite's oldest supported deployment target.
	export MACOSX_DEPLOYMENT_TARGET=10.15
	;;
Windows)
	# Use the same MinGW compiler as Git. The default CMake generator
	# uses Visual Studio. Both MSYS and native tools accept D:/ paths.
	export CC=cc CMAKE_GENERATOR=Ninja
	work=$(cygpath -am "$work")
	;;
esac

prefix=$work/zlib-ng
mkdir -p "$prefix/doc"
cp "$(dirname "$0")/zlib-ng-init.patch" "$prefix/doc/"

# Use relative archive names so tar never sees a Windows drive letter.
cd "$work"
src=zlib-ng-$version
archive=$src.tar.gz
curl --fail --location --retry 3 --output "$archive" \
	"https://github.com/zlib-ng/zlib-ng/archive/refs/tags/$version.tar.gz"
actual=$(cmake -E sha256sum "$archive")
if test "${actual%% *}" != "$sha256"
then
	echo "zlib-ng archive checksum mismatch" >&2
	exit 1
fi
tar -xzf "$archive"
patch -d "$src" -p1 <"$prefix/doc/zlib-ng-init.patch"

# Git uses level 1 for loose objects and bases appended to thin packs.
# The quick strategy in this version can inflate those files considerably.
cmake -S "$src" -B zlib-build -DCMAKE_C_FLAGS=-DNO_QUICK_STRATEGY \
	-DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$prefix" \
	-DCMAKE_INSTALL_LIBDIR=lib -DBUILD_SHARED_LIBS=OFF \
	-DZLIB_COMPAT=OFF -DBUILD_TESTING=OFF
cmake --build zlib-build --parallel --target install
test -f "$prefix/lib/libz-ng.a"
cp "$archive" "$src/LICENSE.md" "$prefix/doc/"
echo "OPENAI_ZLIB_NG=$prefix" >>"$GITHUB_ENV"
