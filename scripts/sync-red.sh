#!/bin/sh
# Copies the Red sources named in scripts/manifest.txt from an upstream checkout into Vendor/red
# and regenerates the embedded Swift file.
#   scripts/sync-red.sh [checkout-dir]      (default: ../red)
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
checkout=${1:-"$here/../red"}
[ -f "$checkout/environment/functions.red" ] || { echo "not a Red checkout: $checkout" >&2; exit 1; }
rm -rf "$here/Vendor/red"
while IFS= read -r f; do
    [ -n "$f" ] || continue
    mkdir -p "$here/Vendor/red/$(dirname "$f")"
    cp "$checkout/$f" "$here/Vendor/red/$f"
done < "$here/scripts/manifest.txt"
git -C "$checkout" rev-parse --short=9 HEAD > "$here/Vendor/red/COMMIT"
cp "$checkout/BSD-3-License.txt" "$checkout/BSL-License.txt" "$here/Vendor/red/"
python3 "$here/scripts/embed.py"
