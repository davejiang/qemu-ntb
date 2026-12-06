#!/bin/sh
# Patch 15/15 ("Remove clients before freeing transport resources"), the
# author's reproducer: a heavy small-packet UDP load from b
# (iperf3 -u -b0 -l 100 -P 100 in the report), then b unbinds ntb_transport
# while ntb_netdev is still bound. Unpatched, freed transport memory is
# used during the unbind: the author saw KASAN in
# ntb_transport_tx_free_entry() from the TX timer; on qemu-ntb it shows up
# with dma=1 (DMA copies) from the DMA completion callback, and in
# ntb_transport_rxc_db() from the RX tasklet. The unpatched unbind also leaks
# the RX skbs ntb_netdev posted; mem-b.txt shows it.
# Racy, so it runs many rounds with a random unbind delay and stops at the
# first kernel bug report.
# Parameters (/mnt/share/x-*): rounds (50), procs (100), bytes (100; with
# use_dma=1 frames below copy_bytes, 1024, are still copied by the CPU, so
# the runner's dma=1 sets bytes=1400 unless given).
. /mnt/share/teardown-lib.sh
TPARAMS=$(cat $SHARE/transport-params 2>/dev/null)
ROUNDS=$(param rounds 50); PROCS=$(param procs 100); BYTES=$(param bytes 100)
number rounds "$ROUNDS"; number procs "$PROCS"; number bytes "$BYTES"
log "transport parameters: ${TPARAMS:-(default)}"
log "rounds=$ROUNDS procs=$PROCS bytes=$BYTES"
load_hw || finish
get_udpflood
r=0; ok=0; dmasum=0
while [ $r -lt $ROUNDS ]; do
    r=$((r + 1))
    memlog "round $r"
    load_transport || break
    wait_carrier 30; rc=$?
    [ $rc = 2 ] && break
    if [ $rc != 0 ]; then
        fail "round $r: carrier down"
        { echo "round $r: carrier down"; dmesg | tail -n 60; } >> $SHARE/churn-$ME.txt
        stop_run bug; break
    fi
    barrier "up$r" || break
    check_dma "round $r" || { stop_run bug; break; }
    barrier "dma$r" || break
    if [ "$ME" = b ]; then
        # (udpflood runs at nice 19 so it does not starve this shell)
        /tmp/udpflood $PIP 9 $BYTES $PROCS &
        # wait until the load is flowing (at most 5 s), then
        # 0.3 .. 3.2 s of load before the unbind
        w=0
        while [ "$(cat /sys/class/net/$IF/statistics/tx_packets 2>/dev/null || echo 0)" -lt 100 ] &&
              [ $w -lt 50 ]; do sleep 0.1; w=$((w + 1)); done
        d=$(( $(od -An -N2 -tu2 /dev/urandom) % 30 + 3 ))
        sleep "$(( d / 10 )).$(( d % 10 ))"
        tx=$(cat /sys/class/net/$IF/statistics/tx_packets 2>/dev/null)
        txa=$(dma_copies tx_async); dmasum=$((dmasum + ${txa:-0}))
        echo "$NTBDEV" > /sys/bus/ntb/drivers/ntb_transport/unbind ||
            fail "round $r: unbind"
        sleep 1
        stop_udpflood
        echo "round $r: unbind after ${d}00 ms of load, tx_packets=$tx${txa:+ tx_async=$txa}" >> /tmp/rounds.txt
        # the unbind must have happened under load
        [ "${tx:-0}" -ge 100 ] || { fail "round $r: no load (tx_packets=$tx)"; stop_run bug; }
    fi
    barrier "unbound$r" 60 || break
    sleep 1
    if kernel_bug; then
        log "kernel bug report in round $r"
        stop_run bug
        break
    fi
    stopped && break
    unload_transport || { fail "round $r: rmmod"; stop_run bug; break; }
    barrier "down$r" 60 || break
    ok=$r
done
[ "$ME" = b ] && cp /tmp/rounds.txt $SHARE/rounds-b.txt 2>/dev/null
log "rounds completed without a bug report: $ok of $ROUNDS"
if [ "$ME" = b ] && [ $DMA = 1 ] && [ $ok -gt 0 ]; then
    # frames below copy_bytes (1024) are copied by the CPU: use bytes=1000+
    [ $dmasum -gt 0 ] && pass "DMA copies before the unbinds: $dmasum" ||
        fail "use_dma=1 but no frame was copied by DMA (bytes=$BYTES < copy_bytes?)"
fi
rounds_verdict $ok $ROUNDS
# a waits for b's verdict so neither VM powers off early
stopped || barrier end 120
finish
