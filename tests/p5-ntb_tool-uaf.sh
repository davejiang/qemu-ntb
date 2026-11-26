#!/bin/sh
# Test of the fix for the upstream ntb_tool remove use-after-free
# (docs/UPSTREAM-NOTES.md §2). The kernel's ntb_tool oopses in this scenario
# (observed); here the fixed module is loaded and removed with MWs set up.
# Pass: rmmod succeeds and the kernel log has no oops/warning (run-single checks).
SHARE=/mnt/share
RES=$SHARE/result-a.txt
FAILS=0
: > "$RES"
log()  { echo "[uaf] $*"; echo "$*" >> "$RES"; }
export PATH=/usr/local/bin:$PATH

modprobe ntb && insmod $SHARE/ntb_hw_qntb.ko || { log "FAIL modules"; FAILS=1; }
TOOL=$(modinfo -n ntb_tool)
cp $SHARE/ntb_tool-uaf-fixed.ko "$TOOL" || { log "FAIL could not copy the module"; FAILS=1; }
cmp -s $SHARE/ntb_tool-uaf-fixed.ko "$TOOL" || { log "FAIL the fixed module is not in place"; FAILS=1; }
modprobe ntb_tool || { log "FAIL ntb_tool"; FAILS=1; }
WANT=$(modinfo -F srcversion $SHARE/ntb_tool-uaf-fixed.ko)
GOT=$(cat /sys/module/ntb_tool/srcversion 2>/dev/null)
[ -n "$WANT" ] && [ "$WANT" = "$GOT" ] && log "PASS fixed ntb_tool loaded ($GOT)" ||
    { log "FAIL the loaded ntb_tool is not the fixed one ($GOT != $WANT)"; FAILS=$((FAILS + 1)); }
set -- $(ls -d /sys/kernel/debug/ntb_tool/*)
A=$1; B=$2
echo Y > $A/link; echo Y > $B/link
sleep 0.5
echo 16384 > $A/peer0/mw_trans0 || { log "FAIL inbound MW"; FAILS=1; }
ADDR=$(sed -n 's/^DMA Address[ \t]*\(0x[0-9a-fA-F]*\).*/\1/p' $A/peer0/mw_trans0)
echo "$(($ADDR)):16384" > $B/peer0/peer_mw_trans0 || { log "FAIL outbound MW"; FAILS=1; }
log "inbound and outbound MW set up; removing ntb_tool"
rmmod ntb_tool 2> /tmp/rmmod.err; rc=$?
if [ $rc -eq 0 ] && ! grep -q "^ntb_tool " /proc/modules; then
    log "PASS ntb_tool removed with MWs set up"
else
    log "FAIL rmmod ntb_tool (exit $rc: $(cat /tmp/rmmod.err))"; FAILS=$((FAILS + 1))
fi
modprobe -r ntb_hw_qntb 2>/dev/null || rmmod ntb_hw_qntb
log "RESULT: $FAILS failures"
