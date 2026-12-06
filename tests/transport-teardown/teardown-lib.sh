# Shared helpers for the ntb_transport teardown tests, sourced by the guest
# scripts from /mnt/share. The two guests are a (10.99.0.1) and b
# (10.99.0.2).
ME="$1"
case "$ME" in a) PEER=b; IP=10.99.0.1; PIP=10.99.0.2 ;;
              b) PEER=a; IP=10.99.0.2; PIP=10.99.0.1 ;; *) exit 2 ;; esac
SHARE=/mnt/share
SYNC=$SHARE/sync
RES=$SHARE/result-$ME.txt
FAILS=0
export PATH=/usr/local/bin:$PATH
: > "$RES"

log()  { echo "[$ME] $*"; echo "$*" >> "$RES"; }
pass() { log "PASS $*"; }
fail() { log "FAIL $*"; FAILS=$((FAILS + 1)); }
# param <name> <default>: a test parameter (x-<name> in the share)
param() { v=$(cat "$SHARE/x-$1" 2>/dev/null); echo "${v:-$2}"; }
# number <name> <value>: fail and finish unless value is a positive integer
number() {
    case "$2" in ''|*[!0-9]*|0) fail "bad $1 '$2'"; finish ;; esac
}

# The run is being stopped. $SYNC/stop holds the reason: "bug" (a kernel
# bug report or a failed check on one side) or "manual" (written by hand on
# the host to end a long run early: echo manual > out/share/sync/stop).
stopped() { [ -e "$SYNC/stop" ]; }
stop_run() { [ -e "$SYNC/stop" ] || echo "$1" > "$SYNC/stop"; }
manual_stop() { [ "$(cat "$SYNC/stop" 2>/dev/null)" = manual ]; }

# barrier <name> [seconds]: wait until the peer reached the same point
barrier() {
    touch "$SYNC/$ME.$1"; i=0; lim=$(( ${2:-120} * 10 ))
    while [ ! -e "$SYNC/$PEER.$1" ]; do
        # the run is being stopped: not a failure of ours
        stopped && return 1
        i=$((i + 1))
        if [ $i -gt $lim ]; then
            fail "barrier $1: no $PEER after ${2:-120} s"; stop_run bug; return 1
        fi
        sleep 0.1
    done
}

# A kernel bug report in this guest's log (the same list as the host check
# in scripts/lib-harness.sh; boot notes about CPU vulnerabilities are not
# bugs).
KPAT='BUG:|WARNING:|Oops|Kernel panic|general protection fault|Call Trace:'
KPAT="$KPAT|sleeping function called|possible circular locking|possible recursive locking"
KPAT="$KPAT|inconsistent lock state|blocked for more than|soft lockup|hard LOCKUP"
KPAT="$KPAT|rcu: INFO|self-detected stall|UBSAN:|KFENCE:|KASAN:|ODEBUG:|list_add corruption|list_del corruption"
KIGNORE='admin-guide/hw-vuln/'
bug_lines() { dmesg | grep -E "$KPAT" | grep -vF "$KIGNORE"; }
kernel_bug() { [ -n "$(bug_lines)" ]; }
report_bug() {
    stop_run bug
    first=$(bug_lines | head -n 1)
    fail "kernel reported a bug: $first"
    dmesg | grep -A 40 -m 1 -F "$first" > "$SHARE/bug-$ME.txt"
}

# ktrace=1: kprobe events on the link handshake
# (ntb_transport works, qntb spads and link state) into the trace buffer;
# ktrace_round clears it each round, ktrace_dump saves it on a failure.
T=/sys/kernel/tracing
ktrace_setup() {
    [ -e "$SHARE/x-ktrace" ] || return 0
    [ -e $T/kprobe_events ] || mount -t tracefs nodev $T
    echo 8192 > $T/buffer_size_kb
    echo mono > $T/trace_clock 2>/dev/null
    for e in \
        "p:nt/link_work ntb_transport:ntb_transport_link_work" \
        "p:nt/qp_link_work ntb_transport:ntb_qp_link_work" \
        "p:nt/event_cb ntb_transport:ntb_transport_event_callback" \
        "p:nt/link_up ntb_transport:ntb_transport_link_up" \
        "p:nt/link_cleanup ntb_transport:ntb_transport_link_cleanup" \
        "p:nt/qp_link_cleanup ntb_transport:ntb_qp_link_cleanup" \
        "p:nt/probe ntb_transport:ntb_transport_probe" \
        "p:nt/free ntb_transport:ntb_transport_free" \
        "p:nt/create_queue ntb_transport:ntb_transport_create_queue" \
        "p:nt/free_queue ntb_transport:ntb_transport_free_queue" \
        "r:q/link_is_up ntb_hw_qntb:qntb_link_is_up ret=\$retval:u64" \
        "p:q/link_enable ntb_hw_qntb:qntb_link_enable" \
        "p:q/link_disable ntb_hw_qntb:qntb_link_disable" \
        "p:q/spad_read ntb_hw_qntb:qntb_spad_read sidx=%si:s32" \
        "r:q/spad_read_ret ntb_hw_qntb:qntb_spad_read ret=\$retval:x32" \
        "p:q/peer_spad_write ntb_hw_qntb:qntb_peer_spad_write sidx=%dx:s32 val=%cx:x32" \
        "p:q/event_isr ntb_hw_qntb:qntb_event_isr" \
        "p:q/dma_event ntb_hw_qntb:qntb_dma_event" \
        "p:q/issue_pending ntb_hw_qntb:qntb_issue_pending" \
        "p:q/dma_fail_ring ntb_hw_qntb:qntb_dma_fail_ring err=%si:u32" \
        "p:nt/send_link_down ntb_transport:ntb_send_link_down" \
        "p:nt/transport_link_down ntb_transport:ntb_transport_link_down" \
        "p:nt/bus_remove ntb_transport:ntb_bus_remove"; do
        echo "$e" >> $T/kprobe_events 2>/dev/null || log "note: kprobe not set: $e"
    done
    echo 1 > $T/events/nt/enable 2>/dev/null
    echo 1 > $T/events/q/enable 2>/dev/null
    echo 1 > $T/tracing_on
    log "ktrace: $(grep -c . $T/kprobe_events) probes"
    # the window detector needs these two
    KTRACE_WINDOW=1
    for e in nt/link_cleanup q/link_is_up; do
        grep -qE "^[pr][0-9]*:$e " $T/kprobe_events || { KTRACE_WINDOW=0; log "note: ktrace: no $e probe, no window detection"; }
    done
}
ktrace_round() { [ -e "$SHARE/x-ktrace" ] && echo > $T/trace; }
ktrace_dump() { [ -e "$SHARE/x-ktrace" ] && cp $T/trace "$SHARE/trace-$ME-$1.txt"; }

NTBDEV=""
load_hw() {
    modprobe ntb && insmod $SHARE/ntb_hw_qntb.ko || { fail "loading ntb_hw_qntb"; return 1; }
    NTBDEV=$(ls /sys/bus/ntb/devices | head -n 1)
    [ -n "$NTBDEV" ] || { fail "no NTB device"; return 1; }
    ktrace_setup
}

# The UDP load generator (t3, t4)
get_udpflood() {
    cp $SHARE/udpflood /tmp/udpflood 2>/dev/null && [ -x /tmp/udpflood ] ||
        { fail "no udpflood in the share"; finish; }
}
stop_udpflood() {
    n=0
    while pidof udpflood > /dev/null && [ $n -lt 50 ]; do
        killall -9 udpflood 2>/dev/null; sleep 0.1; n=$((n + 1))
    done
}

IF=""
# load_transport: ntb_transport + ntb_netdev, interface up with our address
load_transport() {
    ls /sys/class/net > /tmp/net.before
    # ntb_transport parameters from the harness (TRANSPORT_PARAMS), e.g. use_dma=1
    modprobe ntb_transport $(cat $SHARE/transport-params 2>/dev/null) && modprobe ntb_netdev ||
        { fail "loading ntb_transport/ntb_netdev"; return 1; }
    i=0
    while :; do
        IF=$(ls /sys/class/net | grep -vxF -f /tmp/net.before | head -n 1)
        [ -n "$IF" ] && break
        i=$((i + 1)); [ $i -gt 50 ] && { fail "no ntb_netdev interface"; return 1; }
        sleep 0.1
    done
    ip addr add $IP/24 dev $IF
    # ntb_netdev_open() allocates 100 skbs of MTU size (~64 KiB each); with
    # KASAN's quarantine in a small guest these high-order allocations can
    # fail from fragmentation. Compact and retry instead of stopping.
    n=0
    until ip link set $IF up 2>/tmp/ipup.err; do
        n=$((n + 1))
        log "note: ip link set $IF up failed ($(cat /tmp/ipup.err)), compacting memory (try $n)"
        [ $n -ge 5 ] && { fail "ip link set $IF up"; return 1; }
        echo 1 > /proc/sys/vm/compact_memory; sleep 1
    done
}

# With use_dma=1 the queue must really use DMA channels in both directions.
# The stats file is empty while the QP link is down, so call check_dma when
# both sides are up. Fails (and returns 1) when the queue has no channels.
# Note: ntb_transport copies frames below copy_bytes (1024) with the CPU
# even with DMA channels; dma_copies reports how many went through DMA.
DMA=0
case " $(cat $SHARE/transport-params 2>/dev/null) " in
    *" use_dma=1 "*|*" use_dma=Y "*|*" use_dma=y "*|*" use_dma "*) DMA=1 ;;
esac
DMA_OK_LOGGED=
qp_stats() { cat /sys/kernel/debug/ntb_transport/*/qp0/stats 2>/dev/null; }
check_dma() {
    [ $DMA = 1 ] || return 0
    n=0; st=
    while [ $n -lt 10 ]; do
        st=$(qp_stats)
        [ -n "$st" ] && break
        n=$((n + 1)); sleep 0.2
    done
    if [ -z "$st" ]; then
        fail "$1: qp0 stats empty (QP link down?), DMA use not checked"
    elif echo "$st" | grep -qE "Using TX DMA -[[:space:]]*Yes" &&
         echo "$st" | grep -qE "Using RX DMA -[[:space:]]*Yes"; then
        [ -n "$DMA_OK_LOGGED" ] || { pass "queue uses TX and RX DMA channels"; DMA_OK_LOGGED=1; }
        return 0
    else
        fail "$1: use_dma=1 but the queue has no DMA channels"
    fi
    { echo "$1: qp0 stats:"; ls -d /sys/kernel/debug/ntb_transport/*/qp0 2>&1
      echo "$st"; dmesg | tail -n 15; } >> $SHARE/dma-$ME.txt
    return 1
}
# dma_copies <tx_async|rx_async>: the counter now (empty if unreadable)
dma_copies() { qp_stats | awk -v k="$1" '$1 == k { print $NF }'; }

# One line of memory state per call, to spot leaks across rounds
memlog() {
    echo "$1 $(awk '/^(MemFree|Slab|SUnreclaim):/ { printf "%s=%s ", $1, $2 }' /proc/meminfo)" \
        >> $SHARE/mem-$ME.txt
}

# wait_carrier <seconds>: 0 = carrier up, 1 = timeout, 2 = run stopped
wait_carrier() {
    i=0; lim=$(( ${1:-30} * 10 ))
    until [ "$(cat /sys/class/net/$IF/carrier 2>/dev/null)" = 1 ]; do
        stopped && return 2
        i=$((i + 1)); [ $i -gt $lim ] && return 1; sleep 0.1
    done
}

unload_transport() {
    [ -n "$IF" ] && ip link set $IF down 2>/dev/null
    rmmod ntb_netdev 2>/dev/null; rmmod ntb_transport 2>/dev/null
    IF=""
    ! grep -qE "^ntb_(netdev|transport) " /proc/modules
}

# rounds_verdict <completed> <asked>: t3/t4 end of loop
rounds_verdict() {
    if [ "$1" = "$2" ]; then
        pass "all $2 rounds"
    elif manual_stop; then
        log "stopped by hand after $1 of $2 rounds (the pass covers those rounds only)"
    elif [ $FAILS = 0 ] && ! kernel_bug && ! stopped; then
        fail "only $1 of $2 rounds ran"
    fi
}

finish() {
    kernel_bug && ! grep -q "^FAIL kernel reported a bug" "$RES" && report_bug
    log "RESULT: $FAILS failures"
    exit 0
}
