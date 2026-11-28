#!/bin/bash
# Downloads and unpacks the QEMU and Linux sources into third_party/src,
# checked against pinned SHA-256 sums (docs/getting-started.md, "Sources").
# Usage: scripts/fetch-sources.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DL="$ROOT/third_party/dl"
SRC="$ROOT/third_party/src"
mkdir -p "$DL" "$SRC"

fetch() {  # url sha256 dir
    local url="$1" sum="$2" dir="$3" f
    f="$DL/$(basename "$url")"
    [ -d "$SRC/$dir" ] && return
    if [ ! -f "$f" ]; then
        curl -fL --retry 3 -o "$f.part" "$url"
        mv "$f.part" "$f"
    fi
    echo "$sum  $f" | sha256sum -c --quiet - || { echo "checksum mismatch: $f" >&2; exit 1; }
    tar -xf "$f" -C "$SRC"
    [ -d "$SRC/$dir" ] || { echo "$f did not unpack to $dir" >&2; exit 1; }
}

fetch https://download.qemu.org/qemu-11.1.3.tar.xz \
    5a8289c7940dc77d3873c81a6c29ba3afe1446fc9d36e77fa1658cdbecb84b22 qemu-11.1.3
fetch https://cdn.kernel.org/pub/linux/kernel/v7.x/linux-7.3.6.tar.xz \
    8183d475a76a0faffa92d6cd500af421f589dfd0300a0f1060bb875e11d45723 linux-7.3.6
echo "sources in $SRC"
