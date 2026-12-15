#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Build side-by-side comparisons from the three renders in DIR:
#   render_single.jpg (camera's .ORI), render_hhhr.jpg (camera's high-res), render_repaired.jpg
#
#   bin/compare.sh DIR
#
# Writes, left to right single | HHHR | repaired:
#   compare_full.jpg    whole frames, 900 px high
#   compare_center.jpg  centre crop at 1:1 of the high-res files; the single frame is
#                       cropped to the same scene area and upscaled (Lanczos) to match
set -euo pipefail

# ImageMagick has its own worker pool; keep each comparison modest by default.
export MAGICK_THREAD_LIMIT=${MAGICK_THREAD_LIMIT:-2}

dir=$1
single="$dir/render_single.jpg"
hhhr="$dir/render_hhhr.jpg"
repaired="$dir/render_repaired.jpg"
for f in "$single" "$hhhr" "$repaired"; do
    [[ -f "$f" ]] || { echo "missing render: $f" >&2; exit 1; }
done

# Centre crop size in high-res pixels.
crop_w=1600
crop_h=1066

magick "$single" "$hhhr" "$repaired" -resize x900 +append -quality 88 "$dir/compare_full.jpg"

# The single frame covers the same scene with fewer pixels: scale the crop by the width ratio.
w_single=$(magick identify -format %w "$single")
w_hhhr=$(magick identify -format %w "$hhhr")
small_w=$(( crop_w * w_single / w_hhhr ))
small_h=$(( crop_h * w_single / w_hhhr ))

magick \
    \( "$single" -gravity center -crop "${small_w}x${small_h}+0+0" +repage -filter Lanczos -resize "${crop_w}x${crop_h}!" \) \
    \( "$hhhr" -gravity center -crop "${crop_w}x${crop_h}+0+0" +repage \) \
    \( "$repaired" -gravity center -crop "${crop_w}x${crop_h}+0+0" +repage -resize "${crop_w}x${crop_h}!" \) \
    +append -quality 92 "$dir/compare_center.jpg"
