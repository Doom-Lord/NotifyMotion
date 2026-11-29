# FFmpeg (vendored, minimal, LGPL)

NotifyMotion uses FFmpeg **only to demux RTSP** (RTSP/RTP/SDP over TCP or UDP) and to parse
H.264/H.265 access units. Decoding is done by Apple's VideoToolbox in the app.

| | |
|---|---|
| Version | **FFmpeg 9.1** ("Gauss") — libavformat 63.16.100, libavcodec 63.24.100, libavutil 61.19.100 |
| Source tarball | https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz |
| SHA-256 | `1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433` |
| Licence | **LGPL-2.1-or-later** (built without `--enable-gpl`, `--enable-nonfree`, `--enable-version3`; the script fails if configure reports anything but LGPL) |
| Modifications | none to the library sources |
| Artifact | `FFmpeg.xcframework` (static `libffmpeg.a`, arm64 + x86_64, macOS 15+, headers + `module.modulemap` so Swift can `import FFmpeg`) |
| Build | `Vendor/FFmpeg/build.sh` (downloads the tarball into `Vendor/FFmpeg/work/`, verifies the hash, configures, builds, packages) |

Enabled components (everything else is disabled with `--disable-everything --disable-autodetect`):
demuxers `rtsp, rtp, sdp` (configure adds the RTP payload helpers `asf, rm, mov, mpegts`),
protocols `tcp, udp, rtp` (+ `http`, selected by rtsp for RTSP-over-HTTP), parsers `h264, hevc`.
No decoders, encoders, filters, devices, programs, TLS or external libraries.

## Why static linking
Without a Developer ID, the app is ad-hoc signed, so it has no Team ID. With the hardened runtime
on, library validation then rejects every embedded non-Apple dylib ("mapping process and mapped
file (non-platform) have different Team IDs"). Turning library validation off would let the app
load any library at all. So we link FFmpeg statically and keep the runtime protection.

## LGPL compliance (relinking)
LGPL-2.1 §6 lets a program be statically linked with the Library if users get what they need to
relink it with a modified version of the Library. NotifyMotion's complete source is public under
GPL-3.0-or-later. To use a modified FFmpeg:
1. Change the sources in `Vendor/FFmpeg/work/ffmpeg-9.1/` (or point `build.sh` at another tarball).
2. Run the packaging part of `Vendor/FFmpeg/build.sh` to regenerate `FFmpeg.xcframework`.
3. `xcodegen generate` and build the app (see the root README / CLAUDE.md).

The FFmpeg licence text: https://git.ffmpeg.org/gitweb/ffmpeg.git/blob/refs/tags/n9.1:/COPYING.LGPLv2.1
(also in the source tarball). The notice is repeated in `THIRD_PARTY_NOTICES.md` and in the app's About window.
