# qemu-ntb

A chip-agnostic virtual PCIe NTB (Non-Transparent Bridge) device for QEMU.
It connects two QEMU instances with shared memory windows, doorbells,
scratchpads and a DMA engine. On the Linux side a small `ntb_hw_*` driver
lets the kernel's NTB stack (`ntb_transport`, `ntb_netdev`, `ntb_perf`,
`ntb_tool`) run unmodified.

- Specification: `docs/SPEC.md`
- Prototype device (vfio-user server): `ntbd/`
- Linux driver: `driver/`
- Tests: `scripts/run-all.sh` (see `docs/SETUP.md`)
- Two-VM demo: `scripts/demo.sh`
- Plan and status: `docs/PLAN.md`; upstream findings: `docs/UPSTREAM-NOTES.md`
