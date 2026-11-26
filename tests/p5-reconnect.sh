#!/bin/sh
# QEMU reconnect (runs under scripts/run-reconnect.sh).
# a: the link comes up, a sees it go down when B dies and come back with the new B.
# b: the first boot brings the link up and waits (it gets killed); the second boot finishes the test.
ME="$1"
SHARE=/mnt/share
SYNC=$SHARE/sync
RES=$SHARE/result-$ME.txt
FAILS=0
log()  { echo "[$ME] $*"; echo "$*" >> "$RES"; }
pass() { log "PASS $*"; }
fail() { log "FAIL $*"; FAILS=$((FAILS + 1)); }
wait_file() { i=0; while [ ! -e "$1" ]; do i=$((i + 1)); [ $i -gt 900 ] && return 1; sleep 0.1; done; }

modprobe ntb && insmod $SHARE/ntb_hw_qntb.ko && modprobe ntb_tool || fail "modules"
D=$(ls -d /sys/kernel/debug/ntb_tool/* | head -n 1); P=$D/peer0
echo Y > $D/link

if [ "$ME" = b ] && [ ! -e $SYNC/b.boot1 ]; then
    touch $SYNC/b.boot1
    timeout 30 sh -c "echo Y > $P/link_event" && touch $SYNC/b.up1
    sleep 600                       # the host kills this VM
    exit 0
fi

: > "$RES"
if [ "$ME" = a ]; then
    timeout 30 sh -c "echo Y > $P/link_event" && pass "first link up" || fail "first link"
    touch $SYNC/a.up1
    timeout 60 sh -c "echo N > $P/link_event" && pass "link went down when B died" || fail "link did not go down"
    timeout 60 sh -c "echo Y > $P/link_event" && pass "link up with the new B" || fail "link did not come back"
    echo 0x1234 > $P/spad0
    touch $SYNC/a.spad
    wait_file $SYNC/b.spad || fail "timed out waiting for b's spad"
    [ "$(cat $D/spad0)" = 0x5678 ] && pass "spad after reconnect (a)" ||
        fail "a spad0 = $(cat $D/spad0)"
    touch $SYNC/a.done
    wait_file $SYNC/b.done
else
    timeout 60 sh -c "echo Y > $P/link_event" && pass "new B: link up" || fail "new B: link"
    echo 0x5678 > $P/spad0
    wait_file $SYNC/a.spad || fail "timed out waiting for a's spad"
    touch $SYNC/b.spad
    wait_file $SYNC/a.done
    [ "$(cat $D/spad0)" = 0x1234 ] && pass "spad after reconnect (b)" ||
        fail "b spad0 = $(cat $D/spad0)"
    touch $SYNC/b.done
fi
log "RESULT: $FAILS failures"
