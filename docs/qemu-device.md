# The QEMU device

`qntb` is a PCI device built into QEMU. Each VM gets one function; two
functions connect over a UNIX socket and form one NTB link. The guest sees
the device described in the [specification](SPEC.md), so the same Linux
driver works with it and with `ntbd`.

The device is not part of upstream QEMU. This repository ships the source
(`qemu/hw/misc/qntb.c`) and a small build patch; `scripts/build-qemu.sh`
builds a QEMU with it (see [Getting started](getting-started.md)).

## Connecting two VMs

One end listens, the other connects. The listening end is end A
(`LINK_STATUS.SIDE = 0`).

```sh
# VM A
qemu-system-x86_64 ... -device qntb,socket=/tmp/ntb.sock,server=on
# VM B
qemu-system-x86_64 ... -device qntb,socket=/tmp/ntb.sock
```

The order does not matter: the connecting end retries until the listening
end is up. Both ends can also live in one VM (loopback, used by the Linux
selftest):

```sh
qemu-system-x86_64 ... \
    -device qntb,socket=/tmp/ntb.sock,server=on \
    -device qntb,socket=/tmp/ntb.sock
```

Guest RAM does not have to be shared memory: all accesses to the peer go
over the socket.

## Properties

| Property | Default | Meaning |
|---|---|---|
| `socket` | (required) | Path of the UNIX socket |
| `server` | `off` | `on`: listen on `socket` (end A); `off`: connect to it (end B) |
| `mw-count` | 2 | Memory windows, 1 or 2 |
| `mw0-size`, `mw1-size` | 4M, 1M | Window sizes, powers of two up to 1G |
| `spads` | 16 | Scratchpads, 9–128 |
| `doorbells` | 32 | Doorbell bits, 4–64 |
| `db-vectors` | 4 | MSI-X vectors for doorbells |
| `msix-spare` | 4 | Extra MSI-X vectors for `ntb_msi` (used when `msi-fwd=on`) |
| `dma-channels` | 4 | DMA channels, 0–8 |
| `msi-fwd` | `on` | Inbound MSI forwarding (SPEC §7.3), needed by Linux `ntb_msi` |

`mw-count`, the window sizes, `spads` and `doorbells` must be equal on both
ends. If they differ, `LINK_STATUS.CFG_MISMATCH` is set and the link stays
down. The other properties may differ.

## Link lifetime

- If the peer QEMU exits or is killed, the link goes down at once. When a
  new peer connects, it comes up again once both drivers enable it.
- If the peer stops answering (stopped with `SIGSTOP`, hung, or stuck in a
  debugger), the link goes down after 2 seconds without any message from it.
  Both ends send a keepalive every 500 ms.
- A VM reset or the `RESET` register resets that end only; the peer sees the
  link go down.

## Migration

Live migration is blocked: `migrate` fails with
`qntb: migration of an NTB link is not supported`, and QEMU refuses to start
with `-only-migratable`.

## How it works

The device talks to its peer with small messages (the
[link protocol](protocol.md)). Writes to the peer (spads, doorbells, memory
window writes) are posted: they are queued and the vCPU continues. Reads
from the peer wait for an answer. Every read of the control BAR first
exchanges a SYNC message with the peer; this gives the barrier the
specification relies on (SPEC §4): after a BAR0 read returns, everything
this end sent before has reached the peer.

Four threads per device do the work outside the vCPUs:

| Thread | Job |
|---|---|
| rx | Owns the connection, reads messages, answers SYNC and keepalives |
| apply | Applies the peer's operations to this VM (memory, spads, doorbells) |
| tx | Writes queued messages to the socket |
| dma | Runs the DMA channels |

None of them needs the QEMU big lock, so two QEMUs that wait for each other
cannot deadlock. Guest memory is accessed directly; interrupts are raised
from the main loop.

## Performance

Memory window accesses are trapped and sent as messages, so CPU copies
through a window are slow (well under 1 MiB/s for `ntb_netdev` without DMA).
Use the DMA engine for bulk data: `ntb_perf` reaches several hundred MB/s and
`ntb_netdev` with `use_dma=1` about 40 MiB/s on a laptop. A faster path that
maps the peer's memory directly is planned.

## Limitations

- x86-64 hosts only (the protocol uses host byte order).
- No guest IOMMU: DMA and window accesses go to guest physical addresses.
- Two ends per link; no multi-port topologies.
