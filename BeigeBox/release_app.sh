#!/bin/sh
# Build a Beige Box.app that runs on any Mac, Apple Silicon or Intel, with the libraries
# inside it. It's built in a temporary folder; the working copy isn't touched.
# Usage: BeigeBox/release_app.sh <libraries from release_libs.sh> <output folder>
# IDENTITY="Developer ID Application: ..." signs it for Apple's notarization.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIBS_IN="$(cd "$1" && pwd)"
mkdir -p "$2"
OUT="$(cd "$2" && pwd)"
MIN=11.0
JOBS=$(( $(sysctl -n hw.ncpu) / 2 ))
WORK="$(mktemp -d /tmp/beigebox-app.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT
cp -R "$LIBS_IN" "$WORK/libs"

build() {
  a=$1; host=arm-apple-darwin20; [ "$a" = x86_64 ] && host=x86_64-apple-darwin20
  mkdir "$WORK/$a"
  (cd "$ROOT" && git ls-files -coz --exclude-standard BasiliskII | while IFS= read -r -d '' f; do
    [ -e "$f" ] && printf '%s\0' "$f"; done | xargs -0 tar -cf -) | tar -xf - -C "$WORK/$a"
  cd "$WORK/$a/BasiliskII/src/Unix"
  arch="-arch $a -mmacosx-version-min=$MIN"
  # The working copy's configure script, unless configure.ac has changed since
  U="$ROOT/BasiliskII/src/Unix"
  if [ "$U/configure" -nt "$U/configure.ac" ] && [ -f "$U/config.h.in" ]; then
    cp "$U/configure" "$U/config.h.in" .
  else NO_CONFIGURE=1 ./autogen.sh; fi
  ./configure --build=$host --host=$host --enable-sdl-video --enable-sdl-audio --without-gtk \
    --without-vdeplug --disable-jit-compiler \
    CC="clang $arch" CXX="clang++ $arch" CPPFLAGS="-I$WORK/libs/include" \
    LDFLAGS="-L$WORK/libs/lib -Wl,-rpath,@executable_path/../Frameworks -Wl,-rpath,$WORK/libs/lib" \
    sdl2_CFLAGS="-I$WORK/libs/include/SDL2 -D_THREAD_SAFE" sdl2_LIBS="-lSDL2main -lSDL2" &&
  make -j "$JOBS" &&
  install_name_tool -delete_rpath "$WORK/libs/lib" BasiliskII		# Only for configure's tests
}
pids=
for a in arm64 x86_64; do
  ( (build $a) > "$WORK/$a.log" 2>&1 ||
    { cp "$WORK/$a.log" "$OUT/"; echo "FAILED, see $OUT/$a.log" >&2; exit 1; } ) & pids="$pids $!"
done
for p in $pids; do wait "$p"; done
# The emulated serial and timer chips need direct addressing
for a in arm64 x86_64; do
  grep -E "^Addressing mode .*: direct" "$WORK/$a.log" || { echo "Wrong addressing mode for $a" >&2; exit 1; }
done
for a in arm64 x86_64; do strip -x "$WORK/$a/BasiliskII/src/Unix/BasiliskII"; done
lipo -create "$WORK"/arm64/BasiliskII/src/Unix/BasiliskII "$WORK"/x86_64/BasiliskII/src/Unix/BasiliskII -output "$WORK/BasiliskII"
BIN="$WORK/BasiliskII" LIBS="$LIBS_IN" HFSUTILS="$LIBS_IN" ARCHS="arm64 x86_64" sh "$ROOT/BeigeBox/make_app.sh" "$OUT"
APP="$OUT/Beige Box.app"

# Nothing in it may need Homebrew, be for one processor only, or tell about this Mac's user
find "$APP" -type f -perm -u+x | while IFS= read -r f; do
  file -b "$f" | grep -q Mach-O || continue
  for a in arm64 x86_64; do
    lipo "$f" -verify_arch $a || { echo "Not for $a: $f" >&2; exit 1; }
  done
  if otool -L "$f" | grep -E "^.(/opt|/usr/local)"; then echo "Needs a library from this Mac: $f" >&2; exit 1; fi
  if ! vtool -show-build "$f" | awk '/^ *cmd /{ old = /VERSION_MIN/ } /minos/ || (old && /^ *version /){ if ($2 + 0 > '$MIN') exit 1 }'; then
    echo "Too new for macOS $MIN: $f" >&2; exit 1; fi
done
if grep -r -a -l -F -e "$HOME" "$APP"; then echo "These hold this Mac's home folder path" >&2; exit 1; fi
