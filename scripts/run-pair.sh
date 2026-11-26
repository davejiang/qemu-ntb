#!/bin/bash
# Starts ntbd and two VMs and runs a guest test in both.
# Usage: scripts/run-pair.sh tests/p2-basic.sh [ntbd options...]
# Logs: out/logs/{ntbd,vm-a,vm-b}.log, results: out/share/result-{a,b}.txt
# Fails on: test failures, kernel warnings, ntbd dying, VM timeout.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEST="${1:?test script required}"; shift
. "$ROOT/scripts/lib-harness.sh"

prepare_share
start_ntbd "$@"

declare -A pid
for n in a b; do
    AUTORUN=autorun.sh timeout "$TIMEOUT" "$ROOT/scripts/run-vm.sh" "$n" "$RUN/$n.sock" \
        > "$LOGS/vm-$n.log" 2>&1 < /dev/null &
    pid[$n]=$!
done
for n in a b; do
    wait "${pid[$n]}"; check_vm_rc "$n" $?
done
stop_ntbd

for n in a b; do
    check_result "$n"
    check_kernel_log "$n"
done
exit $HARNESS_FAIL
