#!/bin/bash
# Connects two Linux VMs with qntb (a virtual NTB) and opens them interactively.
# tmux session: VM a top left, VM b top right, ntbd log at the bottom.
# Usage: scripts/demo.sh      (to leave: poweroff -f in the VMs, or detach with
#                              Ctrl-b d and run: tmux kill-session -t qntb-demo)
# NTB_IMPL=qemu uses the QEMU device (no ntbd; the bottom pane is omitted).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SESSION=qntb-demo
RUN="${XDG_RUNTIME_DIR:-/tmp}/qntb-demo"
SHARE="$ROOT/out/share"
LOG="$ROOT/out/demo"

if [ -f "$ROOT/PREBUILT" ]; then
    # a prebuilt bundle (scripts/get-prebuilt.sh): the QEMU device, nothing to build
    NTB_IMPL="${NTB_IMPL:-qemu}"
    [ "$NTB_IMPL" = qemu ] || { echo "the prebuilt bundle has the QEMU device only" >&2; exit 1; }
else
    NTB_IMPL="${NTB_IMPL:-ntbd}"
    [ "$NTB_IMPL" = qemu ] || make -s -C "$ROOT/ntbd"
    make -s -C "$ROOT/driver" > /dev/null
    gcc -O2 -static -o "$ROOT/tests/tools/tcpblast" "$ROOT/tests/tools/tcpblast.c"
    "$ROOT/scripts/mkinitramfs.sh" > /dev/null
fi
export NTB_IMPL

tmux kill-session -t $SESSION 2>/dev/null || true
# ntbd of a previous demo (by PID file, not by pattern: pkill -f also matches itself)
[ -f "$LOG/ntbd.pid" ] && kill "$(cat "$LOG/ntbd.pid")" 2>/dev/null || true
rm -rf "$RUN"; mkdir -m 700 -p "$RUN" "$LOG" "$SHARE"
cp "$ROOT/driver/ntb_hw_qntb.ko" "$ROOT/tests/tools/tcpblast" "$SHARE/"
cp "$ROOT/demo/setup.sh" "$SHARE/demo-setup.sh"

NTBD=""
if [ "$NTB_IMPL" != qemu ]; then
    "$ROOT/ntbd/ntbd" "$RUN/a.sock" "$RUN/b.sock" > "$LOG/ntbd.log" 2>&1 &
    NTBD=$!
    echo $NTBD > "$LOG/ntbd.pid"
    for _ in $(seq 50); do [ -S "$RUN/a.sock" ] && [ -S "$RUN/b.sock" ] && break; sleep 0.1; done
fi

vm() { echo "SETUP=demo-setup.sh $ROOT/scripts/run-vm.sh $1 $RUN/$1.sock; echo; echo '[VM $1 stopped]'; read -r _"; }
tmux new-session -d -s $SESSION -x 220 -y 50 "$(vm a)"
tmux split-window -h -t $SESSION "$(vm b)"
[ -n "$NTBD" ] && tmux split-window -v -f -l 8 -t $SESSION "tail -f $LOG/ntbd.log"
tmux select-pane -t $SESSION:0.0
tmux set-option -t $SESSION mouse on > /dev/null
tmux set-hook -t $SESSION session-closed "run-shell '${NTBD:+kill $NTBD 2>/dev/null; }rm -rf $RUN'"

if [ -t 1 ] && [ -z "${DEMO_DETACHED:-}" ]; then
    exec tmux attach -t $SESSION
fi
echo "demo running: tmux attach -t $SESSION"
