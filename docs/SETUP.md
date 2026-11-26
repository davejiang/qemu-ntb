# Development environment (P0)

Host: WSL2 (Ubuntu 22.04), with KVM access (`/dev/kvm`), GCC 11.4.

## Third-party components

All of them live under `third_party/`. Source trees are not modified, builds
are done out of tree (`third_party/build/`), installs go to
`third_party/install/`.

| Component | Version | Verification |
|---|---|---|
| QEMU | 11.1.3 | `qemu-11.1.3.tar.xz.sig`, key `CEAC C9E1 5534 EBAB B82D 3FA0 3353 C9CE F108 B584` (Michael Roth). sha256 `5a8289c7940dc77d3873c81a6c29ba3afe1446fc9d36e77fa1658cdbecb84b22` |
| Linux (guest) | 7.3.6 | kernel.org `sha256sums.asc`, key `B886 8C80 BA62 A1FF FAF5 FDA9 632D 3A06 589D A6B1` (checksum autosigner). sha256 `8183d475a76a0faffa92d6cd500af421f589dfd0300a0f1060bb875e11d45723` |
| libvfio-user | git `1380c47c14632afc180168f995e72470ad323aba` (v0.8-11, 2026-11-24) | GitHub `nutanix/libvfio-user`, commit pinned (no signed releases) |
| meson | 1.12.1 | `third_party/tools/venv` (pip) |

GPG keys are in `third_party/gnupg` (the system keyring was not touched).

System packages: `libglib2.0-dev libpixman-1-dev libjson-c-dev libslirp-dev libcmocka-dev`, plus `busybox-static`.

## Build

```sh
TP=third_party
# QEMU (the vfio-user client is enabled by default)
mkdir -p $TP/build/qemu && cd $TP/build/qemu
../../src/qemu-11.1.3/configure --prefix=$PWD/../../install \
    --target-list=x86_64-softmmu --enable-kvm --enable-slirp --disable-docs --disable-werror
ninja && ninja install

# libvfio-user: the debug build enables -Werror and GCC 11 reports a false
# positive maybe-uninitialized in samples/client.c; hence debug=false + -g.
$TP/tools/venv/bin/meson setup $TP/build/libvfio-user $TP/src/libvfio-user \
    --prefix=$PWD/$TP/install -Ddebug=false -Doptimization=2 -Dc_args=-g -Ddebug-logs=enabled
ninja -C $TP/build/libvfio-user install

# Guest kernel: defconfig + kvm_guest.config + NTB modules
make -C $TP/src/linux-7.3.6 O=$PWD/$TP/build/linux defconfig kvm_guest.config
$TP/src/linux-7.3.6/scripts/config --file $TP/build/linux/.config \
    -e PCI_MSI -e DEBUG_FS -e DMADEVICES -e DMA_ENGINE \
    -m NTB -m NTB_TRANSPORT -m NTB_NETDEV -e NTB_MSI -m NTB_MSI_TEST \
    -m NTB_PERF -m NTB_TOOL -m NTB_PINGPONG -e DYNAMIC_DEBUG -e IKCONFIG -e IKCONFIG_PROC \
    -e DEBUG_KERNEL -e DEBUG_ATOMIC_SLEEP -e PROVE_LOCKING -e DEBUG_SPINLOCK \
    -e DEBUG_MUTEXES -e DEBUG_OBJECTS -e DEBUG_LIST -e DEBUG_SHIRQ
make -C $TP/src/linux-7.3.6 O=$PWD/$TP/build/linux olddefconfig
make -C $TP/src/linux-7.3.6 O=$PWD/$TP/build/linux -j8 bzImage modules

scripts/mkinitramfs.sh      # out/initramfs.cpio.gz
```

## Running

```sh
scripts/run-vm.sh a                     # without a vfio-user device
scripts/run-vm.sh a /path/to/dev.sock   # with vfio-user-pci
```

Guest RAM is `memory-backend-memfd,share=on` so that the vfio-user server can
map guest memory into its own address space. `out/share` on the host is
`/mnt/share` in the guest (9p).

Environment overrides of `run-vm.sh`: `KERNEL`, `INITRD` (other kernel or
initramfs, e.g. a KASAN build), `KAPPEND` (extra kernel command line),
`NO_SHARE=1` (no 9p share; needed for migration tests, since 9p blocks
migration). `mkinitramfs.sh` takes `KBUILD` (kernel build directory) and
`INITRD_NAME`. The guest init understands `qntb.autorun=<test>` (a test from
the share), `qntb.run=<path>` (a script inside the initramfs) and
`qntb.setup=`.

## P0 acceptance result (2026-11-24)

- Two VMs (a, b) boot at the same time, kernel 7.3.6, NTB modules in the initramfs.
- The libvfio-user sample `gpio-pci-idio-16` shows up in the guest as `0000:00:04.0 0x494f:0x0dc8`.
- The server log shows that guest RAM is mapped:
  `mapped DMA region iova=[0x100000, 0x40000000) ...`. So `ntbd` can access the
  memory of both guests directly (the basic assumption of the PLAN.md
  architecture).

## Tests

```sh
scripts/run-all.sh            # builds and runs all tests, prints a summary
scripts/run-all.sh netdev     # only tests whose name contains "netdev"
```

| Test | What it checks |
|---|---|
| `p2-basic` | ntb_tool: link, spads, doorbells, MW in both directions, isolation with a closed window |
| `p2-pingpong` | kernel `ntb_pingpong` |
| `p2-adversarial` | opening a window onto read-only ROM (ntbd must not crash) |
| `p3-netdev` | `ntb_transport` + `ntb_netdev`, ping, integrity with `tcpblast` (MMIO path) |
| `p3-netdev-dma` | the same with `use_dma=1` and 64 MiB |
| `p4-perf` | `ntb_perf` CPU and DMA paths (low speed in DMA mode counts as a failure) |
| `p5-selftest` | Linux's own `ntb_test.sh` selftest, single-VM loopback (with the address format fix) |
| `p5-dma-adversarial` | `tests/kmod/qntb_dmatest.ko`: DMA error codes 1–8, HEAD rewind, closing a window mid-transfer, BAR0 access rules, XLAT validation, latency of the other end during DMA |
| `p5-selftest-fix` | upstream `ntb_tool` regression: the unmodified selftest fails with the kernel's module and passes with the fixed one |
| `p5-ntb_tool-uaf` | fix for the upstream `ntb_tool` remove use-after-free |
| `p5-dmaengine-client` | `tests/kmod/qntb_dmaclient.ko`: the driver's dmaengine error path (WRITE_FAILED, ABORTED, restart) |
| `p5-reconnect` | B's QEMU is killed and restarted; the link goes down/up, spads work, ntbd stays up (`scripts/run-reconnect.sh`) |

Runners: `run-pair.sh` (two VMs) and `run-single.sh` (both ends in one VM);
shared logic in `scripts/lib-harness.sh`. A test fails when: the guest test
reports a failure or writes no result, a VM times out, ntbd dies during the
test or exits with a non-zero code, or a bug-detector signature shows up in
the guest kernel log (lockdep, sleeping in atomic context, oops, panic, hung
task, soft/hard lockup, RCU stall, UBSAN, KFENCE, list corruption). A guest
test passes only if its result file ends with `RESULT: 0 failures`.
`run-all.sh` keeps the logs of every run under `out/run-all/<test>/`.

The guest kernel is also built with `DETECT_HUNG_TASK`, `SOFTLOCKUP_DETECTOR`,
`HARDLOCKUP_DETECTOR`, `DMA_API_DEBUG`, `KFENCE`, `UBSAN`, `UBSAN_BOUNDS`.
KASAN is not enabled in the default build (slow); a separate KASAN build in
`third_party/build/linux-kasan` is used for upstream bug reports.

A single test: `scripts/run-pair.sh tests/<test>.sh [ntbd options]`; the
environment variables `P3_MIB` and `TRANSPORT_PARAMS` are passed to the p3
test. Building the driver needs the kernel source tree and
`CONFIG_DMA_VIRTUAL_CHANNELS` (virt-dma).

`run-pair.sh` starts ntbd and the two VMs and runs the test in both guests
through `qntb.autorun`. The guests synchronise through files in the shared
`out/share/sync` directory. Extra ntbd options can be passed to the script
(e.g. `-v`). Logs go to `out/logs/`, results to `out/share/result-{a,b}.txt`.
The guest kernel is built with lockdep and `DEBUG_ATOMIC_SLEEP`; the tests
also check that these warnings do not appear (the logs are searched).
