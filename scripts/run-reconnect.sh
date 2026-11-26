#!/bin/bash
# QEMU reconnect test: while A runs, B's QEMU is killed and restarted.
# A must see the link go down and come back, spad exchange with the new B
# must work, and ntbd must survive.
# Usage: scripts/run-reconnect.sh tests/p5-reconnect.sh [ntbd options...]
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEST="${1:?test script required}"; shift
. "$ROOT/scripts/lib-harness.sh"

wait_file() {
    local f=$1 n
    for n in $(seq 600); do [ -e "$f" ] && return 0; sleep 0.1; done
    harness_fail "expected file did not appear: $(basename "$f")"
    return 1
}

prepare_share
start_ntbd "$@"

AUTORUN=autorun.sh timeout "$TIMEOUT" "$ROOT/scripts/run-vm.sh" a "$RUN/a.sock" \
    > "$LOGS/vm-a.log" 2>&1 < /dev/null &
PA=$!
AUTORUN=autorun.sh timeout "$TIMEOUT" "$ROOT/scripts/run-vm.sh" b "$RUN/b.sock" \
    > "$LOGS/vm-b1.log" 2>&1 < /dev/null &
PB1=$!

# Once the link is up with the first B, kill B's QEMU abruptly
if wait_file "$SHARE/sync/a.up1" && wait_file "$SHARE/sync/b.up1"; then
    sleep 1
    pkill -KILL -P "$PB1" -f qemu-system
    wait "$PB1" 2>/dev/null
    echo "=== B (1) killed"
    sleep 2
fi
AUTORUN=autorun.sh timeout "$TIMEOUT" "$ROOT/scripts/run-vm.sh" b "$RUN/b.sock" \
    > "$LOGS/vm-b.log" 2>&1 < /dev/null &
PB2=$!

wait "$PA"; check_vm_rc a $?
wait "$PB2"; check_vm_rc b $?
stop_ntbd

for n in a b; do
    check_result "$n"
    check_kernel_log "$n"
done
grep -q "client connected" "$LOGS/ntbd.log" && [ "$(grep -c '\[B\]: client connected' "$LOGS/ntbd.log")" -ge 2 ] ||
    harness_fail "ntbd did not see B reconnect"
exit $HARNESS_FAIL
