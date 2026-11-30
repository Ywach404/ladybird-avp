#!/bin/sh
# Makes the media the media smoke test plays (tests/ui-smoke/media.html) into
# a directory: a test pattern with a sine tone, synthesized by ffmpeg on the
# Mac, so nothing recorded or downloaded is involved. About 200 KB in all, made
# here rather than kept in the repository. The tones are at -40 dBFS, barely
# audible: the test checks sound by the backend's sample counts in the log,
# not by ear, and a simulator plays through the Mac's speakers.
#
#   tone.webm      VP9 and Opus in WebM, 320x180, 4 s, 440 Hz
#   tone-fmp4.mp4  VP9 and Opus in fragmented MP4 (for Media Source
#                  Extensions), 320x180, 4 s, 660 Hz
#   tone-aac.m4a   AAC in MP4, 3 s, 550 Hz
#   tone-fmp4.js   tone-fmp4.mp4 as base64 in a script, since a page loaded
#                  from a file cannot fetch() its neighbour (fetch's cors
#                  mode needs HTTP) and Media Source Extensions want bytes
#
# Usage: scripts/make-media-fixtures.sh <directory>
# The files are cached in build/media-fixtures and copied from there; without
# ffmpeg the directory is left without them and the script says so.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT=${1:?usage: make-media-fixtures.sh <directory>}
CACHE=$ROOT/build/media-fixtures

if [ ! -f "$CACHE/tone-fmp4.js" ] || [ ! -f "$CACHE/quiet" ]; then
    if ! command -v ffmpeg > /dev/null; then
        echo "warning: no ffmpeg, so no media fixtures; the media smoke test will fail" >&2
        exit 0
    fi
    mkdir -p "$CACHE"
    common='-hide_banner -loglevel error -y'
    # shellcheck disable=SC2086
    ffmpeg $common -f lavfi -i "testsrc2=size=320x180:rate=30:duration=4" -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=4" \
        -c:v libvpx-vp9 -b:v 120k -deadline good -cpu-used 4 -g 30 -pix_fmt yuv420p -af volume=-22dB -c:a libopus -b:a 32k -ac 2 \
        -map_metadata -1 -fflags +bitexact "$CACHE/tone.webm"
    # shellcheck disable=SC2086
    ffmpeg $common -f lavfi -i "testsrc2=size=320x180:rate=30:duration=4" -f lavfi -i "sine=frequency=660:sample_rate=48000:duration=4" \
        -c:v libvpx-vp9 -b:v 120k -deadline good -cpu-used 4 -g 30 -pix_fmt yuv420p -af volume=-22dB -c:a libopus -b:a 32k -ac 2 \
        -map_metadata -1 -movflags frag_keyframe+empty_moov+default_base_moof -fflags +bitexact "$CACHE/tone-fmp4.mp4"
    # shellcheck disable=SC2086
    ffmpeg $common -f lavfi -i "sine=frequency=550:sample_rate=48000:duration=3" \
        -af volume=-22dB -c:a aac -b:a 48k -ac 2 -map_metadata -1 -movflags +faststart -fflags +bitexact "$CACHE/tone-aac.m4a"
    touch "$CACHE/quiet"
    printf 'window.toneFmp4Base64 = "%s";\n' "$(base64 -i "$CACHE/tone-fmp4.mp4" | tr -d '\n')" > "$CACHE/tone-fmp4.js"
fi
mkdir -p "$OUT"
cp "$CACHE/tone.webm" "$CACHE/tone-fmp4.mp4" "$CACHE/tone-aac.m4a" "$CACHE/tone-fmp4.js" "$OUT/"
