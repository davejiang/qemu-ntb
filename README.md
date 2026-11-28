# qemu-ntb

A virtual PCIe NTB (Non-Transparent Bridge) for QEMU. It connects two VMs
the way an NTB adapter connects two hosts: shared memory windows,
doorbells, scratchpads and a DMA engine. The Linux NTB stack runs on it
unmodified, so `ntb_transport`, `ntb_netdev`, `ntb_perf`, `ntb_msi` and the
kernel selftest work in VMs, without NTB hardware.

```mermaid
flowchart LR
    subgraph A["VM A"]
        direction TB
        a1["ntb_transport, ntb_netdev, ..."] --- a2["ntb_hw_qntb"] --- a3["qntb (PCI device)"]
    end
    subgraph B["VM B"]
        direction TB
        b1["ntb_transport, ntb_netdev, ..."] --- b2["ntb_hw_qntb"] --- b3["qntb (PCI device)"]
    end
    a3 <-->|UNIX socket| b3
```

The device is not tied to any real chip. It follows an open
[specification](docs/SPEC.md) that maps directly onto the Linux NTB API.

## What you can do with it

- Develop and test NTB drivers and clients without hardware.
- Run `ntb_netdev` and other NTB transports between two VMs.
- Test your own software on an NTB setup in CI.
- Use the link from ordinary programs: [ntb-lab](https://github.com/oguzhankynk/ntb-lab)
  has a small kernel module for shared memory, doorbells and DMA from user
  space, and a step-by-step tutorial with two VMs.

## Status

| | |
|---|---|
| QEMU device (`qemu/hw/misc/qntb.c`) | Works; passes the full test suite. Not part of upstream QEMU. |
| vfio-user prototype (`ntbd/`) | Works with stock QEMU 11.1; no MSI forwarding. |
| Linux driver (`driver/`) | All required NTB ops, spads, doorbell vectors, a dmaengine provider. |
| Tests | 14 tests with the QEMU device (13 with `ntbd`), including the Linux selftest, fault injection and isolation checks. |
| Fast memory window path | Works with KVM and shared guest RAM: the peer's memory is mapped behind the window. Without it, window accesses fall back to messages. |

Found along the way: two Linux `ntb_tool` bugs (fixes sent) and a QEMU
vfio-user migration bug (reported). See [Upstream notes](docs/UPSTREAM-NOTES.md).

## Try it in a minute

With Docker (or Podman) on an x86-64 Linux host:

```sh
docker run --rm -it --device /dev/kvm ghcr.io/oguzhankynk/qemu-ntb
```

Two VMs open side by side in tmux, joined by the virtual NTB, with an IP
network over it (`ping 10.99.0.2`). Without `--device /dev/kvm` (macOS,
Windows, a VM without nested virtualization) the VMs run under emulation:
slower, but everything works. Leave with `poweroff -f` in both VMs.

Or in a checkout, without building anything (glibc 2.35+, and
`libglib2.0-0 libpixman-1-0 libslirp0 tmux curl xz-utils`):

```sh
git clone https://github.com/oguzhankynk/qemu-ntb && cd qemu-ntb
scripts/get-prebuilt.sh                  # QEMU with qntb, guest kernel, driver
scripts/demo.sh                          # the same two VMs
NTB_IMPL=qemu scripts/run-pair.sh tests/p2-basic.sh   # a test between them
```

The bundle also has a kit to build kernel modules for the guest kernel, so
[ntb-lab](https://github.com/oguzhankynk/ntb-lab) works with it as is.

## Building from source

```sh
scripts/fetch-sources.sh                 # QEMU 11.1.3 and Linux 7.3.6, checksums pinned
scripts/build-qemu.sh                    # QEMU with the qntb device
scripts/build-kernel.sh                  # the guest kernel
make -C driver && scripts/mkinitramfs.sh # driver and initramfs
NTB_IMPL=qemu scripts/run-all.sh         # all tests
```

Details, and the `ntbd` prototype: [getting started](docs/getting-started.md).

Two VMs by hand:

```sh
qemu-system-x86_64 ... -device qntb,socket=/tmp/ntb.sock,server=on   # VM A
qemu-system-x86_64 ... -device qntb,socket=/tmp/ntb.sock             # VM B
```

## Documentation

- [Getting started](docs/getting-started.md): build, first link
- [The QEMU device](docs/qemu-device.md): properties, behaviour, limits
- [Specification](docs/SPEC.md): what the guest sees (registers, interrupts, DMA)
- [Link protocol](docs/protocol.md): for other implementations of an end
- [Testing](docs/testing.md): the test suite
- [Performance](docs/performance.md): what each path delivers
- [Plan](docs/PLAN.md) and [literature survey](docs/LITERATURE.md)

## Layout

| Path | Contents |
|---|---|
| `qemu/` | The QEMU device and its build patch |
| `ntbd/` | The vfio-user prototype |
| `driver/` | Linux `ntb_hw_qntb` |
| `include/qntb_hw.h` | Register definitions shared by all of them |
| `tests/`, `scripts/` | Guest tests, test modules, runners |
| `upstream/` | Fixes for upstream Linux, with their tests |

## License

Each part carries its own license in its SPDX headers: the QEMU device is
GPL-2.0-or-later, the Linux driver and test modules GPL-2.0-only, `ntbd`
and the tools MIT. See [LICENSING.md](LICENSING.md).
