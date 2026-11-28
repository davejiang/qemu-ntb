#!/bin/bash
# Starts N VMs (a, b, c, ...) with an NTB link between every two of them (a
# full mesh) and runs a guest test in all of them.
# Usage: scripts/run-mesh.sh <N> <test>          (N = 2..6)
#
# VM x has N-1 NTB devices, one per peer, at consecutive PCI slots in peer
# order (VM c of three: first a, then b). out/share/mesh.txt has one line per
# VM: "<vm> <peer> <peer> ...", in that order. MESH_NET=1 also joins all VMs
# on a virtio-net L2 network (a virtio-net NIC, MAC 52:54:00:42:00:0<n>) for
# traffic that should stay off the NTB links.
# Logs: out/logs/vm-<x>.log (and ntbd-<x><y>.log), results: out/share/result-<x>.txt
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
N="${1:?number of VMs}"; TEST="${2:?test script required}"
case "$N" in [2-6]) ;; *) echo "N must be 2..6" >&2; exit 2 ;; esac
. "$ROOT/scripts/lib-harness.sh"

VMS=(a b c d e f); VMS=("${VMS[@]:0:$N}")
prepare_share
rm -f "$LOGS"/ntbd-*.log
: > "$SHARE/mesh.txt"
declare -A socks
NTBDS=()
trap 'harness_cleanup; kill "${NTBDS[@]}" 2>/dev/null; exit 130' INT TERM
trap 'harness_cleanup; kill "${NTBDS[@]}" 2>/dev/null' EXIT
for ((i = 0; i < N; i++)); do
    for ((j = i + 1; j < N; j++)); do
        x=${VMS[$i]} y=${VMS[$j]} d="$RUN/$x$y"
        mkdir -p "$d"
        # the lower name is end "a" of the link (it listens), the other end "b"
        socks[$x]+=" $d/a.sock"; socks[$y]+=" $d/b.sock"
        if [ "$NTB_IMPL" != qemu ]; then
            # shellcheck disable=SC2086
            "$ROOT/ntbd/ntbd" ${NTBD_OPTS:-} "$d/a.sock" "$d/b.sock" > "$LOGS/ntbd-$x$y.log" 2>&1 &
            NTBDS+=($!)
        fi
    done
done
for x in "${VMS[@]}"; do
    peers=""
    for y in "${VMS[@]}"; do [ "$y" = "$x" ] || peers+=" $y"; done
    echo "$x$peers" >> "$SHARE/mesh.txt"
done
if [ "$NTB_IMPL" != qemu ]; then
    for d in "$RUN"/*/; do
        for _ in $(seq 50); do [ -S "$d/a.sock" ] && [ -S "$d/b.sock" ] && break; sleep 0.1; done
        [ -S "$d/a.sock" ] || harness_fail "ntbd did not open its sockets in $d"
    done
fi
PORT=""
[ -n "${MESH_NET:-}" ] && PORT=$((20000 + $$ % 20000))

declare -A pid
for ((i = 0; i < N; i++)); do
    x=${VMS[$i]}
    # shellcheck disable=SC2086
    set -- ${socks[$x]}
    first=$1; shift
    SOCKS="$*" MESH_NET="$PORT" MESH_MAC="52:54:00:42:00:0$((i + 1))" AUTORUN=autorun.sh \
        timeout "$TIMEOUT" "$ROOT/scripts/run-vm.sh" "$x" "$first" \
        > "$LOGS/vm-$x.log" 2>&1 < /dev/null &
    pid[$x]=$!
done
for x in "${VMS[@]}"; do
    wait "${pid[$x]}"; check_vm_rc "$x" $?
done
for p in "${NTBDS[@]}"; do
    if kill -0 "$p" 2>/dev/null; then
        kill -TERM "$p"; wait "$p" || harness_fail "an ntbd exited with an error on shutdown"
    else
        wait "$p"; harness_fail "an ntbd died during the test"
    fi
done
rm -rf "$RUN"

for x in "${VMS[@]}"; do
    check_result "$x"
    check_kernel_log "$x"
done
exit $HARNESS_FAIL
