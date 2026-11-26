#!/bin/sh
# P5: error path of the driver's dmaengine provider (tests/kmod/qntb_dmaclient.c),
# single-VM loopback. ntb_hw_qntb drives both ends, ntb_tool opens the peer window.
SHARE=/mnt/share
RES=$SHARE/result-a.txt
FAILS=0
: > "$RES"
log()  { echo "[dmaclient] $*"; echo "$*" >> "$RES"; }
export PATH=/usr/local/bin:$PATH

modprobe ntb && insmod $SHARE/ntb_hw_qntb.ko && modprobe ntb_tool || { log "FAIL modules"; FAILS=1; }
set -- $(for d in /sys/bus/pci/devices/*; do
    [ "$(cat $d/vendor):$(cat $d/device)" = "0x1af4:0x10f0" ] && basename $d; done)
A=$1; B=$2
TA=/sys/kernel/debug/ntb_tool/$A; TB=/sys/kernel/debug/ntb_tool/$B
echo Y > $TA/link; echo Y > $TB/link
timeout 10 sh -c "echo Y > $TA/peer0/link_event" || { log "FAIL link"; FAILS=$((FAILS + 1)); }
echo 4096 > $TB/peer0/mw_trans0 || { log "FAIL window on B"; FAILS=$((FAILS + 1)); }

run_step() {
    dmesg -c > /dev/null
    insmod $SHARE/qntb_dmaclient.ko dev=$A step=$1 || { log "FAIL insmod"; FAILS=$((FAILS + 1)); }
    rmmod qntb_dmaclient || { log "FAIL rmmod qntb_dmaclient"; FAILS=$((FAILS + 1)); }
    dmesg | grep "qntb_dmaclient:" | sed 's/^\[[^]]*\] qntb_dmaclient: //' > /tmp/s.txt
    cat /tmp/s.txt >> "$RES"
    S=$(sed -n 's/^SUMMARY \([0-9]*\) passed, \([0-9]*\) failed/\1 \2/p' /tmp/s.txt)
    set -- $S
    if [ -z "$S" ] || [ "$2" != 0 ] || [ "$1" -lt "$2" ] || [ "$1" = 0 ]; then
        log "FAIL step $step_name: '${S:-no summary}'"; FAILS=$((FAILS + 1))
    fi
}

step_name=good; run_step good
# Did the data reach B's window? ntb_tool shows B's buffer
GOT=$(head -c 16 $TB/peer0/mw0 | od -An -tx1 | tr -d ' \n')
[ "$GOT" = "a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5" ] && log "PASS data in the peer window" ||
    { log "FAIL peer data: $GOT"; FAILS=$((FAILS + 1)); }

echo 0 > $TB/peer0/mw_trans0          # close the window
step_name=fail; run_step fail
dmesg | grep -q "ntb_hw_qntb.*DMA[0-9]* error" && log "PASS the driver logged the DMA error" ||
    { log "FAIL the driver did not log the DMA error"; FAILS=$((FAILS + 1)); }

rmmod ntb_tool && rmmod ntb_hw_qntb && log "PASS modules removed" ||
    { log "FAIL rmmod"; FAILS=$((FAILS + 1)); }
log "RESULT: $FAILS failures"
