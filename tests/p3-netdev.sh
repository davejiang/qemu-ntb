#!/bin/sh
# P3 acceptance test: IP between two VMs over ntb_transport + ntb_netdev.
# a = 10.99.0.1, b = 10.99.0.2. Ping, then a bulk transfer checked by tcpblast.
ME="$1"
case "$ME" in a) PEER=b; IP=10.99.0.1; PIP=10.99.0.2 ;;
              b) PEER=a; IP=10.99.0.2; PIP=10.99.0.1 ;; *) exit 2 ;; esac
SHARE=/mnt/share
SYNC=$SHARE/sync
RES=$SHARE/result-$ME.txt
FAILS=0
MB=$(cat $SHARE/p3-mib 2>/dev/null || echo 4)
: > "$RES"
log()  { echo "[$ME] $*"; echo "$*" >> "$RES"; }
pass() { log "PASS $*"; }
fail() { log "FAIL $*"; FAILS=$((FAILS + 1)); }
barrier() {
    touch "$SYNC/$ME.$1"; i=0
    while [ ! -e "$SYNC/$PEER.$1" ]; do
        i=$((i + 1)); [ $i -gt 900 ] && { fail "barrier $1"; return 1; }
        sleep 0.1
    done
}

ls /sys/class/net > /tmp/net.before
TPARAMS=$(cat $SHARE/transport-params 2>/dev/null)
log "ntb_transport parameters: ${TPARAMS:-(default)}"
modprobe ntb && insmod $SHARE/ntb_hw_qntb.ko && modprobe ntb_transport $TPARAMS &&
    modprobe ntb_netdev || fail "loading modules"
sleep 1
IF=$(ls /sys/class/net | grep -vxF -f /tmp/net.before | head -n 1)
[ -n "$IF" ] && pass "ntb_netdev interface $IF" || { fail "no interface"; log "RESULT: $FAILS failures"; exit 1; }
ip addr add $IP/24 dev $IF && ip link set $IF up

# Link: ntb_transport does its own handshake through the spads
i=0
until [ "$(cat /sys/class/net/$IF/carrier 2>/dev/null)" = 1 ]; do
    i=$((i + 1)); [ $i -gt 300 ] && break; sleep 0.1
done
[ "$(cat /sys/class/net/$IF/carrier 2>/dev/null)" = 1 ] && pass "carrier up" || fail "carrier down"
barrier up

if ping -c 5 -W 2 $PIP > /tmp/ping.out 2>&1; then
    pass "ping $PIP: $(tail -n 1 /tmp/ping.out)"
else
    fail "ping $PIP"; cat /tmp/ping.out
fi
barrier pinged

# Bulk transfer: b listens, a sends; integrity via an FNV-1a checksum
B=$SHARE/tcpblast
if [ "$ME" = b ]; then
    $B -l 5000 > /tmp/recv.txt 2>&1 &
    BPID=$!
    barrier listen
    wait $BPID
    cp /tmp/recv.txt $SHARE/recv.txt
    log "$(cat /tmp/recv.txt)"
    barrier received
else
    barrier listen
    sleep 0.5
    $B $PIP 5000 $MB > /tmp/send.txt 2>&1 || fail "tcpblast send"
    log "$(cat /tmp/send.txt)"
    cp /tmp/send.txt $SHARE/send.txt
    barrier received
    S=$(sed -n 's/.*bytes=\([0-9]*\).*fnv=\([0-9a-f]*\).*/\1 \2/p' $SHARE/send.txt)
    R=$(sed -n 's/.*bytes=\([0-9]*\).*fnv=\([0-9a-f]*\).*/\1 \2/p' $SHARE/recv.txt)
    if [ -n "$S" ] && [ "$S" = "$R" ]; then
        pass "$MB MiB transfer intact ($S)"
    else
        fail "transfer: sent '$S', received '$R'"
    fi
fi
barrier done
# Diagnostics
log "iface: rx=$(cat /sys/class/net/$IF/statistics/rx_packets) tx=$(cat /sys/class/net/$IF/statistics/tx_packets) rxerr=$(cat /sys/class/net/$IF/statistics/rx_errors) rxdrop=$(cat /sys/class/net/$IF/statistics/rx_dropped) txerr=$(cat /sys/class/net/$IF/statistics/tx_errors) mtu=$(cat /sys/class/net/$IF/mtu)"
# Tcp: ... InSegs OutSegs RetransSegs InErrs OutRsts InCsumErrors
set -- $(grep "^Tcp:" /proc/net/snmp | tail -n 1)
log "tcp: retrans=${13} inerrs=${14} incsumerrors=${16}"
# TCP can hide data corrupted on the NTB path by retransmitting; there
# must be no checksum errors.
[ "${16}" = 0 ] && [ "${14}" = 0 ] && pass "no TCP checksum/input errors" ||
    fail "TCP error counters: InErrs=${14} InCsumErrors=${16}"
STF=$(ls /sys/kernel/debug/ntb_transport/*/qp0/stats 2>/dev/null | head -n 1)
# One snapshot: ntb_transport resets the counters when the peer drops the link.
ST=/tmp/qp0.stats
[ -n "$STF" ] && cat "$STF" > $ST
if [ -n "$STF" ]; then
    log "qp0: $(grep -E "rx_bytes|tx_bytes|rx_async|tx_async|rx_err|tx_err|Using" $ST | tr -s ' \t' ' ' | tr '\n' ';')"
    case "$TPARAMS" in *use_dma=1*)
        # Bulk data flows a -> b: TX on a and RX on b must have used DMA.
        # (The small ACKs in the other direction are below the copy threshold
        # and go through the CPU.)
        if [ "$ME" = a ]; then CNT=tx_async; MC=tx_memcpy; else CNT=rx_async; MC=rx_memcpy; fi
        N=$(awk -v k="$CNT" '$1 == k { print $NF }' $ST)
        M=$(awk -v k="$MC" '$1 == k { print $NF }' $ST)
        log "$CNT=$N $MC=$M (memcpy: small packets below copy_bytes)"
        # A CPU fallback after a DMA error can't be told apart in the counters;
        # the driver logs every DMA error, so there must be none in the log.
        if dmesg | grep -q "ntb_hw_qntb.*DMA[0-9]* error"; then
            fail "DMA error: $(dmesg | grep -m 1 'DMA[0-9]* error')"
        fi
        grep -qE "Using TX DMA -[[:space:]]*Yes" $ST && grep -qE "Using RX DMA -[[:space:]]*Yes" $ST &&
        [ "${N:-0}" -gt 0 ] &&
            pass "ntb_transport used DMA ($CNT=$N)" || fail "use_dma=1 but DMA was not used ($CNT=$N)";;
    esac
else
    fail "no ntb_transport stats file"
fi

barrier diag     # nobody drops the link before both sides read the counters
ip link set $IF down
rmmod ntb_netdev && rmmod ntb_transport && rmmod ntb_hw_qntb && pass "modules removed" ||
    fail "rmmod"
barrier end
log "RESULT: $FAILS failures"
