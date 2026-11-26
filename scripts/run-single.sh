#!/bin/bash
# Attaches both ends of ntbd to ONE VM (loopback NTB) and runs a test there.
# The kernel's ntb_test.sh selftest runs in this setup.
# Usage: scripts/run-single.sh tests/<test>.sh [ntbd options...]
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEST="${1:?test script required}"; shift
. "$ROOT/scripts/lib-harness.sh"

prepare_share
start_ntbd "$@"

MEM=2G SOCK2="$RUN/b.sock" AUTORUN=autorun.sh timeout "$TIMEOUT" \
    "$ROOT/scripts/run-vm.sh" a "$RUN/a.sock" > "$LOGS/vm-a.log" 2>&1 < /dev/null
check_vm_rc a $?
stop_ntbd

check_result a
check_kernel_log a
exit $HARNESS_FAIL
