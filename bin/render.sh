#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Render a raw file to JPEG with darktable-cli, optionally applying an XMP edit.
#
#   bin/render.sh RAW OUT.jpg [EDIT.xmp]
#
# Handles three darktable-cli pitfalls:
#   - it never overwrites: an existing OUT.jpg makes it write OUT_01.jpg instead;
#   - it does not recognise the Olympus/OM single-frame extension .ORI, and it fails to
#     export ("could not export to file") when the input is a symbolic link;
#   - it would use (and lock) the user's darktable library and config.
set -euo pipefail

raw=$1
out=$2
xmp=${3:-}
dt=${DARKTABLE_CLI:-/Applications/darktable.app/Contents/MacOS/darktable-cli}
[[ -x "$dt" ]] || { echo "darktable-cli not found at $dt (set DARKTABLE_CLI)" >&2; exit 1; }
[[ -f "$raw" ]] || { echo "raw file not found: $raw" >&2; exit 1; }

rm -f "$out"

# .ORI is an ordinary ORF with another extension: give darktable a .ORF-named hard link
# (no extra disk space; a symlink makes the export fail). Copy if on another volume.
link=""
if [[ "$raw" == *.ORI ]]; then
    mkdir -p build/ori-links
    link="build/ori-links/$(echo "$out" | tr '/' '_').ORF"
    ln -f "$raw" "$link" 2>/dev/null || cp "$raw" "$link"
    raw=$link
fi

# One config dir per output file: parallel `make -j` jobs never share state, and the
# user's own darktable setup is never touched. The library lives in memory only.
config="build/darktable-config/$(echo "$out" | tr '/' '_')"
mkdir -p "$config"
log="${out%.jpg}.log"

# darktable's documented -t caps OpenMP workers per export, independently of make -j.
threads=${DARKTABLE_THREADS:-2}
status=0
"$dt" "$raw" ${xmp:+"$xmp"} "$out" --core -t "$threads" --configdir "$config" --library :memory: >"$log" 2>&1 || status=$?
[[ -n "$link" ]] && rm -f "$link"

if [[ $status -ne 0 || ! -f "$out" ]]; then
    echo "darktable-cli failed for $raw (exit $status), last lines of $log:" >&2
    tail -5 "$log" >&2
    exit 1
fi
