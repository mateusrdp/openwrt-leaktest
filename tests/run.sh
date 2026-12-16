#!/bin/sh
# Offline tests: the leaktest module, CLI and rpcd plugin against a fake
# ipleak.net (tests/stubs/curl) and a fake uci (tests/stubs/uci.uc).
#
#   sh tests/run.sh [path/to/ucode-build]    # dir with ucode and its fs.so
#
# Without an argument, ucode and its modules are taken from the system.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
build=${1:-}
if [ -n "$build" ]; then
    UCODE="$build/ucode -L $build"
else
    UCODE=ucode
fi
STATE=$(mktemp -d)
trap 'rm -rf "$STATE"' EXIT
chmod +x "$root/tests/stubs/curl"
export STATE UCODE
export PATH="$root/tests/stubs:$PATH"
export LEAKTEST_ROOT="$root"
export LEAKTEST_UCODE="$UCODE -L $root/tests/stubs -L $root/leaktest/files"
# shellcheck disable=SC2086  # $LEAKTEST_UCODE is a command with options
exec $LEAKTEST_UCODE "$root/tests/run.uc"
