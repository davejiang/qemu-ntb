#!/bin/sh
# P4: measure the CPU (MMIO) and DMA paths with ntb_perf. a runs the
# measurement (a -> b), b answers. Results go to $SHARE/perf-*.txt.
ME="$1"
case "$ME" in a) PEER=b ;; b) PEER=a ;; *) exit 2 ;; esac
SHARE=/mnt/share
SYNC=$SHARE/sync
RES=$SHARE/result-$ME.txt
FAILS=0
: > "$RES"
log()  { echo "[$ME] $*"; echo "$*" >> "$RES"; }
pass() { log "PASS $*"; }
fail() { log "FAIL $*"; FAILS=$((FAILS + 1)); }
barrier() {
    touch "$SYNC/$ME.$1"; i=0
    while [ ! -e "$SYNC/$PEER.$1" ]; do
        i=$((i + 1)); [ $i -gt 1800 ] && { fail "barrier $1"; return 1; }
        sleep 0.1
    done
}

modprobe ntb && insmod $SHARE/ntb_hw_qntb.ko || fail "modules"
dmesg | grep -q "DMA engine: [0-9]* channels" && pass "DMA engine registered ($(dmesg | grep -o 'DMA engine: [0-9]* channels'))" ||
    fail "DMA engine not registered"

# mode: name use_dma chunk_order total_order
run_mode() {
    name=$1; dma=$2; co=$3; to=$4
    modprobe ntb_perf use_dma=$dma chunk_order=$co total_order=$to || fail "ntb_perf $name"
    barrier load-$name
    D=$(ls -d /sys/kernel/debug/ntb_perf/* | head -n 1)
    if [ "$ME" = a ]; then
        i=0
        until grep -q "Link status: up" $D/info 2>/dev/null || [ $i -gt 200 ]; do
            i=$((i + 1)); sleep 0.1
        done
        # Buffers are set up after the handshake; run fails until they are ready.
        ok=0
        for try in 1 2 3 4 5 6 7 8 9 10; do
            if echo 0 > $D/run 2>/dev/null; then ok=1; break; fi
            sleep 0.5
        done
        if [ $ok = 1 ]; then
            cat $D/run > $SHARE/perf-$name.txt
            if grep -q "error status" $SHARE/perf-$name.txt; then
                fail "ntb_perf $name: $(grep 'error status' $SHARE/perf-$name.txt)"
            else
                pass "ntb_perf $name: $(grep 'copied' $SHARE/perf-$name.txt | head -n 1 | sed 's/^ *//')"
                mb=$(sed -n 's/.*, \([0-9]*\) MBytes\/s/\1/p' $SHARE/perf-$name.txt | head -n 1)
                if [ "$dma" = 1 ] && { [ -z "$mb" ] || [ "$mb" -lt 100 ]; }; then
                    fail "ntb_perf dma: $mb MB/s (the DMA channel may not have been used)"
                fi
            fi
            [ $try -gt 1 ] && log "note: run started on attempt $try"
        else
            fail "ntb_perf $name could not run"
            cat $D/info
        fi
    fi
    barrier done-$name
    rmmod ntb_perf || fail "rmmod ntb_perf ($name)"
    barrier unloaded-$name
}

run_mode cpu 0 16 20        # 1 MiB in 64 KiB chunks (MMIO is slow)
run_mode dma 1 19 28        # 256 MiB in 512 KiB chunks

rmmod ntb_hw_qntb && pass "driver removed" || fail "rmmod ntb_hw_qntb"
barrier end
log "RESULT: $FAILS failures"
