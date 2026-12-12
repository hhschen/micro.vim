#!/bin/sh
# Run the micro.vim tests headless; exits non-zero if any test fails.
#   test/run.sh                  all tests
#   TEST_FILTER=surround test/run.sh   only tests whose name matches
#   VIMPROG=/path/to/vim test/run.sh   use another Vim binary
set -u
dir=$(cd "$(dirname "$0")" && pwd)
out=$(mktemp)
vim=${VIMPROG:-vim}
# $VIM is Vim's install directory (it finds $VIMRUNTIME from it), not a binary:
# a stray one breaks the runtime files, e.g. filetype detection
unset VIM
TEST_OUT=$out "$vim" -Nu NONE -i NONE --not-a-term -S "$dir/run.vim" >/dev/null 2>&1 </dev/null
status=$?
cat "$out"
rm -f "$out"
exit $status
