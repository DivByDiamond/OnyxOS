#!/usr/bin/env python3
"""Drive the M3 desktop scenario in a booted OnyxOS guest.

Used by qemu-desk-smoke.sh. Boots the full chain (OnyxBoot -> kernel ->
login) with a ramfb framebuffer (1280x720) and a USB tablet, logs in
as root, runs `onyxdesk --autostart osnake`, then injects tablet input
through QMP `input-send-event` (the qemu-jstest-smoke.sh recipe):

  1. left click on the second launcher row (ochat-gui) -> the desk
     spawns it and SIGSTOPs the running osnake
     (APP_STARTED ochat-gui / APP_SUSPEND osnake markers);
  2. osnake hits its wall and is reaped via waitpid WNOHANG
     (APP_RETURN); with --once the desk then exits cleanly
     (DESK_EXIT 0).

Serial-log checks: INPUT_FOCUS 1 (P2-A syscall 105), DESK_READY,
APP_STARTED osnake, APP_STARTED ochat-gui, APP_SUSPEND osnake,
APP_RETURN, DESK_EXIT 0, no "illegal instruction". The alt-tab chord and
key forwarding are covered by the host tests (tests/native) — QEMU
headless cannot deliver key events to the virtio keyboard, and the
usb-tablet maps only the left button, so the smoke drives M3 with a
left click plus --once.
"""
import argparse
import json
import os
import re
import socket
import subprocess
import sys
import tempfile
import time

# The kernel maps usb-tablet axes to RELATIVE cursor motion with
# dx = value >> 12 and a dead zone of 3000 (stick_cursor.rs); QEMU
# dedupes identical consecutive abs values, so the steps alternate
# 28672/28673. Launcher rows are UI_ROW_H=12 px tall below the 24 px
# panel: row 1 (ochat-gui) is y in [36,48).
CLICK_X, CLICK_Y = 13, 37


def axis_steps(px):
    """Axis values whose >>12 shifts sum to px (alternating to dodge
    QEMU's same-value dedup)."""
    steps = []
    while px > 0:
        d = min(px, 7)  # 32767 >> 12 == 7
        steps.append(d * 4096 + (len(steps) % 2))
        px -= d
    return steps


def wait_for(log, pattern, timeout, start=0):
    end = time.time() + timeout
    rx = re.compile(pattern)
    while time.time() < end:
        with open(log, "rb") as f:
            f.seek(start)
            m = rx.search(f.read().decode("utf-8", "replace"))
        if m:
            return True
        time.sleep(0.3)
    return False


def size(log):
    return os.path.getsize(log)


class Qmp:
    def __init__(self, path):
        for _ in range(50):
            try:
                self.s = socket.socket(socket.AF_UNIX)
                self.s.connect(path)
                break
            except OSError:
                time.sleep(0.2)
        else:
            raise RuntimeError("QMP socket never appeared")
        self.f = self.s.makefile("rw")
        self.f.readline()  # greeting
        self.cmd("qmp_capabilities")

    def cmd(self, name, **args):
        self.f.write(json.dumps({"execute": name, "arguments": args}) + "\n")
        self.f.flush()
        while True:  # skip async events
            reply = json.loads(self.f.readline())
            if "return" in reply or "error" in reply:
                return reply

    def send(self, events):
        r = self.cmd("input-send-event", events=events)
        if "error" in r:
            raise RuntimeError(f"input-send-event: {r['error']}")

    def move(self, x, y):
        for v in axis_steps(x):
            self.send([{"type": "abs", "data": {"axis": "x", "value": v}}])
        for v in axis_steps(y):
            self.send([{"type": "abs", "data": {"axis": "y", "value": v}}])

    def button(self, name, down):
        self.send([{"type": "btn", "data": {"down": down, "button": name}}])

    def click(self, x, y, button="left"):
        self.move(x, y)
        time.sleep(0.3)
        self.button(button, True)
        self.button(button, False)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bios", required=True)
    ap.add_argument("--disk", required=True)
    ap.add_argument("--log", required=True)
    ap.add_argument("--timeout", type=int, default=240)
    a = ap.parse_args()

    sock = os.path.join(tempfile.mkdtemp(prefix="dskm3."), "qmp.sock")
    cmd = ["qemu-system-riscv64", "-machine", "virt", "-m", "256M",
           "-nographic",
           "-bios", a.bios,
           "-drive", f"file={a.disk},format=raw,if=none,id=drive0",
           "-device", "virtio-blk-device,drive=drive0",
           "-device", "ramfb",
           # USB HID tablet, the qemu-jstest-smoke.sh recipe: plain QMP
           # input-send-event reaches it under -nographic (virtio-input
           # devices stay unbound to a console headless, keys included).
           "-device", "qemu-xhci",
           "-device", "usb-tablet,id=tab0",
           "-qmp", f"unix:{sock},server=on,wait=off"]
    out = open(a.log, "wb")
    q = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=out,
                         stderr=subprocess.STDOUT)

    def say(text):
        q.stdin.write(text.encode())
        q.stdin.flush()

    def fail(msg):
        print(f"[-] FAIL: {msg}")
        sys.stdout.flush()
        q.kill()
        sys.exit(1)

    def check(pattern, label, timeout=60, start=0):
        if not wait_for(a.log, pattern, timeout, start):
            fail(f"missing in serial log: {label} (/{pattern}/)")
        print(f"[+] {label}")

    try:
        if not wait_for(a.log, r"login:", 120):
            fail("no login prompt")
        say("root\n")
        if not wait_for(a.log, r"Login OK|[Pp]assword:", 20):
            fail("login did not progress")
        if wait_for(a.log, r"[Pp]assword:", 1):
            say("\n")  # empty password on first boot
        if not wait_for(a.log, r"osh\$", 30):
            fail("no shell prompt")
        print("[+] logged in")

        qmp = Qmp(sock)
        mark = size(a.log)
        say("onyxdesk --autostart osnake --once\n")
        check(r"DESK_READY", "desk ready", 30, mark)
        check(r"INPUT_FOCUS 1", "P2-A input focus acquired (syscall 105)",
              10, mark)
        check(r"APP_STARTED osnake", "osnake launched", 10, mark)

        mark = size(a.log)
        qmp.click(CLICK_X, CLICK_Y)  # launcher row 1: ochat-gui
        check(r"APP_STARTED ochat-gui", "second app launched", 20, mark)
        check(r"APP_SUSPEND osnake", "running app SIGSTOPped on switch", 20,
              mark)

        # osnake steers into its wall and is reaped (WNOHANG); --once
        # then ends the session cleanly.
        mark = size(a.log)
        check(r"APP_RETURN", "exited app reaped via WNOHANG", 90, mark)
        check(r"DESK_EXIT 0", "clean desk exit (--once)", 20, mark)

        with open(a.log, "rb") as f:
            log_text = f.read().decode("utf-8", "replace")
        illegal = len(re.findall(r"illegal instruction", log_text))
        if illegal:
            fail(f"illegal instructions: {illegal}")
        print("[+] no illegal instructions")
        q.kill()
        print("[+] PASS: M3 desk smoke (focus, multi-app, SIGSTOP/SIGCONT)")
    except SystemExit:
        raise
    except Exception as e:
        fail(str(e))


if __name__ == "__main__":
    main()
