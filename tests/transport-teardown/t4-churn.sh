#!/bin/sh
# Link setup and teardown races (patches 04-11/15 and 15/15): each round both
# sides load ntb_transport + ntb_netdev at random times, a sends UDP traffic
# while b unloads and reloads at a random moment, so link setup, link-down
# cleanup, client link-up requests and module removal overlap. Every round
# must end with the carrier up on both sides (a lost link-up leaves it down)
# and a working ping, with no kernel bug report.
# Parameters (/mnt/share/x-*): rounds (50).
. /mnt/share/teardown-lib.sh
TPARAMS=$(cat $SHARE/transport-params 2>/dev/null)
ROUNDS=$(param rounds 50)
number rounds "$ROUNDS"
log "transport parameters: ${TPARAMS:-(default)}"
log "rounds=$ROUNDS"
load_hw || finish
get_udpflood
rnd() { echo $(( $(od -An -N2 -tu2 /dev/urandom) % $1 )); }
msleep() { sleep "$(( $1 / 1000 )).$(printf %03d $(( $1 % 1000 )))"; }
r=0; ok=0
while [ $r -lt $ROUNDS ]; do
    r=$((r + 1))
    memlog "round $r"
    barrier "start$r" || break
    msleep "$(rnd 500)"                 # load at different times
    load_transport || break
    if [ "$ME" = a ]; then
        /tmp/udpflood $PIP 9 1000 4 &
    else
        # b: drop out once and come back while the link is being set up or
        # carrying traffic
        msleep "$(rnd 2000)"
        unload_transport || { fail "round $r: rmmod"; stop_run bug; break; }
        msleep "$(rnd 300)"
        load_transport || break
    fi
    wait_carrier 30; rc=$?
    [ $rc = 2 ] && break
    if [ $rc != 0 ]; then
        fail "round $r: carrier still down after 30 s"
        ktrace_dump "r$r"
        echo "round $r: carrier down; dmesg tail:" >> $SHARE/churn-$ME.txt
        dmesg | tail -n 20 >> $SHARE/churn-$ME.txt
        stop_run bug
        break
    fi
    [ "$ME" = a ] && stop_udpflood
    barrier "up$r" 60 || break
    check_dma "round $r" || { stop_run bug; break; }
    barrier "dma$r" 60 || break
    # ntb_netdev gets a random MAC each time it is created, so a neighbour
    # entry learned before b came back is stale: forget it before the ping.
    cat /sys/class/net/$IF/address > $SYNC/mac-$ME
    ip neigh flush dev $IF
    if ! ping -c 3 -W 3 $PIP > /tmp/ping.out 2>&1; then
        fail "round $r: ping $PIP"
        ktrace_dump "r$r"
        { echo "round $r: my MAC $(cat $SYNC/mac-$ME), peer MAC $(cat $SYNC/mac-$PEER 2>/dev/null)"
          ip neigh show dev $IF; cat /tmp/ping.out
          echo "carrier $(cat /sys/class/net/$IF/carrier)"
          cat /sys/kernel/debug/ntb_transport/*/qp0/stats 2>/dev/null
          dmesg | tail -n 20; } >> $SHARE/churn-$ME.txt
        stop_run bug; break
    fi
    if kernel_bug; then
        log "kernel bug report in round $r"; stop_run bug; break
    fi
    barrier "pinged$r" 60 || break
    unload_transport || { fail "round $r: rmmod"; stop_run bug; break; }
    ok=$r
done
stop_udpflood
# a stopped run: keep this side's kprobe trace too (ktrace=1)
stopped && ktrace_dump end
log "rounds completed: $ok of $ROUNDS"
rounds_verdict $ok $ROUNDS
stopped || barrier end 120
finish
