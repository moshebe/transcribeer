#!/bin/bash
# Render the logo and banner PNG files from assets/logo.svg and assets/source/.
# Needs Chrome or Chromium; set CHROME to its path when it is not found.
# The banner loads its fonts from Google Fonts.
set -euo pipefail
cd "$(dirname "$0")/.."
CHROME="${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"
[ -x "$CHROME" ] || { echo "Chrome not found. Set CHROME to its path." >&2; exit 1; }
src="file://$PWD/assets/source"

# render <output> <width> <height> <scale> <page>
render() {
  "$CHROME" --headless --no-sandbox --hide-scrollbars --default-background-color=00000000 \
    --virtual-time-budget=6000 --window-size="$2,$3" --force-device-scale-factor="$4" \
    --screenshot="$PWD/assets/$1" "$5" >/dev/null 2>&1
  echo "assets/$1"
}

render logo.png 1024 1024 1 "$src/icon.html"
render logo-readme.png 256 256 1 "$src/icon.html"
render banner.png 1280 420 2 "$src/banner.html"
render social-preview.png 1280 640 1 "$src/banner.html#social"
