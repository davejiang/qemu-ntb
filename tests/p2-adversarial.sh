#!/bin/sh
# Attack regression test (P2 ntbd review B1).
# B, without loading the driver, opens its MW0 window onto the read-only PAM
# ROM (0xF0000) by register writes; A writes to and reads from that window.
# ntbd must not crash, the write must be dropped and B's device must keep
# working.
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
        i=$((i + 1)); [ $i -gt 600 ] && { fail "barrier $1"; return 1; }
        sleep 0.1
    done
}
expect() { if [ "$2" = "$3" ]; then pass "$1 ($3)"; else fail "$1: expected '$2', got '$3'"; fi; }

if [ "$ME" = b ]; then
    DEV=$(grep -l 0x10f0 /sys/bus/pci/devices/*/device | head -n 1 | xargs dirname)
    BAR0=$(head -n 1 "$DEV/resource" | awk '{print $1}')
    echo 1 > "$DEV/enable"
    # PCI_COMMAND: memory space + bus master
    printf '\006\000' | dd of="$DEV/config" bs=1 seek=4 conv=notrunc 2>/dev/null
    r() { devmem $((BAR0 + $1)) 32; }
    w() { devmem $((BAR0 + $1)) 32 $2; }
    expect "MAGIC" "0x42544E51" "$(r 0x0)"
    w 0x20 0x52535421                   # RESET
    w 0x118 0x000F0000                  # MW0 XLAT_ADDR = PAM ROM
    w 0x11C 0x0
    w 0x120 0x1000                      # XLAT_SIZE = 4 KiB
    w 0x124 0x0
    w 0x128 0x1                         # XLAT_CTRL.ENABLE
    expect "XLAT_STATUS active" "0x00000001" "$(r 0x12C)"
    ROM0=$(devmem 0xF0000 32)
    w 0x10 0x1                          # LINK_CTRL.ENABLE
    barrier ready
    barrier written
    expect "ntbd alive (MAGIC)" "0x42544E51" "$(r 0x0)"
    expect "PEER_DROP at the target" "0x00000002" "$(r 0xC)"
    expect "ROM unchanged" "$ROM0" "$(devmem 0xF0000 32)"
else
    modprobe ntb && insmod $SHARE/ntb_hw_qntb.ko && modprobe ntb_tool || fail "modules"
    D=$(ls -d /sys/kernel/debug/ntb_tool/* | head -n 1); P=$D/peer0
    echo Y > $D/link
    barrier ready
    timeout 20 sh -c "echo Y > $P/link_event" && pass "link came up" || fail "link"
    echo 0:4096 > $P/peer_mw_trans0
    printf 'WRITE-TO-ROM' > $P/peer_mw0 2>/dev/null
    pass "tried to write into the ROM window"
    barrier written
    expect "link still up" "Y" "$(cat $P/link)"
fi
barrier end
log "RESULT: $FAILS failures"
