#!/usr/bin/env bash
# qemu-smoke.sh — headless boot smoke test (full chain).
#
# Boots the complete chain: OnyxBoot (-bios) -> FAT32 (kernel.elf) ->
# OnyxKernel -> /bin/init -> login -> osh shell prompt.
#
# Prerequisites (.build/):
#   onyx-boot.bin          — scripts/build-all.sh
#   onyx-boot-disk.img     — scripts/mk-onyxfs-disk.sh
#
# Env:
#   SMOKE_TIMEOUT  — max seconds to wait for the shell prompt (default 60)
set -euo pipefail

source "$(dirname "$0")/qemu-lib.sh"
onyx_cd_root

BOOT_BIN="${1:-.build/onyx-boot.bin}"
DISK_IMG="${2:-.build/onyx-boot-disk.img}"
SMOKE_TIMEOUT="${SMOKE_TIMEOUT:-60}"
LOG="$(new_serial_log onyx-smoke)"

for f in "$BOOT_BIN" "$DISK_IMG"; do
    if [ ! -f "$f" ]; then
        echo "[-] $f not found — run 'bash scripts/build-all.sh' and 'bash scripts/mk-onyxfs-disk.sh' first"
        exit 1
    fi
done
qemu_require

BASE=()
qemu_base_args BASE

echo "[*] Booting full chain (headless, timeout ${SMOKE_TIMEOUT}s)..."
set +e
timeout --signal=KILL "$SMOKE_TIMEOUT" \
    qemu-system-riscv64 \
        "${BASE[@]}" \
        -bios "$BOOT_BIN" \
        -drive file="$DISK_IMG",format=raw,if=none,id=drive0 \
        -device virtio-blk-device,drive=drive0 \
        </dev/null >"$LOG" 2>&1
set -e

echo "[*] QEMU finished (timeout exit code is expected)"

fail() {
    echo "[-] FAIL: $1"
    echo "--- last 40 lines of serial log ---"
    log_tail "$LOG"
    rm -f "$LOG"
    exit 1
}

grep -q "OnyxKernel v" "$LOG" || fail "no kernel banner in serial output"
echo "[+] kernel banner OK"

grep -q "root mounted on dev" "$LOG" || fail "rootfs did not mount"
echo "[+] rootfs mount OK"

grep -qE "osh\\\$|OnyxOS Login" "$LOG" || fail "did not reach userspace (login/shell)"
echo "[+] userspace OK (init -> login)"

echo "[+] PASS: full boot chain verified"
rm -f "$LOG"
exit 0
