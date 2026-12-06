#!/bin/sh
# Patch 13/15 ("Clear QP pointers when freeing an MW"), the author's steps:
# both sides bring up ntb_netdev; a unloads ntb_netdev + ntb_transport, which
# sends LINK_DOWN to b; b's link cleanup frees its MW buffers but keeps
# remote_rx_info pointing into them (b still has its QP). Then:
#   variant 3a: a sends another link-down through ntb_tool -> b writes to
#               the freed MW in ntb_qp_link_down_reset()
#   variant 3b: b unbinds ntb_transport -> same write from ntb_transport_free()
# The bug shows up on b. Parameter (/mnt/share/x-variant): 3a or 3b (default).
# On qemu-ntb, 3a does not reach the bug: the device sends no link event for
# a link that is already down. The test then fails with "not exercised".
. /mnt/share/teardown-lib.sh
V=$(param variant 3b)
case "$V" in 3a|3b) log "variant $V" ;; *) fail "unknown variant '$V'"; finish ;; esac
load_hw || finish
load_transport || finish
wait_carrier 30 && pass "carrier up" || fail "carrier down"
barrier up
ping -c 3 -W 2 $PIP > /dev/null 2>&1 && pass "ping $PIP" || fail "ping $PIP"
barrier pinged

if [ "$ME" = a ]; then
    unload_transport && pass "a: ntb_netdev and ntb_transport removed" || fail "a: rmmod"
fi
barrier unloaded
# b: let ntb_transport_link_cleanup_work() finish (it frees the MWs).
[ "$ME" = b ] && sleep 5
cleanups() { dmesg | grep -c "qp 0: Link Cleanup"; }
[ "$ME" = b ] && before=$(cleanups)
barrier cleaned

case "$V" in
3a)
    if [ "$ME" = a ]; then
        modprobe ntb_tool || fail "modprobe ntb_tool"
        sleep 0.5
        echo N > /sys/kernel/debug/ntb_tool/$NTBDEV/link && log "a: ntb_tool link N sent" ||
            fail "a: ntb_tool link N"
    fi
    sleep 5
    if [ "$ME" = b ] && [ "$(cleanups)" = "$before" ]; then
        fail "not exercised: no link cleanup on b after a's second link-down"
    fi ;;
3b)
    if [ "$ME" = b ]; then
        echo "$NTBDEV" > /sys/bus/ntb/drivers/ntb_transport/unbind && log "b: ntb_transport unbound" ||
            fail "b: unbind"
    fi
    sleep 3 ;;
esac
barrier stepped
if [ "$ME" = b ]; then
    kernel_bug && report_bug || pass "b: no kernel bug report"
fi
barrier checked
# Leave the modules loaded: a bug above may have left them in a bad state.
barrier end
finish
