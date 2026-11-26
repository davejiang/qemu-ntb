#!/bin/sh
# P5: Linux's own NTB selftest (tools/testing/selftests/ntb/ntb_test.sh),
# in a single-VM loopback setup (both qntb ends in the same VM).
SHARE=/mnt/share
RES=$SHARE/result-a.txt
FAILS=0
: > "$RES"
log()  { echo "[selftest] $*"; echo "$*" >> "$RES"; }

modprobe ntb && insmod $SHARE/ntb_hw_qntb.ko || { log "FAIL modules"; FAILS=1; }
DEVS=$(for d in /sys/bus/pci/devices/*; do
    [ "$(cat $d/vendor):$(cat $d/device)" = "0x1af4:0x10f0" ] && basename $d
done)
set -- $DEVS
[ $# -eq 2 ] || { log "FAIL expected two qntb ends, found: $DEVS"; log "RESULT: 1 failures"; exit 1; }
log "ends: $1 $2"

export PATH=/usr/local/bin:$PATH   # GNU cmp first
# -p 20: ntb_perf with 1 MiB (the CPU path is slow), -d: DMA tests as well
bash /usr/share/ntb/ntb_test.sh -p 20 -d "$1" "$2" > /tmp/selftest.out 2>&1
rc=$?
cp /tmp/selftest.out $SHARE/selftest.out
grep -E "Passed|FAIL|Error|error|Running|Copied|copied" /tmp/selftest.out | sed 's/^/  /' | while read -r l; do log "$l"; done
if grep -q "error status" /tmp/selftest.out; then
    log "FAIL ntb_perf reported an error"; FAILS=$((FAILS + 1))
fi
if [ "$(grep -c 'Passed' /tmp/selftest.out)" -lt 13 ]; then
    log "FAIL fewer tests passed than expected ($(grep -c Passed /tmp/selftest.out))"; FAILS=$((FAILS + 1))
fi
DMA_MB=$(grep -A2 "perf test with DMA" /tmp/selftest.out | sed -n 's/.*, \([0-9]*\) MBytes\/s/\1/p' | head -n 1)
[ -n "$DMA_MB" ] && [ "$DMA_MB" -gt 100 ] && log "PASS ntb_perf DMA path ($DMA_MB MB/s)" ||
    { log "FAIL ntb_perf DMA speed '$DMA_MB' (was DMA not used?)"; FAILS=$((FAILS + 1)); }
if [ $rc -eq 0 ]; then
    log "PASS ntb_test.sh (exit 0)"
else
    log "FAIL ntb_test.sh exit $rc"; FAILS=$((FAILS + 1))
fi
if grep -q "MSI" /tmp/selftest.out; then
    log "NOTE: MSI_FWD=0 (ntbd); the ntb_msi test did not really run and counts as unsupported (SPEC §10.5)"
fi
log "RESULT: $FAILS failures"
