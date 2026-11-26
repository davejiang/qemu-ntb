#!/bin/sh
# Peer stall (runs under scripts/run-stall.sh, QEMU-internal device only).
# While the link is up, the host stops B's QEMU with SIGSTOP. A must not
# hang, must see the link go down, and must see it come back once B runs
# again and reconnects. Then a spad exchange checks the new link.
ME="$1"
SHARE=/mnt/share
SYNC=$SHARE/sync
RES=$SHARE/result-$ME.txt
FAILS=0
: > "$RES"
log()  { echo "[$ME] $*"; echo "$*" >> "$RES"; }
pass() { log "PASS $*"; }
fail() { log "FAIL $*"; FAILS=$((FAILS + 1)); }
wait_file() { i=0; while [ ! -e "$1" ]; do i=$((i + 1)); [ $i -gt 900 ] && return 1; sleep 0.1; done; }

modprobe ntb && insmod $SHARE/ntb_hw_qntb.ko && modprobe ntb_tool || fail "modules"
D=$(ls -d /sys/kernel/debug/ntb_tool/* | head -n 1); P=$D/peer0
echo Y > $D/link
timeout 30 sh -c "echo Y > $P/link_event" && pass "link up" || fail "link up"
touch $SYNC/$ME.up

if [ "$ME" = a ]; then
    # B is stopped now. Reads must keep answering while the link drops.
    t0=$(date +%s)
    timeout 30 sh -c "echo N > $P/link_event" && pass "link went down while B was stopped" ||
        fail "link did not go down"
    t1=$(date +%s)
    [ $((t1 - t0)) -le 15 ] && pass "A stayed responsive ($((t1 - t0)) s to notice)" ||
        fail "A took $((t1 - t0)) s to notice"
    touch $SYNC/a.down
fi
# B resumes here after SIGCONT; its old connection is gone.
timeout 60 sh -c "echo Y > $P/link_event" && pass "link up again" || fail "link did not come back"
[ "$ME" = a ] && echo 0x1111 > $P/spad0 || echo 0x2222 > $P/spad0
touch $SYNC/$ME.spad
wait_file $SYNC/$([ "$ME" = a ] && echo b || echo a).spad || fail "peer spad step"
sleep 0.5
want=$([ "$ME" = a ] && echo 0x2222 || echo 0x1111)
[ "$(cat $D/spad0)" = $want ] && pass "spad after the stall" || fail "spad0 = $(cat $D/spad0)"
touch $SYNC/$ME.done
wait_file $SYNC/$([ "$ME" = a ] && echo b || echo a).done
log "RESULT: $FAILS failures"
