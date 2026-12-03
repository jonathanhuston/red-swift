#!/bin/sh
# Runs the upstream unit files named in milestone M1 (pass --notes for failure details).
here=$(cd "$(dirname "$0")/.." && pwd)
R=${RED_CHECKOUT:-"$here/../red"}/tests/source/units
files=""
for t in integer logic conditional loop switch case function evaluation unset throw try comparison same strict-equal type char power tuple pair time float lexer; do
    files="$files $R/$t-test.red"
done
exec "$here/.build/debug/red" --conform "$@" $files
