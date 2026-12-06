#!/bin/bash
# Cross-compile fully static squeezelite (musl) for the Snapcast Bridge plugin.
# Needs: git, cmake, make, python3 with 'pip install ziglang'.
# Usage: build.sh <zig-target> <lms-bin-arch>
#   e.g. build.sh x86_64-linux-musl x86_64-linux
set -euo pipefail

TARGET=$1
ARCH=$2
ROOT=${ROOT:-$PWD/sqbuild}
SRC=$ROOT/src
WORK=$ROOT/work/$TARGET
PREFIX=$WORK/prefix
OUT=$ROOT/out/$ARCH
JOBS=$(nproc)

mkdir -p "$SRC" "$WORK" "$PREFIX" "$OUT" "$ROOT/tools"

# zig as cross C compiler
for t in cc c++ ar ranlib; do
	cat > "$ROOT/tools/zig-$t-$TARGET" <<EOF
#!/bin/sh
exec python3 -m ziglang $( [ $t = cc ] && echo "cc -target $TARGET" || ([ $t = c++ ] && echo "c++ -target $TARGET" || echo $t) ) "\$@"
EOF
	chmod +x "$ROOT/tools/zig-$t-$TARGET"
done
export CC="$ROOT/tools/zig-cc-$TARGET" CXX="$ROOT/tools/zig-c++-$TARGET"
export AR="$ROOT/tools/zig-ar-$TARGET" RANLIB="$ROOT/tools/zig-ranlib-$TARGET"
export CFLAGS="-O2 -fPIC" ZIG_GLOBAL_CACHE_DIR=$ROOT/zigcache

case $TARGET in
	x86_64*)  PROC=x86_64 ;;
	aarch64*) PROC=aarch64 ;;
	arm*)     PROC=arm ;;
esac

fetch() { # repo tag dir
	[ -d "$SRC/$3" ] || git clone -q --depth 1 --branch "$2" "https://github.com/$1.git" "$SRC/$3"
}

fetch xiph/ogg            v1.3.6   ogg
fetch xiph/flac           1.5.0    flac
fetch xiph/vorbis         v1.3.7   vorbis
fetch xiph/opus           v1.6.1   opus
fetch xiph/opusfile       v0.12    opusfile
fetch knik0/faad2         2.11.4   faad2
fetch libsdl-org/mpg123   v1.30.0  mpg123
fetch PortAudio/portaudio v19.7.0  portaudio

cm() { # name srcdir [cmake args]
	local name=$1 dir=$2; shift 2
	[ -f "$WORK/.done-$name" ] && return
	echo ">>> $TARGET: $name"
	rm -rf "$WORK/b-$name"
	cmake -S "$dir" -B "$WORK/b-$name" -G "Unix Makefiles" \
		-DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_PROCESSOR=$PROC \
		-DCMAKE_C_COMPILER="$CC" -DCMAKE_CXX_COMPILER="$CXX" \
		-DCMAKE_AR="$AR" -DCMAKE_RANLIB="$RANLIB" \
		-DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$PREFIX" -DCMAKE_INSTALL_LIBDIR=lib \
		-DCMAKE_PREFIX_PATH="$PREFIX" -DCMAKE_FIND_ROOT_PATH="$PREFIX" \
		-DBUILD_SHARED_LIBS=OFF -DBUILD_TESTING=OFF -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
		"$@" > "$WORK/log-$name.txt" 2>&1
	cmake --build "$WORK/b-$name" -j "$JOBS" >> "$WORK/log-$name.txt" 2>&1
	cmake --install "$WORK/b-$name" >> "$WORK/log-$name.txt" 2>&1
	touch "$WORK/.done-$name"
}

cm ogg      "$SRC/ogg"      -DINSTALL_DOCS=OFF
cm flac     "$SRC/flac"     -DBUILD_CXXLIBS=OFF -DBUILD_PROGRAMS=OFF -DBUILD_EXAMPLES=OFF -DBUILD_DOCS=OFF -DINSTALL_MANPAGES=OFF -DWITH_OGG=OFF -DWITH_STACK_PROTECTOR=OFF
cm vorbis   "$SRC/vorbis"
cm opus     "$SRC/opus"     -DOPUS_BUILD_PROGRAMS=OFF -DOPUS_BUILD_TESTING=OFF
if [ ! -f "$WORK/.done-opusfile" ]; then
	echo ">>> $TARGET: opusfile"
	mkdir -p "$WORK/b-opusfile" "$PREFIX/include/opus"
	for f in info internal opusfile stream; do
		$CC $CFLAGS -DOP_DISABLE_HTTP -I"$SRC/opusfile/include" -I"$PREFIX/include" -I"$PREFIX/include/opus" \
			-c "$SRC/opusfile/src/$f.c" -o "$WORK/b-opusfile/$f.o"
	done
	$AR rcs "$PREFIX/lib/libopusfile.a" "$WORK"/b-opusfile/*.o
	cp "$SRC/opusfile/include/opusfile.h" "$PREFIX/include/opus/"
	touch "$WORK/.done-opusfile"
fi
cm faad2    "$SRC/faad2"    -DFAAD_BUILD_CLI=OFF
cm mpg123   "$SRC/mpg123/ports/cmake" -DBUILD_PROGRAMS=OFF -DBUILD_LIBOUT123=OFF -DBUILD_LIBSYN123=OFF
cm portaudio "$SRC/portaudio" -DPA_USE_ALSA=OFF -DPA_USE_JACK=OFF -DPA_USE_OSS=OFF -DPA_BUILD_SHARED_LIBS=OFF -DPA_BUILD_STATIC=ON

echo ">>> $TARGET: squeezelite"
if [ ! -d "$SRC/squeezelite" ]; then
	git clone -q https://github.com/ralph-irving/squeezelite.git "$SRC/squeezelite"
	git -C "$SRC/squeezelite" checkout -q cc7ee7c0d00bd2aa691a574a7d429d5cd13c858b
fi
rm -rf "$WORK/squeezelite" && cp -r "$SRC/squeezelite" "$WORK/squeezelite"
cd "$WORK/squeezelite"
make -s clean >/dev/null 2>&1 || true
make -s -j "$JOBS" \
	CC="$CC" \
	OPTS="-DLINKALL -DOPUS -DPORTAUDIO -DNO_MAD" \
	CFLAGS="-O2 -Wall -fcommon -std=gnu99 -I$PREFIX/include -I$PREFIX/include/opus" \
	LDFLAGS="-static -L$PREFIX/lib" \
	> "$WORK/log-squeezelite.txt" 2>&1 || { tail -30 "$WORK/log-squeezelite.txt"; exit 1; }

cp squeezelite "$OUT/squeezelite"
echo ">>> $TARGET: done -> $OUT/squeezelite"
