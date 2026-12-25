#!/bin/sh
# Renders previews/<name>.png (512 px) and previews/overview.png from the .icon
# bundles. Needs Xcode (Icon Composer's ictool) and ffmpeg.
set -eu
cd "$(dirname "$0")"
ictool="$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p previews

inputs=""
filter="color=c=0xECECEF:s=1680x720:r=1:d=1,format=rgb24[light];color=c=0x1E1E20:s=1680x720:r=1:d=1,format=rgb24[dark];[light][dark]vstack[v0]"
n=0
column=0
for name in hover stack kite; do
    row=0
    for look in Default Dark; do
        for size in 512 128 32 16; do
            "$ictool" "$name/AppIcon.icon" --export-image \
                --output-file "$work/$name-$look-$size.png" --platform macOS \
                --rendition "$look" --width "$size" --height "$size" --scale 1 >/dev/null
            case $size in
                512) x=24; y=24 ;;
                128) x=130; y=560 ;;
                32) x=322; y=608 ;;
                16) x=418; y=616 ;;
            esac
            inputs="$inputs -i $work/$name-$look-$size.png"
            filter="$filter;[v$n][$n:v]overlay=$((column * 560 + x)):$((row * 720 + y)):format=rgb[v$((n + 1))]"
            n=$((n + 1))
        done
        row=$((row + 1))
    done
    cp "$work/$name-Default-512.png" "previews/$name.png"
    column=$((column + 1))
done

# A 256 colour palette keeps the overview under 500 KB.
filter="$filter;[v$n]split[a][b];[a]palettegen=stats_mode=full[pal];[b][pal]paletteuse=dither=sierra2_4a[out]"

# shellcheck disable=SC2086
ffmpeg -loglevel error -y $inputs -filter_complex "$filter" -map "[out]" \
    -frames:v 1 -compression_level 100 previews/overview.png
