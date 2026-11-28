# Licensing

qemu-ntb is made of parts under different licenses. Source files state
their license in an SPDX-License-Identifier line; files without one are
under the MIT license.

| Path | License |
|---|---|
| `qemu/` | GPL-2.0-or-later (built into QEMU, which is GPL-2.0) |
| `driver/`, `tests/kmod/` | GPL-2.0-only (Linux kernel modules) |
| `upstream/` | GPL-2.0-only (changes to Linux) |
| `include/qntb_hw.h` | GPL-2.0-only OR MIT |
| `ntbd/`, `tests/tools/` | MIT |
| `scripts/`, `tests/*.sh`, `demo/`, `docs/` | MIT |

The license texts are in [`LICENSE-GPL-2.0`](LICENSE-GPL-2.0) and
[`LICENSE-MIT`](LICENSE-MIT).

Copyright (c) 2026 Oguzhan KAYNAK
