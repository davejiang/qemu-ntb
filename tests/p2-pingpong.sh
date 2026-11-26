#!/bin/sh
# P2 acceptance test: the ntb_pingpong counter must increase on both sides.
ME="$1"
case "$ME" in a) PEER=b ;; b) PEER=a ;; *) exit 2 ;; esac
SHARE=/mnt/share
SYNC=$SHARE/sync
RES=$SHARE/result-$ME.txt
FAILS=0
: > "$RES"
log()  { echo "[$ME] $*"; echo "$*" >> "$RES"; }
barrier() {
    touch "$SYNC/$ME.$1"; i=0
    while [ ! -e "$SYNC/$PEER.$1" ]; do
        i=$((i + 1)); [ $i -gt 600 ] && { log "FAIL barrier $1"; FAILS=$((FAILS+1)); return 1; }
        sleep 0.1
    done
}

modprobe ntb && insmod $SHARE/ntb_hw_qntb.ko && modprobe ntb_pingpong delay_ms=50 ||
    { log "FAIL loading modules"; FAILS=$((FAILS+1)); }
barrier loaded
sleep 5
C=$(cat /sys/kernel/debug/ntb_pingpong/*/count 2>/dev/null | head -n 1)
if [ -n "$C" ] && [ "$C" -gt 10 ]; then
    log "PASS pingpong counter $C"
else
    log "FAIL pingpong counter '$C'"; FAILS=$((FAILS+1))
fi
barrier counted
rmmod ntb_pingpong && rmmod ntb_hw_qntb && log "PASS modules removed" ||
    { log "FAIL rmmod"; FAILS=$((FAILS+1)); }
barrier end
log "RESULT: $FAILS failures"
