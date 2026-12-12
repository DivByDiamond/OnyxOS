#!/usr/bin/env bash
# qemu-desk-smoke.sh — desktop daemon boot smoke test.
#
# Boots the full chain (OnyxBoot -> FAT32 kernel.elf -> OnyxKernel ->
# /bin/init -> login), logs in as root (empty password on first boot),
# then runs `onyxdesk --autostart osnake --once` from the osh shell.
# The daemon claims /dev/fb0, launches osnake and waits; osnake is a
# terminal game that dies on its own when it hits a wall, so --once
# lets the daemon exit cleanly right after the child returns.
#
# `-device ramfb` attaches QEMU's fw_cfg framebuffer so the kernel's
# ramfb driver provides the real display geometry (same path as
# run-qemu-gui.sh); without it the kernel silently falls back to an
# invisible RAM framebuffer.
#
# Verifies in the serial log:
#   - DESK_READY                (fb open + GET_INFO + CLAIM ok)
#   - APP_STARTED osnake        (managed spawn ok)
#   - APP_RETURN                (osnake terminated, waitpid ok)
#   - DESK_EXIT 0               (clean session end, fb released)
#   - no "illegal instruction" lines
#
# Env:
#   DISK         — disk image override (default .build/onyx-boot-disk.img)
#   SMOKE_TOTAL  — total QEMU timeout in seconds (default 180)
set -u

source "$(dirname "$0")/qemu-lib.sh"
onyx_cd_root

LOG="${LOG:-$(new_serial_log onyx-dsmoke)}"
: > "$LOG"
BASE=()
qemu_base_args BASE
{
  sleep 40            # boot to login
  printf 'root\n'
  sleep 6
  printf '\n'         # empty password (first boot)
  sleep 6
  printf 'onyxdesk --autostart osnake --once\n'
  sleep 30            # osnake runs to its wall death; desk then exits
  printf '\n'         # extra newline for the returning osh prompt
  sleep 5
} | timeout --signal=KILL ${SMOKE_TOTAL:-180} qemu-system-riscv64 \
    "${BASE[@]}" \
    -bios .build/onyx-boot.bin \
    -drive file=${DISK:-.build/onyx-boot-disk.img},format=raw,if=none,id=drive0 \
    -device virtio-blk-device,drive=drive0 \
    -device ramfb > "$LOG" 2>&1

check() {
    if ! grep -aq "$1" "$LOG"; then
        echo "[-] $2 FAIL"
        echo "--- tail of $LOG ---"
        log_tail "$LOG" 30
        exit 1
    fi
    echo "[+] $2 OK"
}

check "DESK_READY" "desk ready"
check "APP_STARTED osnake" "osnake launched"
check "APP_RETURN" "osnake returned"
check "DESK_EXIT 0" "clean desk exit"
illegal=$(grep -ac "illegal instruction" "$LOG" || true)
if [ "$illegal" -ne 0 ]; then
    echo "[-] illegal instructions: $illegal"
    log_tail "$LOG" 30
    exit 1
fi
echo "[+] no illegal instructions"

# ── M3 scenario ─────────────────────────────────────────────────────
# Second boot with a ramfb + USB tablet and a QMP socket: run
# `onyxdesk --autostart osnake --once`, click the second launcher row
# (ochat-gui) via QMP input-send-event so the running app is SIGSTOPped,
# then --once ends the session after the first APP_RETURN. Asserts
# INPUT_FOCUS 1, both APP_STARTED, APP_SUSPEND osnake, APP_RETURN and
# DESK_EXIT 0. The alt-tab chord and key forwarding are covered by the
# host tests (QEMU headless cannot inject virtio keys).
echo "[*] M3 scenario: input focus + multi-app SIGSTOP/SIGCONT in QEMU..."
M3LOG="${LOG%.log}-m3.log"
: > "$M3LOG"
python3 -I scripts/qemu-desk-m3-drive.py \
    --bios .build/onyx-boot.bin \
    --disk "${DISK:-.build/onyx-boot-disk.img}" \
    --log "$M3LOG" \
    --timeout "${SMOKE_TOTAL:-240}" || {
    echo "[-] M3 scenario FAIL"
    log_tail "$M3LOG" 40
    exit 1
}
echo "[+] PASS: M3 scenario (input focus, multi-app, SIGSTOP/SIGCONT)"
