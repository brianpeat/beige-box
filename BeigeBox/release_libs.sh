#!/bin/sh
# Build the libraries that Beige Box needs, for Apple Silicon and Intel and for older
# versions of macOS than this one, from their makers' source code.
# Usage: BeigeBox/release_libs.sh <folder with the source archives> [output folder]
# The archives, which this script checks but doesn't download:
#   https://github.com/libsdl-org/SDL/releases/download/release-3.4.22/SDL3-3.4.22.tar.gz
#   https://github.com/libsdl-org/sdl2-compat/releases/download/release-2.32.76/sdl2-compat-2.32.76.tar.gz
#   https://ftp.gnu.org/gnu/gmp/gmp-6.3.0.tar.xz
#   https://ftp.gnu.org/gnu/mpfr/mpfr-4.2.2.tar.xz
#   https://ftp.mars.org/hfs/hfsutils-3.2.6.tar.gz
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$(cd "$1" && pwd)"
OUT="${2:-$ROOT/build/libs}"
MIN=11.0
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
JOBS=$(( $(sysctl -n hw.ncpu) / 4 + 1 ))		# Three builds run side by side
export PKG_CONFIG=false		# Keep Homebrew's libraries out

# The paths have spaces, which these packages' build scripts can't handle
WORK="$(mktemp -d /tmp/beigebox-libs.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

(cd "$SRC" && shasum -a 256 -c - <<SUMS
60311d7eb782ba4db8dcf29c01c25e04071973a464a31dd96016dcdbe3ec9427  SDL3-3.4.22.tar.gz
36494b2094f0db24abdc8881c00ac584dc2e2b610d32cb2ffcd6aeac61eea936  sdl2-compat-2.32.76.tar.gz
a3c2b80201b89e68616f4ad30bc66aee4927c3ce50e33929ca819d5c43538898  gmp-6.3.0.tar.xz
b67ba0383ef7e8a8563734e2e889ef5ec3c3b898a01d00fa0a6869ad81c6ce01  mpfr-4.2.2.tar.xz
bc9d22d6d252b920ec9cdf18e00b7655a6189b3f34f42e58d5bb152957289840  hfsutils-3.2.6.tar.gz
SUMS
)
for f in "$SRC"/SDL3-3.4.22.tar.gz "$SRC"/sdl2-compat-2.32.76.tar.gz "$SRC"/gmp-6.3.0.tar.xz \
  "$SRC"/mpfr-4.2.2.tar.xz "$SRC"/hfsutils-3.2.6.tar.gz; do tar -xf "$f" -C "$WORK"; done

log() {
  name=$1; shift
  if ("$@") > "$WORK/$name.log" 2>&1; then echo "Built $name"
  else echo "FAILED: $name" >&2; tail -40 "$WORK/$name.log" >&2; exit 1; fi
}

# SDL: CMake builds both processors at once
sdl() {
  cmake -S "$WORK/$1" -B "$WORK/$1-build" -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$WORK/all" \
    "-DCMAKE_OSX_ARCHITECTURES=arm64;x86_64" -DCMAKE_OSX_DEPLOYMENT_TARGET=$MIN -DCMAKE_PREFIX_PATH="$WORK/all" \
    -DCMAKE_IGNORE_PREFIX_PATH="/opt/homebrew;/usr/local" $2 &&
  cmake --build "$WORK/$1-build" -j "$JOBS" && cmake --install "$WORK/$1-build"
}
# GMP, MPFR and hfsutils: once for each processor
gnu() { # <package> <arch> <options>
  pkg=$1; a=$2; shift 2
  host=aarch64-apple-darwin20; [ "$a" = x86_64 ] && host=x86_64-apple-darwin20
  rm -rf "$WORK/$pkg-$a"; cp -R "$WORK/$pkg" "$WORK/$pkg-$a"; cd "$WORK/$pkg-$a"
  # hfsutils is from the 1990s: it takes these from the environment, and doesn't know arm64
  [ $pkg != hfsutils-3.2.6 ] || cp "$ROOT/BasiliskII/src/Unix/config.sub" "$ROOT/BasiliskII/src/Unix/config.guess" .
  CC="clang -arch $a -mmacosx-version-min=$MIN" CFLAGS="$FLAGS" ./configure --host=$host --prefix="$WORK/$a" "$@" &&
  make -j "$JOBS" && make $INSTALL
}
(
  log SDL3 sdl SDL3-3.4.22 "-DSDL_SHARED=ON -DSDL_STATIC=OFF -DSDL_TESTS=OFF -DSDL_EXAMPLES=OFF"
  log sdl2-compat sdl sdl2-compat-2.32.76 "-DSDL2COMPAT_TESTS=OFF"
) & jobs=$!
for a in arm64 x86_64; do
  mkdir -p "$WORK/$a"
  (
    FLAGS=-O2 INSTALL=install
    log gmp-$a gnu gmp-6.3.0 $a --enable-static --disable-shared --with-pic $([ $a = x86_64 ] && echo --enable-fat)
    log mpfr-$a gnu mpfr-4.2.2 $a --enable-static --disable-shared --with-pic --with-gmp="$WORK/$a"
    INSTALL=all FLAGS="-O2 -std=gnu89 -Wno-implicit-function-declaration -Wno-implicit-int"
    log hfsutils-$a gnu hfsutils-3.2.6 $a --without-tcl --without-tk
  ) & jobs="$jobs $!"
done
for j in $jobs; do wait "$j"; done

(cd "$OUT" && rm -rf lib include bin licenses COPYING)		# Only what this script makes
mkdir -p "$OUT/lib" "$OUT/include" "$OUT/bin" "$OUT/licenses"
cp -R "$WORK/all/include/SDL2" "$WORK/arm64/include/mpfr.h" "$WORK/arm64/include/mpf2mpfr.h" "$OUT/include/"
for a in arm64 x86_64; do cp "$WORK/$a/include/gmp.h" "$OUT/include/gmp-$a.h"; done
printf '#ifdef __x86_64__\n#include "gmp-x86_64.h"\n#else\n#include "gmp-arm64.h"\n#endif\n' > "$OUT/include/gmp.h"
for l in gmp mpfr; do lipo -create "$WORK"/arm64/lib/lib$l.a "$WORK"/x86_64/lib/lib$l.a -output "$OUT/lib/lib$l.a"; done
cp "$WORK/all/lib/libSDL3.0.dylib" "$WORK/all/lib/libSDL2-2.0.0.dylib" "$OUT/lib/"
cp "$WORK/all/lib/libSDL2main.a" "$OUT/lib/" 2>/dev/null || true
ln -s libSDL2-2.0.0.dylib "$OUT/lib/libSDL2.dylib"
# sdl2-compat looks for this name next to itself
mv "$OUT/lib/libSDL3.0.dylib" "$OUT/lib/libSDL3.dylib"
install_name_tool -id @rpath/libSDL3.dylib "$OUT/lib/libSDL3.dylib"
install_name_tool -id @rpath/libSDL2-2.0.0.dylib "$OUT/lib/libSDL2-2.0.0.dylib"
for t in hmount humount hls hcopy hdel hmkdir hrmdir hrename hformat hvol; do
  lipo -create "$WORK/hfsutils-3.2.6-arm64/$t" "$WORK/hfsutils-3.2.6-x86_64/$t" -output "$OUT/bin/$t" 2>/dev/null ||
  lipo -create "$WORK/hfsutils-3.2.6-arm64/hfsutil" "$WORK/hfsutils-3.2.6-x86_64/hfsutil" -output "$OUT/bin/$t"
done
cp "$WORK/hfsutils-3.2.6/COPYING" "$OUT/COPYING"
cp "$WORK/SDL3-3.4.22/LICENSE.txt" "$OUT/licenses/SDL3.txt"
cp "$WORK/sdl2-compat-2.32.76/LICENSE.txt" "$OUT/licenses/sdl2-compat.txt"
cp "$WORK/gmp-6.3.0/COPYING.LESSERv3" "$OUT/licenses/GMP and MPFR (LGPL 3).txt"
cp "$WORK/gmp-6.3.0/COPYINGv3" "$OUT/licenses/GPL 3.txt"
cp "$WORK/hfsutils-3.2.6/COPYING" "$OUT/licenses/hfsutils (GPL 2).txt"
echo "Built $OUT"
