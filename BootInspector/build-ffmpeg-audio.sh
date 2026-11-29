#!/bin/sh
# Build the source-pinned, audio-only FFmpeg helper for BootInspector.
set -eu
if [ "$#" -ne 2 ] || [ -e "$2" ]; then
    echo 'Usage: sh build-ffmpeg-audio.sh PATH/ffmpeg-9.0.tar.xz NEW_OUTPUT_DIRECTORY' >&2
    exit 2
fi
expected=7f607a00dd0d28a729d5a4811205812eef01cf6ef6155025febb6f36a9062d52
test "$(shasum -a 256 < "$1" | cut -d ' ' -f 1)" = "$expected"
output=$(cd "$(dirname "$2")" && pwd)/$(basename "$2")
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
tar -xJf "$1" -C "$scratch"
cd "$scratch/ffmpeg-9.0"
./configure --disable-autodetect --disable-everything --disable-doc --disable-network \
    --disable-ffplay --disable-ffprobe --disable-shared --enable-static --enable-ffmpeg \
    --enable-protocol=file --enable-demuxer=mp3,wav --enable-decoder=mp3float,pcm_s16le \
    --enable-encoder=pcm_s16le --enable-muxer=wav --enable-filter=aresample,anull,aformat \
    --enable-swresample
make -j "${JOBS:-8}" ffmpeg
mkdir "$output"
cp ffmpeg "$output/"
cp ffbuild/config.mak config.h "$output/"
