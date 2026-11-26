#!/bin/bash
# Peer stall test: B's QEMU is stopped (SIGSTOP) while the link is up, then
# continued. QEMU-internal device only (NTB_IMPL=qemu).
# Usage: scripts/run-stall.sh tests/p7-peer-stall.sh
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

[ "$NTB_IMPL" = qemu ] || { echo "run-stall.sh needs NTB_IMPL=qemu" >&2; exit 2; }
prepare_share
start_ntbd

declare -A pid
for n in a b; do
    AUTORUN=autorun.sh timeout "$TIMEOUT" "$ROOT/scripts/run-vm.sh" "$n" "$RUN/$n.sock" \
        > "$LOGS/vm-$n.log" 2>&1 < /dev/null &
    pid[$n]=$!
done

if wait_file "$SHARE/sync/a.up" && wait_file "$SHARE/sync/b.up"; then
    QB=$(pgrep -P "${pid[b]}" -f qemu-system)
    kill -STOP "$QB"
    echo "=== B stopped"
    wait_file "$SHARE/sync/a.down"
    sleep 1
    kill -CONT "$QB"
    echo "=== B continued"
fi
for n in a b; do
    wait "${pid[$n]}"; check_vm_rc "$n" $?
done
stop_ntbd
for n in a b; do
    check_result "$n"
    check_kernel_log "$n"
done
exit $HARNESS_FAIL
