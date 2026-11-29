#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Builds a minimal, LGPL-only FFmpeg for NotifyMotion as one static xcframework
# (FFmpeg.xcframework = libavformat + libavcodec + libavutil), universal arm64 + x86_64, macOS 15+.
#
# Only what RTSP demuxing needs is enabled: rtsp/rtp/sdp demuxers, tcp/udp/rtp protocols,
# h264/hevc parsers. No decoders, encoders, filters, devices, programs, TLS or external libs.
# Video decoding is done by VideoToolbox in the app, not by FFmpeg.
# Never pass --enable-gpl / --enable-nonfree / --enable-version3 (see docs/LICENSING.md).
#
# Why static: ad-hoc signed builds have no Team ID, and hardened-runtime library validation
# rejects every embedded non-Apple dylib in that case. Static linking keeps library validation
# on. LGPL relinking is possible because the whole app is public GPL source (see README.md here).
#
# Usage: Vendor/FFmpeg/build.sh            (writes Vendor/FFmpeg/FFmpeg.xcframework)
# Needs: Xcode command-line tools, curl, shasum. No nasm/pkg-config (x86 asm is disabled).
set -euo pipefail

FFMPEG_VERSION="9.1"
FFMPEG_SHA256="1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433"
FFMPEG_URL="https://ffmpeg.org/releases/ffmpeg-${FFMPEG_VERSION}.tar.xz"
MIN_MACOS="15.0"
ARCHS=(arm64 x86_64)
LIBS=(libavformat libavcodec libavutil)

HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="$HERE/work"            # git-ignored
SRC="$WORK/ffmpeg-${FFMPEG_VERSION}"
TARBALL="$WORK/ffmpeg-${FFMPEG_VERSION}.tar.xz"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
JOBS="$(sysctl -n hw.ncpu)"

mkdir -p "$WORK"

# 1. Source (pinned by SHA-256)
if [[ ! -f "$TARBALL" ]]; then
  echo "==> Downloading $FFMPEG_URL"
  curl -fL --retry 3 -o "$TARBALL.part" "$FFMPEG_URL"
  mv "$TARBALL.part" "$TARBALL"
fi
echo "$FFMPEG_SHA256  $TARBALL" | shasum -a 256 -c -
rm -rf "$SRC"
tar -xJf "$TARBALL" -C "$WORK"

# 2. Configure + build per architecture
CONFIGURE_FLAGS=(
  --target-os=darwin
  --enable-cross-compile
  --sysroot="$SDK"
  --cc="xcrun clang"
  --disable-everything
  --disable-autodetect
  --disable-programs
  --disable-doc
  --disable-debug
  --enable-static
  --disable-shared
  --enable-pic
  --disable-avdevice
  --disable-avfilter
  --disable-swscale
  --disable-swresample
  --enable-avutil
  --enable-avcodec
  --enable-avformat
  --enable-network
  --enable-protocol=tcp,udp,rtp
  --enable-demuxer=rtsp,rtp,sdp
  --enable-parser=h264,hevc
)

for arch in "${ARCHS[@]}"; do
  echo "==> Building $arch"
  build="$WORK/build-$arch"
  prefix="$WORK/install-$arch"
  rm -rf "$build" "$prefix"
  mkdir -p "$build"
  extra=(--disable-x86asm)
  [[ "$arch" == "arm64" ]] && extra=(--enable-neon)
  (
    cd "$build"
    "$SRC/configure" "${CONFIGURE_FLAGS[@]}" "${extra[@]}" \
      --arch="$arch" \
      --prefix="$prefix" \
      --extra-cflags="-arch $arch -mmacosx-version-min=$MIN_MACOS" \
      --extra-ldflags="-arch $arch -mmacosx-version-min=$MIN_MACOS" \
      > configure.log
    # Licence guard: the configured build must be LGPL.
    grep -q '^License: LGPL version 2.1 or later' configure.log || { echo "ERROR: not LGPL"; tail -20 configure.log; exit 1; }
    make -j"$JOBS" > make.log 2>&1 || { tail -40 make.log; exit 1; }
    make install > /dev/null
  )
  # One archive per arch with all three libraries
  libtool -static -no_warning_for_no_symbols -o "$prefix/libffmpeg.a" \
    "$prefix/lib/libavformat.a" "$prefix/lib/libavcodec.a" "$prefix/lib/libavutil.a"
done

# 3. Universal static library + headers + module map → xcframework
STAGE="$WORK/stage"
rm -rf "$STAGE"
mkdir -p "$STAGE/Headers"
inputs=()
for arch in "${ARCHS[@]}"; do inputs+=("$WORK/install-$arch/libffmpeg.a"); done
lipo -create "${inputs[@]}" -output "$STAGE/libffmpeg.a"
strip -S "$STAGE/libffmpeg.a"

for lib in "${LIBS[@]}"; do cp -R "$WORK/install-arm64/include/$lib" "$STAGE/Headers/"; done
cat > "$STAGE/Headers/module.modulemap" <<'MAP'
module FFmpeg {
  header "libavformat/avformat.h"
  header "libavcodec/avcodec.h"
  header "libavutil/avutil.h"
  header "libavutil/dict.h"
  header "libavutil/error.h"
  header "libavutil/log.h"
  header "libavutil/mem.h"
  header "libavutil/opt.h"
  link "m"
  link framework "CoreFoundation"
  link framework "CoreVideo"
  link framework "CoreMedia"
  export *
}
MAP

rm -rf "$HERE/FFmpeg.xcframework"
xcodebuild -create-xcframework -library "$STAGE/libffmpeg.a" -headers "$STAGE/Headers" \
  -output "$HERE/FFmpeg.xcframework" > /dev/null

for lib in "${LIBS[@]}"; do
  echo "    $lib $(sed -n 's/^Version: //p' "$WORK/install-arm64/lib/pkgconfig/$lib.pc")"
done
echo "==> $HERE/FFmpeg.xcframework — FFmpeg $FFMPEG_VERSION, LGPL-2.1-or-later"
