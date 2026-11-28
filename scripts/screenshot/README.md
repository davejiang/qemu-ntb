# docs/images/demo.svg

How the picture in the README is made, from a real run:

```sh
DEMO_DETACHED=1 NTB_IMPL=qemu scripts/demo.sh        # wait for "NTB link is up" in both panes
for p in 0 1; do tmux send-keys -t qntb-demo:0.$p "dmesg -n 1; clear" Enter; done
python3 scripts/screenshot/drive-demo.py /tmp/demo.cast 172 26   # types the commands
tmux capture-pane -p -t qntb-demo:0.0 | grep -v '^$' > /tmp/a.txt
tmux capture-pane -p -t qntb-demo:0.1 | grep -v '^$' > /tmp/b.txt
python3 scripts/screenshot/panes-to-svg.py /tmp/a.txt /tmp/b.txt docs/images/demo.svg \
    "VM a · 10.99.0.1" "VM b · 10.99.0.2"
tmux kill-session -t qntb-demo
```

`drive-demo.py` also records the session as an asciicast (v2) file.
