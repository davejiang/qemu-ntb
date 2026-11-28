#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Two captured tmux panes -> one SVG picture of a terminal window, one\npane above the other (readable at the width of a README)."""
import sys
from html import escape

a = [l.rstrip() for l in open(sys.argv[1]).read().rstrip("\n").split("\n")]
b = [l.rstrip() for l in open(sys.argv[2]).read().rstrip("\n").split("\n")]
while a and not a[-1]: a.pop()
while b and not b[-1]: b.pop()
titles = sys.argv[4:6]
CW, LH, FS, PAD, TOP = 7.83, 19, 13, 18, 40
cols = max(len(l) for l in a + b) + 1
GAP = 26                       # between the panes: a rule and the next title
W = cols * CW + 2 * PAD
H = TOP + 2 * 26 + (len(a) + len(b)) * LH + GAP + PAD
o = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{W:.0f}" height="{H:.0f}" viewBox="0 0 {W:.0f} {H:.0f}" role="img" aria-label="Two VMs on a virtual NTB: ping, a web page and 64 MiB over ntb_netdev">',
     '<style>text{font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,"Liberation Mono",monospace;font-size:%dpx;white-space:pre}'
     '.t{fill:#d6deeb}.p{fill:#7fdbca}.c{fill:#ffffff;font-weight:600}.h{fill:#8a94a6}.k{fill:#c3e88d}</style>' % FS,
     f'<rect width="{W:.0f}" height="{H:.0f}" rx="10" fill="#0d1117"/>',
     f'<rect width="{W:.0f}" height="{TOP-8}" rx="10" fill="#161b22"/><rect y="{TOP-18}" width="{W:.0f}" height="10" fill="#161b22"/>']
for i, c in enumerate(("#ff5f56", "#ffbd2e", "#27c93f")):
    o.append(f'<circle cx="{20+i*20}" cy="16" r="6" fill="{c}"/>')
o.append(f'<text x="{W/2:.0f}" y="21" text-anchor="middle" class="h">scripts/demo.sh — two VMs, one virtual PCIe NTB</text>')
y = TOP
for n, (lines, title) in enumerate(((a, titles[0]), (b, titles[1]))):
    if n:
        o.append(f'<line x1="{PAD}" y1="{y + GAP/2 - 4:.0f}" x2="{W-PAD:.0f}" y2="{y + GAP/2 - 4:.0f}" stroke="#30363d"/>')
        y += GAP
    o.append(f'<text x="{PAD}" y="{y+14}" class="h">{escape(title)}</text>')
    y += 26
    for line in lines:
        y += LH
        if "/# " in line[:6] or line.endswith(":/#"):
            pr, _, cmd = line.partition("#")
            cmd = cmd.strip()
            o.append(f'<text x="{PAD}" y="{y-5}"><tspan class="p">{escape(pr)}#</tspan><tspan class="c"> {escape(cmd)}</tspan></text>')
        else:
            cls = "k" if ("0% packet loss" in line or "fnv=" in line) else "t"
            o.append(f'<text x="{PAD}" y="{y-5}" class="{cls}">{escape(line)}</text>')
o.append("</svg>")
open(sys.argv[3], "w").write("\n".join(o) + "\n")
print(f"{W:.0f}x{H:.0f}")
