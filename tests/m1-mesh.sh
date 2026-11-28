#!/bin/sh
# Mesh acceptance test (scripts/run-mesh.sh): every VM has one NTB device per
# peer. Checks that each link comes up, that scratchpads written by each peer
# arrive on the device that leads to that peer, and, with MESH_NET, that the
# VMs reach each other on the extra network.
ME="$1"
SHARE=/mnt/share
SYNC=$SHARE/sync
RES=$SHARE/result-$ME.txt
FAILS=0
: > "$RES"
log()  { echo "[$ME] $*"; echo "$*" >> "$RES"; }
pass() { log "PASS $*"; }
fail() { log "FAIL $*"; FAILS=$((FAILS + 1)); }

ALL=$(cut -d' ' -f1 $SHARE/mesh.txt | tr '\n' ' ')
PEERS=$(grep "^$ME " $SHARE/mesh.txt | cut -d' ' -f2-)
idx() { echo "abcdef" | sed "s/$1.*//" | wc -c; }   # a=1, b=2, ...
barrier() {
    touch "$SYNC/$ME.$1"; i=0
    for v in $ALL; do
        while [ ! -e "$SYNC/$v.$1" ]; do
            i=$((i + 1)); [ $i -gt 900 ] && { fail "barrier $1 timed out"; return 1; }
            sleep 0.1
        done
    done
}
log "mesh: $ME, peers $PEERS"

modprobe ntb && insmod $SHARE/ntb_hw_qntb.ko && modprobe ntb_tool || fail "modules"
DIRS=$(ls -d /sys/kernel/debug/ntb_tool/* 2>/dev/null | sort)
n=$(echo $DIRS | wc -w); np=$(echo $PEERS | wc -w)
[ "$n" = "$np" ] && pass "$n NTB devices, one per peer" || fail "$n NTB devices for $np peers"

# dir_of <peer>: the device that leads to it (devices are in peer order)
dir_of() {
    k=1
    for p in $PEERS; do
        [ "$p" = "$1" ] && { echo $DIRS | cut -d' ' -f$k; return; }
        k=$((k + 1))
    done
}

barrier start
for p in $PEERS; do echo Y > "$(dir_of $p)/link"; done
for p in $PEERS; do
    D=$(dir_of $p)
    timeout 20 sh -c "echo Y > $D/peer0/link_event" && pass "link to $p up" || fail "link to $p not up"
done

# Each VM writes 0x5e<me><peer> into spad0 of each peer, through the device to it.
for p in $PEERS; do
    printf '0x5e%02x%02x\n' "$(idx $ME)" "$(idx $p)" > "$(dir_of $p)/peer0/spad0"
done
barrier spad
for p in $PEERS; do
    want=$((0x5e0000 + $(idx $p) * 256 + $(idx $ME)))
    got=$(cat "$(dir_of $p)/spad0")
    [ $((got)) = "$want" ] && pass "spad0 from $p ($got)" || fail "spad0 from $p: expected $want, got $got"
done

# The extra network (MESH_NET)
IF=$(grep -l "52:54:00:42:00" /sys/class/net/*/address 2>/dev/null | head -n 1 | cut -d/ -f5)
if [ -n "$IF" ]; then
    ip addr add 10.42.0.$(idx $ME)/24 dev "$IF" && ip link set "$IF" up
    barrier net
    for p in $PEERS; do
        ping -c 1 -W 5 10.42.0.$(idx $p) > /dev/null && pass "network: ping $p" || fail "network: ping $p"
    done
fi

barrier done
for p in $PEERS; do echo N > "$(dir_of $p)/link"; done
rmmod ntb_tool && rmmod ntb_hw_qntb && pass "modules removed" || fail "rmmod"
log "RESULT: $FAILS failures"
