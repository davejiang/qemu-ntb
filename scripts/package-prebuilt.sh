#!/bin/bash
# Packs what the QEMU device needs at run time into one archive, laid out
# like a source build so the scripts work unchanged once it is unpacked
# into a checkout (scripts/get-prebuilt.sh):
#   third_party/install-qntb/   QEMU with qntb (x86-64 system emulator only)
#   third_party/build/linux/arch/x86/boot/bzImage
#   third_party/kbuild/         kit to build modules for that kernel (M=)
#   out/initramfs.cpio.gz, driver/ntb_hw_qntb.ko, tests/tools/tcpblast
# Usage: scripts/package-prebuilt.sh <version>   -> out/qemu-ntb-<version>-x86_64-linux.tar.xz
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VER="${1:?version}"
TP="$ROOT/third_party"
KSRC="$TP/src/linux-7.3.6"
KBUILD="$TP/build/linux"
NAME="qemu-ntb-$VER-x86_64-linux"
STAGE="$ROOT/out/$NAME"
rm -rf "$STAGE"
mkdir -p "$STAGE/third_party/install-qntb/bin" "$STAGE/third_party/build/linux/arch/x86/boot" \
    "$STAGE/out" "$STAGE/driver" "$STAGE/tests/tools"

# QEMU: the binary and the firmware a q35 guest without UEFI uses
Q="$TP/install-qntb"
install -m 755 "$Q/bin/qemu-system-x86_64" "$STAGE/third_party/install-qntb/bin/"
strip "$STAGE/third_party/install-qntb/bin/qemu-system-x86_64"
mkdir -p "$STAGE/third_party/install-qntb/share/qemu"
( cd "$Q/share/qemu" && cp -a bios-256k.bin bios.bin kvmvapic.bin linuxboot_dma.bin \
    multiboot_dma.bin pvh.bin vgabios*.bin efi-*.rom keymaps \
    "$STAGE/third_party/install-qntb/share/qemu/" )

install -m 644 "$KBUILD/arch/x86/boot/bzImage" "$STAGE/third_party/build/linux/arch/x86/boot/"
install -m 644 "$ROOT/out/initramfs.cpio.gz" "$STAGE/out/"
install -m 644 "$ROOT/driver/ntb_hw_qntb.ko" "$STAGE/driver/"
install -m 755 "$ROOT/tests/tools/tcpblast" "$STAGE/tests/tools/"

# Module build kit (as for a distribution's kernel headers package), plus
# the two private dmaengine headers the driver includes
make -s -C "$KSRC" O="$KBUILD" run-command \
    KBUILD_RUN_COMMAND="\$(srctree)/scripts/package/install-extmod-build $STAGE/third_party/kbuild"
install -D -m 644 "$KSRC/drivers/dma/virt-dma.h" "$STAGE/third_party/kbuild/drivers/dma/virt-dma.h"
install -D -m 644 "$KSRC/drivers/dma/dmaengine.h" "$STAGE/third_party/kbuild/drivers/dma/dmaengine.h"

cat > "$STAGE/PREBUILT" <<EOF
qemu-ntb $VER prebuilt for x86-64 Linux
built $(date -u +%Y-%m-%d) from $(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo unknown)
QEMU 11.1.3 with qntb, guest Linux 7.3.6
EOF
cp "$ROOT/LICENSING.md" "$ROOT/LICENSE-GPL-2.0" "$ROOT/LICENSE-MIT" "$STAGE/"
tar -C "$ROOT/out" -cJf "$ROOT/out/$NAME.tar.xz" "$NAME"
( cd "$ROOT/out" && sha256sum "$NAME.tar.xz" > "$NAME.tar.xz.sha256" )
du -h "$ROOT/out/$NAME.tar.xz"
