#!/bin/sh
# Run the micro.vim tests headless; exits non-zero if any test fails.
#   test/run.sh                  all tests
#   TEST_FILTER=surround test/run.sh   only tests whose name matches
set -u
dir=$(cd "$(dirname "$0")" && pwd)
out=$(mktemp)
TEST_OUT=$out ${VIM:-vim} -Nu NONE -i NONE --not-a-term -S "$dir/run.vim" >/dev/null 2>&1 </dev/null
status=$?
cat "$out"
rm -f "$out"
exit $status
