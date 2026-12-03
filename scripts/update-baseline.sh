#!/bin/sh
# Rewrites Tests/conformance/baseline.txt from a fresh run of the listed unit files.
# Usage: scripts/update-baseline.sh name...   (unit test names without "-test.red")
here=$(cd "$(dirname "$0")/.." && pwd)
R=${RED_CHECKOUT:-"$here/../red"}/tests/source/units
files=""
for t in "$@"; do files="$files $R/$t-test.red"; done
{
    echo "# file  minimum pass rate (%), ratcheted up as the interpreter improves"
    "$here/.build/debug/red" --conform $files | awk '{file=$NF; pct=$1; sub("%","",pct); if (file ~ /-test.red$/) { p = int(pct * 10 - 1) / 10; if (p < 0) p = 0; printf "%s %.1f\n", file, p } }'
} > "$here/Tests/conformance/baseline.txt"
cat "$here/Tests/conformance/baseline.txt"
