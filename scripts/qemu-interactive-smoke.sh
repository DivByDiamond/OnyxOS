#!/usr/bin/env bash
# qemu-interactive-smoke.sh — interactive boot smoke test.
#
# Boots the full chain (OnyxBoot -> FAT32 kernel.elf -> OnyxKernel ->
# /bin/init -> login), logs in as root (empty password on first boot),
# runs whoami / echo / ls / uname in the osh shell, then exits.
#
# Verifies:
#   - SMOKE_ECHO_OK appears in serial output
#   - osh prompt is reached
#   - rejects any "illegal instruction" lines
#
# Env:
#   DISK         — disk image override (default .build/onyx-boot-disk.img)
#   SMOKE_TOTAL  — total QEMU timeout in seconds (default 120)
set -u

source "$(dirname "$0")/qemu-lib.sh"
onyx_cd_root

LOG="${LOG:-$(new_serial_log onyx-ismoke)}"
: > "$LOG"
BASE=()
qemu_base_args BASE
{
  sleep 40            # boot to login
  printf 'root\n'
  sleep 6
  printf '\n'         # empty password (first boot)
  sleep 6
  printf 'whoami\n'
  sleep 5
  printf 'echo SMOKE_ECHO_OK\n'
  sleep 5
  printf 'ls /bin\n'
  sleep 6
  printf 'uname\n'
  sleep 5
  printf 'exit\n'
  sleep 8
} | timeout --signal=KILL ${SMOKE_TOTAL:-120} qemu-system-riscv64 \
    "${BASE[@]}" \
    -bios .build/onyx-boot.bin \
    -drive file=${DISK:-.build/onyx-boot-disk.img},format=raw,if=none,id=drive0 \
    -device virtio-blk-device,drive=drive0 > "$LOG" 2>&1
if ! grep -aq "SMOKE_ECHO_OK" "$LOG"; then
    echo "[-] echo FAIL"; exit 1
fi
echo "[+] echo OK"
if ! grep -aqE "osh\\\$" "$LOG"; then
    echo "[-] osh prompt FAIL"; exit 1
fi
echo "[+] osh prompt OK"
illegal=$(grep -ac "illegal instruction" "$LOG" || true)
if [ "$illegal" -ne 0 ]; then
    echo "[-] illegal instructions: $illegal"; exit 1
fi
echo "[+] no illegal instructions"
