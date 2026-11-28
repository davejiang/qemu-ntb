#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Record `tmux attach` of the qemu-ntb demo as an asciicast v2 file, while
typing scripted commands into the panes."""
import fcntl, json, os, pty, select, struct, subprocess, sys, termios, threading, time

W, H = int(sys.argv[2]), int(sys.argv[3])
OUT = sys.argv[1]
S = "qntb-demo"

def cap(p):
    return subprocess.run(["tmux", "capture-pane", "-p", "-t", f"{S}:0.{p}"],
                          capture_output=True, text=True).stdout

def keys(p, *k):
    subprocess.run(["tmux", "send-keys", "-t", f"{S}:0.{p}", *k])

def typ(p, text, enter=True):
    for ch in text:
        keys(p, "-l", ch)
        time.sleep(0.045)
    if enter:
        time.sleep(0.3)
        keys(p, "Enter")

def wait_for(p, s, t=60):
    end = time.time() + t
    while time.time() < end:
        if s in cap(p):
            return True
        time.sleep(0.2)
    return False

pid, fd = pty.fork()
if pid == 0:
    os.environ["TERM"] = "xterm-256color"
    os.execvp("tmux", ["tmux", "attach", "-t", S])
fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", H, W, 0, 0))
events, t0 = [], time.time()
done = threading.Event()

def reader():
    while not done.is_set():
        r, _, _ = select.select([fd], [], [], 0.1)
        if r:
            try:
                d = os.read(fd, 65536)
            except OSError:
                break
            events.append([round(time.time() - t0, 3), "o", d.decode("utf-8", "replace")])

th = threading.Thread(target=reader); th.start()
time.sleep(1.5)
typ(0, "ping -c 3 10.99.0.2")
wait_for(0, "packet loss", 20); time.sleep(1.2)
typ(0, "wget -qO- http://10.99.0.2/")
time.sleep(2.0)
typ(0, "tcpblast 10.99.0.2 5000 64")
wait_for(0, "mibps", 60); time.sleep(1.0)
typ(1, "cat /tmp/tcpblast.log")
time.sleep(1.5)
typ(1, "grep -E 'rx_bytes|tx_bytes' /sys/kernel/debug/ntb_transport/*/qp0/stats")
time.sleep(4.0)
done.set(); th.join()
subprocess.run(["tmux", "detach-client", "-s", S])
with open(OUT, "w") as f:
    f.write(json.dumps({"version": 2, "width": W, "height": H}) + "\n")
    for e in events:
        f.write(json.dumps(e) + "\n")
print(len(events), "events,", round(events[-1][0], 1), "s")
