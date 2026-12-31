#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
#
# Regression gate for the system-font pipeline (see fontcheck.m).
# Runs the real overlay + patcher over a base system font and each imported
# font, then checks CoreText does not re-pick any imported glyph via an OpenType
# feature (the 'case' -> colon.uc class of bug) and that preserved symbols stay.
#
# Usage:
#   tools/fontcheck/run.sh <baseSystemFont.ttf> <importedFont.ttf> [moreFonts...]
#
# The base system font is Apple's (SFUI.ttf / CJKSymbolsFallback face); it is not
# committed. Pull one from a device/VM, e.g.:
#   iphone-cli guest pull /System/Library/Fonts/Core/SFUI.ttf /tmp/SFUI.ttf --vm NAME
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(cd ../.. && pwd)"

if [ "$#" -lt 2 ]; then
  echo "usage: $0 <baseSystemFont> <importedFont> [moreFonts...]" >&2
  exit 64
fi
BASE="$1"; shift

BIN="$(mktemp -t fontcheck)"
trap 'rm -f "$BIN"' EXIT
clang -fobjc-arc -O1 \
  -I "$ROOT/Sources/Core" \
  -framework Foundation -framework CoreText -framework CoreGraphics \
  fontcheck.m "$ROOT/Sources/Core/FacetFontSubset.m" "$ROOT/Sources/Core/FontPatcher.m" \
  -o "$BIN"

rc=0
for FONT in "$@"; do
  if ! "$BIN" "$BASE" "$FONT"; then rc=2; fi
done
exit "$rc"
