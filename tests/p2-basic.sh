#!/bin/sh
# P2 acceptance test (runs in the guest): link, spads, doorbells, MWs.
# Usage: p2-basic.sh <a|b>. Both VMs run it at the same time; they
# synchronise through files in the shared /mnt/share/sync directory.
ME="$1"
case "$ME" in a) PEER=b ;; b) PEER=a ;; *) echo "usage: $0 a|b"; exit 2 ;; esac
SHARE=/mnt/share
SYNC=$SHARE/sync
RES=$SHARE/result-$ME.txt
FAILS=0
: > "$RES"

log()  { echo "[$ME] $*"; echo "$*" >> "$RES"; }
pass() { log "PASS $*"; }
fail() { log "FAIL $*"; FAILS=$((FAILS + 1)); }

# barrier <name>: wait until both sides reached this point (at most 60 s)
barrier() {
    touch "$SYNC/$ME.$1"
    i=0
    while [ ! -e "$SYNC/$PEER.$1" ]; do
        i=$((i + 1)); [ $i -gt 600 ] && { fail "barrier $1 timed out"; return 1; }
        sleep 0.1
    done
}

# expect <name> <expected> <actual>
expect() {
    if [ "$2" = "$3" ]; then pass "$1 ($3)"; else fail "$1: expected '$2', got '$3'"; fi
}

modprobe ntb || fail "modprobe ntb"
insmod $SHARE/ntb_hw_qntb.ko || fail "insmod ntb_hw_qntb"
modprobe ntb_tool || fail "modprobe ntb_tool"
dmesg | grep -i qntb | tail -n 3

D=$(ls -d /sys/kernel/debug/ntb_tool/* 2>/dev/null | head -n 1)
[ -d "$D" ] || { fail "no ntb_tool directory"; exit 1; }
P=$D/peer0

# 1. Link
expect "link down at start" "N" "$(cat $P/link)"
barrier start
echo Y > $D/link
timeout 20 sh -c "echo Y > $P/link_event" && pass "link came up" || fail "link did not come up"
expect "peer0/link" "Y" "$(cat $P/link)"

# 2. Scratchpads: each side writes its own signature into the peer's spad0
if [ "$ME" = a ]; then MYVAL=0xa0a0a0a0; PVAL=0xb0b0b0b0; else MYVAL=0xb0b0b0b0; PVAL=0xa0a0a0a0; fi
echo $MYVAL > $P/spad0
barrier spad
expect "local spad0 (written by peer)" "$PVAL" "$(cat $D/spad0)"
expect "peer spad0 read back" "$MYVAL" "$(cat $P/spad0)"

# 3. Doorbells: a rings b's bit 0, b rings a's bit 1
echo 'c 0xffffffff' > $D/db_mask 2>/dev/null
echo 'c 0xffffffff' > $D/db
barrier db-ready
if [ "$ME" = a ]; then RING=0x1; WAIT=0x2; else RING=0x2; WAIT=0x1; fi
echo "s $RING" > $D/peer_db
timeout 10 sh -c "echo $WAIT > $D/db_event" && pass "doorbell interrupt ($WAIT)" || fail "timed out waiting for the doorbell"
expect "db value" "$WAIT" "$(cat $D/db)"
echo "c $WAIT" > $D/db
expect "db cleared" "0x0" "$(cat $D/db)"
barrier db-done

# 4. Memory windows: a -> b over MW0 (16 KiB), b -> a over MW1 (1 MiB, 1 MiB aligned)
if [ "$ME" = b ]; then
    echo 16384 > $P/mw_trans0 || fail "mw_trans0"
else
    echo 1048576 > $P/mw_trans1 || fail "mw_trans1"
fi
barrier mw-inbound
if [ "$ME" = a ]; then
    echo 0:16384 > $P/peer_mw_trans0
    printf 'hello-b-from-a!' > $P/peer_mw0
else
    echo 0:1048576 > $P/peer_mw_trans1
    printf 'hi-a-from-b-ok!' > $P/peer_mw1
fi
barrier mw-written
if [ "$ME" = b ]; then
    expect "MW0 contents" "hello-b-from-a!" "$(head -c 15 $P/mw0)"
else
    expect "MW1 contents" "hi-a-from-b-ok!" "$(head -c 15 $P/mw1)"
fi
barrier mw-checked
if [ "$ME" = b ]; then echo 0 > $P/mw_trans0; else echo 0 > $P/mw_trans1; fi

# 5. With the window closed, writes must be dropped (isolation)
barrier mw-closed
if [ "$ME" = a ]; then
    printf 'MUST-BE-DROPPED!' > $P/peer_mw0 2>/dev/null
    expect "read through a closed window returns all ones" "ffffffff" "$(head -c 4 $P/peer_mw0 | od -An -tx1 | tr -d ' \n')"
fi
barrier drop-done

# 6. Link down: a disables, b sees it
if [ "$ME" = a ]; then
    echo N > $D/link
    expect "a: link down" "N" "$(cat $P/link)"
else
    timeout 10 sh -c "echo N > $P/link_event" && pass "b: saw the link go down" || fail "b: link did not go down"
fi
barrier end

log "RESULT: $FAILS failures"
[ $FAILS -eq 0 ]
