#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Two captured tmux panes -> one SVG picture of a terminal window."""
import sys
from html import escape

a = [l.rstrip() for l in open(sys.argv[1]).read().rstrip("\n").split("\n")]
b = [l.rstrip() for l in open(sys.argv[2]).read().rstrip("\n").split("\n")]
while a and not a[-1]: a.pop()
while b and not b[-1]: b.pop()
titles = sys.argv[4:6]
CW, LH, FS, PAD, TOP = 7.83, 19, 13, 16, 40
cols = max(len(l) for l in a + b) + 1
rows = max(len(a), len(b))
pw = cols * CW + 2 * PAD
W = 2 * pw + 12
H = TOP + 30 + rows * LH + PAD
o = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{W:.0f}" height="{H:.0f}" viewBox="0 0 {W:.0f} {H:.0f}" role="img" aria-label="Two VMs on a virtual NTB: ping, a web page and 64 MiB over ntb_netdev">',
     '<style>text{font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,"Liberation Mono",monospace;font-size:%dpx;white-space:pre}'
     '.t{fill:#d6deeb}.p{fill:#7fdbca}.c{fill:#ffffff;font-weight:600}.h{fill:#8a94a6}.k{fill:#c3e88d}</style>' % FS,
     f'<rect width="{W:.0f}" height="{H:.0f}" rx="10" fill="#0d1117"/>',
     f'<rect width="{W:.0f}" height="{TOP-8}" rx="10" fill="#161b22"/><rect y="{TOP-18}" width="{W:.0f}" height="10" fill="#161b22"/>']
for i, c in enumerate(("#ff5f56", "#ffbd2e", "#27c93f")):
    o.append(f'<circle cx="{20+i*20}" cy="16" r="6" fill="{c}"/>')
o.append(f'<text x="{W/2:.0f}" y="21" text-anchor="middle" class="h">scripts/demo.sh — two VMs, one virtual PCIe NTB</text>')
for n, (lines, title) in enumerate(((a, titles[0]), (b, titles[1]))):
    x0 = n * (pw + 12)
    if n:
        o.append(f'<line x1="{x0-6:.0f}" y1="{TOP}" x2="{x0-6:.0f}" y2="{H-8:.0f}" stroke="#30363d"/>')
    o.append(f'<text x="{x0+PAD:.0f}" y="{TOP+14}" class="h">{escape(title)}</text>')
    for r, line in enumerate(lines):
        y = TOP + 30 + (r + 1) * LH - 5
        if "/# " in line[:6] or line.endswith(":/#"):
            pr, _, cmd = line.partition("#")
            cmd = cmd.strip()
            o.append(f'<text x="{x0+PAD:.0f}" y="{y}"><tspan class="p">{escape(pr)}#</tspan><tspan class="c"> {escape(cmd)}</tspan></text>')
        else:
            cls = "k" if ("0% packet loss" in line or "fnv=" in line) else "t"
            o.append(f'<text x="{x0+PAD:.0f}" y="{y}" class="{cls}">{escape(line)}</text>')
o.append("</svg>")
open(sys.argv[3], "w").write("\n".join(o) + "\n")
print(f"{W:.0f}x{H:.0f}")
