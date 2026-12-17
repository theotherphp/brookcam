#!/bin/bash
# Build the minimal ffmpeg that Brookcam bundles as a helper.
#
#   ./build-ffmpeg.sh          build into build/ffmpeg (skipped if already there)
#   ./build-ffmpeg.sh --force  rebuild from scratch
#
# Only the pieces Brookcam uses are compiled in: RTSP from the camera, silent
# audio from anullsrc, the scale filter, Apple's hardware H.264 encoder, the
# native AAC encoder, FLV over RTMP to YouTube, and a JPEG encoder for the
# snapshot preview. No external libraries are linked, nothing comes from
# Homebrew, and the build is LGPL (never pass --enable-gpl or --enable-nonfree).
#
# The tarball is checked against a pinned SHA-256. That hash was taken from a
# tarball whose signature verified against the FFmpeg release signing key
# (FCF9 86EA 15E6 E293 A564  4F10 B432 2F04 D676 58D8). To move to a newer
# release, verify its .asc with gpg the same way, then update both values.

set -euo pipefail
cd "$(dirname "$0")"

VERSION=9.1
SHA256=1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433
MIN_MACOS=27.0

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

out="$PWD/build/ffmpeg"
work="$PWD/build/ffmpeg-src"
tarball="$work/ffmpeg-$VERSION.tar.xz"

if [[ "${1:-}" != --force && -x "$out/bin/ffmpeg" &&
      "$("$out/bin/ffmpeg" -hide_banner -version 2>/dev/null)" == "ffmpeg version $VERSION "* ]]; then
  echo "ffmpeg $VERSION already built: $out/bin/ffmpeg"
  exit 0
fi

mkdir -p "$work"
if [[ ! -f "$tarball" ]]; then
  echo "Downloading ffmpeg $VERSION..."
  curl -fsSL -o "$tarball.part" "https://ffmpeg.org/releases/ffmpeg-$VERSION.tar.xz"
  mv "$tarball.part" "$tarball"
fi
if [[ "$(shasum -a 256 "$tarball" | cut -d' ' -f1)" != "$SHA256" ]]; then
  echo "ffmpeg-$VERSION.tar.xz does not match the pinned SHA-256; deleting it." >&2
  rm -f "$tarball"
  exit 1
fi

src="$work/ffmpeg-$VERSION"
rm -rf "$src" "$out"
tar -xf "$tarball" -C "$work"
cd "$src"

export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
flags="-mmacosx-version-min=$MIN_MACOS"
log="$work/configure.log"
echo "Configuring..."
if ! ./configure \
    --prefix="$out" \
    --cc="$(xcrun -f clang)" --host-cc="$(xcrun -f clang)" \
    --arch=arm64 \
    --extra-cflags="$flags" \
    --extra-ldflags="$flags" \
    --pkg-config=false \
    --enable-static --disable-shared \
    --disable-autodetect \
    --disable-doc --disable-ffprobe --disable-ffplay \
    --disable-everything \
    --enable-videotoolbox \
    --enable-protocol=tcp,udp,rtp,rtmp,file,pipe \
    --enable-demuxer=rtsp,rtp,sdp \
    --enable-indev=lavfi \
    `# The lavfi device hands anullsrc's silence over as raw PCM and its frames` \
    `# as wrapped_avframe, so both need decoders or ffmpeg refuses to start.` \
    --enable-decoder=h264,hevc,aac,pcm_alaw,pcm_mulaw,wrapped_avframe,pcm_u8,pcm_s16le,pcm_s32le,pcm_f32le,pcm_f64le \
    --enable-parser=h264,hevc,aac \
    --enable-filter=scale,format,aformat,aresample,anullsrc,fps,setpts,null,anull,trim,atrim \
    --enable-encoder=h264_videotoolbox,aac,mjpeg \
    --enable-muxer=flv,image2,mjpeg,null \
    --enable-bsf=aac_adtstoasc,h264_mp4toannexb,extract_extradata,null \
    > "$log" 2>&1; then
  tail -20 "$log"
  echo "configure failed. Full log: $log" >&2
  exit 1
fi

echo "Compiling (a few minutes)..."
make -j"$(sysctl -n hw.ncpu)" > "$work/make.log" 2>&1 || { tail -30 "$work/make.log"; exit 1; }
make install > /dev/null
cp COPYING.LGPLv2.1 "$out/COPYING.LGPLv2.1"

# Fail now, not on the Mac mini, if a required piece is missing.
ff="$out/bin/ffmpeg"
# (Each listing is captured first: grep -q exiting early would SIGPIPE ffmpeg
# and, under pipefail, fail the check.)
[[ "$("$ff" -hide_banner -L)" == *"GNU Lesser General Public"* ]] || { echo "Not an LGPL build!" >&2; exit 1; }
for check in "-decoders: wrapped_avframe " "-decoders: pcm_u8 " "-encoders:h264_videotoolbox" "-encoders: aac " "-encoders: mjpeg " \
             "-demuxers: rtsp " "-muxers: flv " "-protocols:rtmp" "-devices: lavfi " \
             "-filters: anullsrc " "-filters: scale "; do
  opt="${check%%:*}" want="${check#*:}"
  [[ "$("$ff" -hide_banner "$opt" 2>/dev/null)" == *"$want"* ]] || { echo "ffmpeg is missing $want ($opt)" >&2; exit 1; }
done
echo "Built $ff ($(du -h "$ff" | cut -f1 | tr -d ' '))"
