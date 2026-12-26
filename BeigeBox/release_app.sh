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

# build <processor> <BasiliskII or SheepShaver>
build() {
  a=$1; p=$2; host=arm-apple-darwin20; [ "$a" = x86_64 ] && host=x86_64-apple-darwin20
  jit=--disable-jit-compiler; [ $p = SheepShaver ] && jit=--disable-jit
  mkdir "$WORK/$a-$p"
  # SheepShaver uses many of Basilisk II's sources
  (cd "$ROOT" && git ls-files -coz --exclude-standard BasiliskII SheepShaver | while IFS= read -r -d '' f; do
    [ -e "$f" ] && printf '%s\0' "$f"; done | xargs -0 tar -cf -) | tar -xf - -C "$WORK/$a-$p"
  cd "$WORK/$a-$p/$p/src/Unix"
  arch="-arch $a -mmacosx-version-min=$MIN"
  # The working copy's configure script, unless configure.ac has changed since
  U="$ROOT/$p/src/Unix"
  if [ -f "$U/configure" ] && [ "$U/configure" -nt "$U/configure.ac" ] && [ -f "$U/config.h.in" ]; then
    cp "$U/configure" "$U/config.h.in" .
  else NO_CONFIGURE=1 ./autogen.sh; fi
  ./configure --build=$host --host=$host --enable-sdl-video --enable-sdl-audio --without-gtk \
    --without-esd --without-vdeplug $jit \
    CC="clang $arch" CXX="clang++ $arch" CPPFLAGS="-I$WORK/libs/include" \
    LDFLAGS="-L$WORK/libs/lib -Wl,-rpath,@executable_path/../Frameworks -Wl,-rpath,$WORK/libs/lib" \
    sdl2_CFLAGS="-I$WORK/libs/include/SDL2 -D_THREAD_SAFE" sdl2_LIBS="-lSDL2main -lSDL2" &&
  make -j "$JOBS" &&
  install_name_tool -delete_rpath "$WORK/libs/lib" $p		# Only for configure's tests
}
for p in BasiliskII SheepShaver; do
  pids=
  for a in arm64 x86_64; do
    ( (build $a $p) > "$WORK/$a-$p.log" 2>&1 ||
      { cp "$WORK/$a-$p.log" "$OUT/"; echo "FAILED, see $OUT/$a-$p.log" >&2; exit 1; } ) & pids="$pids $!"
  done
  for i in $pids; do wait "$i"; done
  # Basilisk II's emulated serial and timer chips need direct addressing
  mode=direct; [ $p = SheepShaver ] && mode=real
  for a in arm64 x86_64; do
    grep -E "^Addressing mode .*: $mode" "$WORK/$a-$p.log" || { echo "Wrong addressing mode for $p, $a" >&2; exit 1; }
    strip -x "$WORK/$a-$p/$p/src/Unix/$p"
  done
  lipo -create "$WORK"/*-$p/$p/src/Unix/$p -output "$WORK/$p"
done
BIN="$WORK/BasiliskII" PPC_BIN="$WORK/SheepShaver" LIBS="$LIBS_IN" HFSUTILS="$LIBS_IN" ARCHS="arm64 x86_64" sh "$ROOT/BeigeBox/make_app.sh" "$OUT"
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
