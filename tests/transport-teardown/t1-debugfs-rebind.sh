#!/bin/sh
# Patch 01/15: after unbind, ntb_transport leaves its device debugfs
# directory behind; on rebind debugfs_create_dir() fails with -EEXIST and
# qp0 statistics are not recreated. Deterministic. Checked on a.
. /mnt/share/teardown-lib.sh
load_hw || finish
modprobe ntb_transport || fail "modprobe ntb_transport"
barrier loaded
if [ "$ME" = a ]; then
    D=/sys/kernel/debug/ntb_transport/$NTBDEV
    [ -d "$D/qp0" ] && pass "qp0 debugfs directory after probe" || fail "no $D/qp0 after probe"
    echo "$NTBDEV" > /sys/bus/ntb/drivers/ntb_transport/unbind
    [ ! -e "$D" ] && pass "device debugfs directory removed on unbind" ||
        fail "device debugfs directory $D remains after unbind"
    n=$(dmesg | wc -l)
    echo "$NTBDEV" > /sys/bus/ntb/drivers/ntb_transport/bind
    [ -d "$D/qp0" ] && pass "qp0 debugfs directory recreated on rebind" ||
        fail "qp0 debugfs directory missing after rebind"
    msg=$(dmesg | tail -n +$((n + 1)) | grep -m 1 "already exists in 'ntb_transport'")
    [ -z "$msg" ] && pass "no debugfs -EEXIST message on rebind" || fail "rebind: $msg"
fi
barrier checked
rmmod ntb_transport || fail "rmmod ntb_transport"
barrier end
finish
