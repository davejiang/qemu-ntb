#!/bin/sh
# Lost link-up in ntb_transport (an older race, not one of the bugs the
# "Miscellaneous fixes" series fixes): a loads ntb_transport first (its probe sees
# the link down and queues link_cleanup), b loads 0-30 ms later (the link-up
# event queues link_work). If link_cleanup runs after that and finds
# link_is_up false, it cancels the new link_work and the transport link never
# comes up. Each round: both load (b after a random delay), the carrier must
# come up within 10 s on both sides, then both unload.
# Parameters (/mnt/share/x-*): rounds (100), maxdelay (30, in ms), hog (0:
# number of CPU-bound loops a runs while loading, to delay its workqueue the
# way a busy system does), ktrace (0; 1: kprobe trace of the handshake,
# and per round whether the cleanup ran after the link-up event, in
# window-a.txt).
. /mnt/share/teardown-lib.sh
ROUNDS=$(param rounds 100); MAXD=$(param maxdelay 30); HOG=$(param hog 0)
number rounds "$ROUNDS"; number maxdelay "$((MAXD + 1))"
log "rounds=$ROUNDS maxdelay=${MAXD}ms hog=$HOG transport parameters: $(cat $SHARE/transport-params 2>/dev/null)"
load_hw || finish
r=0; ok=0; lost=0; hits=0; saved=0
while [ $r -lt $ROUNDS ]; do
    r=$((r + 1))
    ktrace_round
    barrier "start$r" || break
    if [ "$ME" = a ]; then
        hp=""
        h=0; while [ $h -lt $HOG ]; do ( while :; do :; done ) & hp="$hp $!"; h=$((h + 1)); done
        touch "$SYNC/go$r"
        load_transport || { [ -n "$hp" ] && kill $hp 2>/dev/null; break; }
    else
        # wait for a's go without sleeping, then a random 0..MAXD ms
        while [ ! -e "$SYNC/go$r" ]; do stopped && break; done
        stopped && break
        d=$(( $(od -An -N2 -tu2 /dev/urandom) % (MAXD + 1) ))
        usleep $((d * 1000))
        load_transport || break
        echo "round $r: b loaded ${d} ms after a" >> /tmp/rounds.txt
    fi
    wait_carrier 10; rc=$?
    [ -n "${hp:-}" ] && { kill $hp 2>/dev/null; wait $hp 2>/dev/null; hp=""; }
    # Did this round hit the window? On a: the first link_cleanup started
    # after the first link-up event (event callback saw link_is_up == 1).
    if [ "$ME" = a ] && [ -e "$SHARE/x-ktrace" ] && [ "${KTRACE_WINDOW:-0}" = 1 ]; then
        w=$(awk '/link_is_up: \(ntb_transport_event_callback/ && /ret=1$/ && !u { for (i = 1; i <= NF; i++) if ($i ~ /^[0-9]+\.[0-9]+:$/) { u = $i + 0 } }
                 / link_cleanup: / && !c { for (i = 1; i <= NF; i++) if ($i ~ /^[0-9]+\.[0-9]+:$/) { c = $i + 0 } }
                 / link_work: / { lw++ }
                 END { printf "%s %d", (u && c && c > u) ? "hit" : "miss", lw }' $T/trace)
        set -- $w
        [ "$1" = hit ] && { hits=$((hits + 1)); [ $rc = 0 ] && saved=$((saved + 1)); }
        echo "round $r: window $1, link_work runs $2, carrier $([ $rc = 0 ] && echo up || echo down)" >> $SHARE/window-a.txt
    fi
    [ $rc = 2 ] && break
    if [ $rc != 0 ]; then
        lost=$((lost + 1))
        log "round $r: carrier still down after 10 s"
        ktrace_dump "r$r"
        echo "round $r: carrier down" >> $SHARE/linkup-$ME.txt
    fi
    if kernel_bug; then log "kernel bug report in round $r"; stop_run bug; break; fi
    barrier "up$r" 30 || break
    unload_transport || { fail "round $r: rmmod"; stop_run bug; break; }
    barrier "down$r" 30 || break
    ok=$r
done
[ "$ME" = b ] && cp /tmp/rounds.txt $SHARE/rounds-b.txt 2>/dev/null
log "rounds: $ok of $ROUNDS, link did not come up in $lost"
[ "$ME" = a ] && [ -e "$SHARE/x-ktrace" ] && [ "${KTRACE_WINDOW:-0}" = 1 ] && log "window hit in $hits rounds, link came up anyway in $saved of them"
if [ $lost != 0 ]; then
    fail "link did not come up in $lost of $ok rounds"
elif [ $ok = $ROUNDS ]; then
    pass "link came up in all $ROUNDS rounds"
else
    rounds_verdict $ok $ROUNDS
fi
stopped || barrier end 60
finish
