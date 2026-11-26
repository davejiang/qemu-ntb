#!/bin/bash
# SPEC §12: live migration must be blocked. Starts a migration over QMP in a
# VM with a qntb device; QEMU must refuse.
# NTB_IMPL=qemu: the qntb device's blocker must refuse it.
# NTB_IMPL=ntbd: QEMU 11.1.3 does not refuse (vfio-user client bug,
#   docs/UPSTREAM-NOTES.md §3), so this check fails there by design.
# Usage: scripts/run-migration.sh [ntbd options...]
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEST=tests/p2-basic.sh          # prepare_share needs a script; it is not run
. "$ROOT/scripts/lib-harness.sh"

prepare_share
rm -f "$SHARE/autorun.sh"
start_ntbd "$@"

QMP="$RUN/qmp.sock"
NO_SHARE=1 timeout 60 "$ROOT/scripts/run-vm.sh" a "$RUN/a.sock" -- -qmp "unix:$QMP,server=on,wait=off" \
    > "$LOGS/vm-a.log" 2>&1 < /dev/null &
VM=$!
for _ in $(seq 100); do [ -S "$QMP" ] && grep -q "qemu-ntb guest" "$LOGS/vm-a.log" && break; sleep 0.1; done

python3 -I - "$QMP" "$NTB_IMPL" <<'PY' > "$OUT/share/result-a.txt"
import json, socket, sys, time
s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); f = s.makefile('rw')
def cmd(name, **args):
    f.write(json.dumps({"execute": name, "arguments": args}) + "\n"); f.flush()
    while True:
        r = json.loads(f.readline())
        if "return" in r or "error" in r:
            return r
json.loads(f.readline())                     # greeting
cmd("qmp_capabilities")
r = cmd("migrate", uri="exec:cat > /dev/null")
time.sleep(0.5)
st = cmd("query-migrate")["return"].get("status", "none")
fails = 0
# The refusal must come from the NTB device, not from another device
want = "qntb" if sys.argv[2] == "qemu" else "vfio"
if "error" in r and want in r["error"]["desc"].lower():
    print("PASS migration refused:", r["error"]["desc"])
else:
    print("FAIL migration not refused:", r, "status:", st); fails += 1
if st in ("active", "completed", "device", "pre-switchover"):
    print("FAIL migration proceeded:", st); fails += 1
cmd("quit")
print(f"RESULT: {fails} failures")
PY
wait "$VM" 2>/dev/null
stop_ntbd
check_result a
check_kernel_log a
exit $HARNESS_FAIL
