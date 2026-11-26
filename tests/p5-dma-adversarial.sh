#!/bin/sh
# P5: DMA engine attack test (tests/kmod/qntb_dmatest.c), single-VM loopback.
# The module drives both ends directly through registers; ntb_hw_qntb is not loaded.
SHARE=/mnt/share
RES=$SHARE/result-a.txt
: > "$RES"
FAILS=0
if ! insmod $SHARE/qntb_dmatest.ko; then
    echo "FAIL insmod qntb_dmatest" >> "$RES"; FAILS=$((FAILS + 1))
fi
dmesg | grep "qntb_dmatest:" | sed 's/^\[[^]]*\] //' > /tmp/dt.txt
sed 's/^qntb_dmatest: //' /tmp/dt.txt >> "$RES"
cat /tmp/dt.txt
S=$(sed -n 's/.*SUMMARY \([0-9]*\) passed, \([0-9]*\) failed.*/\1 \2/p' /tmp/dt.txt)
set -- $S
if [ -z "$S" ]; then
    echo "FAIL no summary line (the module did not run its tests)" >> "$RES"; FAILS=$((FAILS + 1))
elif [ "$2" != 0 ] || [ "$1" -lt 40 ]; then
    echo "FAIL $1 passed, $2 failed (at least 40 must pass)" >> "$RES"; FAILS=$((FAILS + 1))
fi
if ! rmmod qntb_dmatest; then
    echo "FAIL rmmod qntb_dmatest" >> "$RES"; FAILS=$((FAILS + 1))
fi
echo "RESULT: $FAILS failures" >> "$RES"
