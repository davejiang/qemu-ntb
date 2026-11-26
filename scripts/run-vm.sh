#!/bin/bash
# Starts a guest VM.
# Usage: scripts/run-vm.sh <name> [vfio-user-socket] [-- extra qemu arguments]
#   scripts/run-vm.sh a /tmp/qntb-a.sock
# Console: serial port on stdio (quit: Ctrl-A X).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
QEMU="$ROOT/third_party/install/bin/qemu-system-x86_64"
# KERNEL / INITRD can be overridden (e.g. a KASAN build)
KERNEL="${KERNEL:-$ROOT/third_party/build/linux/arch/x86/boot/bzImage}"
INITRD="${INITRD:-$ROOT/out/initramfs.cpio.gz}"

NAME="${1:?vm name required (a/b)}"; shift
SOCK=""
if [ $# -gt 0 ] && [ "$1" != "--" ]; then SOCK="$1"; shift; fi
[ "${1:-}" = "--" ] && shift

MEM="${MEM:-1G}"
mkdir -p "$ROOT/out/share"

ARGS=(
    -machine q35,accel=kvm -cpu host -smp 2
    # Shared memory so that the vfio-user server can access guest RAM
    -object "memory-backend-memfd,id=ram0,size=$MEM,share=on"
    -machine memory-backend=ram0 -m "$MEM"
    -kernel "$KERNEL" -initrd "$INITRD"
    -append "console=ttyS0 qntb.name=$NAME loglevel=7${AUTORUN:+ qntb.autorun=$AUTORUN}${SETUP:+ qntb.setup=$SETUP}${KAPPEND:+ $KAPPEND}"
    -nographic -no-reboot
)
# NO_SHARE=1: no 9p share (9p blocks migration by itself)
if [ -z "${NO_SHARE:-}" ]; then
    ARGS+=(-fsdev "local,id=fs0,path=$ROOT/out/share,security_model=none"
           -device virtio-9p-pci,fsdev=fs0,mount_tag=qntbshare)
fi
# One or two vfio-user devices: SOCK, plus the SOCK2 environment variable
for s in "$SOCK" "${SOCK2:-}"; do
    [ -n "$s" ] || continue
    ARGS+=(-device "{\"driver\":\"vfio-user-pci\",\"socket\":{\"path\":\"$s\",\"type\":\"unix\"}}")
done

exec "$QEMU" "${ARGS[@]}" "$@"
