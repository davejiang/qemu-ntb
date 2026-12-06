#!/bin/bash
# Builds the guest kernel: defconfig + kvm_guest.config + the NTB modules and
# debug options (lockdep and friends), out of tree in third_party/build/linux.
# Usage: scripts/build-kernel.sh      (after scripts/fetch-sources.sh)
# KSRC: another kernel source tree; KBUILD: its build directory.
# KASAN=1: also KASAN (generic, inline), KASAN_VMALLOC, DEBUG_OBJECTS_WORK and
#   a 30 s hung task timeout, for the ntb_transport teardown tests. Applied
#   to an existing config too.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KSRC="${KSRC:-$ROOT/third_party/src/linux-7.3.6}"
KBUILD="${KBUILD:-$ROOT/third_party/build/linux}"
[ -d "$KSRC" ] || { echo "missing $KSRC (scripts/fetch-sources.sh)" >&2; exit 1; }

if [ ! -f "$KBUILD/.config" ]; then
    make -s -C "$KSRC" O="$KBUILD" defconfig kvm_guest.config
    "$KSRC/scripts/config" --file "$KBUILD/.config" \
        -e PCI_MSI -e DEBUG_FS -e DMADEVICES -e DMA_ENGINE \
        -m NTB -m NTB_TRANSPORT -m NTB_NETDEV -e NTB_MSI -m NTB_MSI_TEST \
        -m NTB_PERF -m NTB_TOOL -m NTB_PINGPONG -e DYNAMIC_DEBUG -e IKCONFIG -e IKCONFIG_PROC \
        -e DEBUG_KERNEL -e DEBUG_ATOMIC_SLEEP -e PROVE_LOCKING -e DEBUG_SPINLOCK \
        -e DEBUG_MUTEXES -e DEBUG_OBJECTS -e DEBUG_LIST -e DEBUG_SHIRQ
    make -s -C "$KSRC" O="$KBUILD" olddefconfig
fi
if [ -n "${KASAN:-}" ] && ! grep -q '^CONFIG_KASAN=y' "$KBUILD/.config"; then
    "$KSRC/scripts/config" --file "$KBUILD/.config" \
        -e KASAN -e KASAN_GENERIC -e KASAN_INLINE -e KASAN_VMALLOC \
        -e DEBUG_OBJECTS_WORK -e DEBUG_OBJECTS_TIMERS -e DETECT_HUNG_TASK \
        --set-val DEFAULT_HUNG_TASK_TIMEOUT 30
    make -s -C "$KSRC" O="$KBUILD" olddefconfig
fi
make -s -C "$KSRC" O="$KBUILD" -j"$(nproc)" bzImage modules
echo "$KBUILD/arch/x86/boot/bzImage"
