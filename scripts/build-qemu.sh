#!/bin/bash
# Builds QEMU with the qntb device (qemu/hw/misc/qntb.c).
#
# The pristine QEMU source in third_party/src is not modified: a hard-linked
# copy is made, qntb.c and its header are added, and qemu/qntb-build.patch
# hooks the file into Kconfig and meson (patch replaces the files it edits,
# so the links to the pristine tree break only for those).
#
# Usage: scripts/build-qemu.sh           # incremental after the first run
# Result: third_party/install-qntb/bin/qemu-system-x86_64
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TP="$ROOT/third_party"
VER="${QEMU_VERSION:-11.1.3}"
SRC="$TP/src/qemu-$VER"
TREE="$TP/src/qemu-$VER-qntb"
BUILD="$TP/build/qemu-qntb"
PREFIX="$TP/install-qntb"

[ -d "$SRC" ] || { echo "missing $SRC (see docs/SETUP.md)" >&2; exit 1; }

if [ ! -e "$TREE/.qntb-patched" ]; then
    rm -rf "$TREE"
    cp -al "$SRC" "$TREE"
    (cd "$TREE" && patch -p1 --quiet < "$ROOT/qemu/qntb-build.patch")
    touch "$TREE/.qntb-patched"
fi
# Always refresh the device sources (copies, never links).
install -m 644 "$ROOT/qemu/hw/misc/qntb.c" "$TREE/hw/misc/qntb.c"
install -m 644 "$ROOT/include/qntb_hw.h" "$TREE/hw/misc/qntb_hw.h"

if [ ! -e "$BUILD/build.ninja" ]; then
    mkdir -p "$BUILD"
    (cd "$BUILD" && "$TREE/configure" --prefix="$PREFIX" \
        --target-list=x86_64-softmmu --enable-kvm --enable-slirp \
        --disable-docs --disable-werror > configure.log)
fi
make -C "$BUILD" -j"$(nproc)" install > "$BUILD/make.log" 2>&1 ||
    { grep -E 'error|Error' "$BUILD/make.log" | head -n 30; exit 1; }
grep -E 'qntb\.c.*warning' -A3 "$BUILD/make.log" || true
echo "$PREFIX/bin/qemu-system-x86_64"
