#!/usr/bin/env bash
# run-qemu-gui.sh — launch OnyxOS in QEMU with a real GUI window.
#
# This is the primary script for run+test: same build/boot logic as
# run-qemu.sh, but instead of -nographic it opens a QEMU GUI window
# (GTK display). The UART serial log goes to .build/serial.log by
# default, so the QEMU window is the single interactive console —
# set QEMU_SERIAL=stdio to also stream it to this terminal (then you
# get two surfaces showing the same console, which looks like
# duplicated output).
#
# `-device ramfb` attaches QEMU's fw_cfg-based framebuffer so the
# kernel's ramfb driver (drivers/video/ramfb.rs) has something real to
# paint into — without it, fb::init falls back to invisible pmm RAM
# and the GTK window only shows the QEMU monitor console, not the
# kernel's actual video output.
#
# `-device virtio-keyboard-device` / `-device virtio-tablet-device`
# feed the kernel's virtio-input driver (drivers/virtio_input): without
# them the `virt` machine has no keyboard the guest can see, and typing
# into the QEMU window goes nowhere. Type in the QEMU window, not in
# this terminal (UART input still works when QEMU_SERIAL=stdio).
#
# Two modes (selected via $1 or first positional arg), same as run-qemu.sh:
#
#   default / boot     — Full boot chain: OpenSBI → OnyxBoot → kernel.elf
#                        from a FAT32 disk image.
#   dev                — Dev/test mode: OpenSBI → onyx-kernel.elf via QEMU's
#                        generic -kernel loader. Faster, skips OnyxBoot.
#
# Override defaults via env vars:
#   QEMU_MEM=256M          — RAM size
#   QEMU_DISPLAY=gtk       — QEMU display backend (gtk|sdl|none)
#   QEMU_SERIAL=file       — serial destination: file (default, log in
#                            .build/serial.log) or stdio (also stream to
#                            this terminal; input then works here too)
#   QEMU_EXTRA="..."       — extra qemu args (e.g. -s -S for gdb)
set -euo pipefail

cd "$(dirname "$0")/.."

echo "=== OnyxOS QEMU Launcher (GUI) ==="
echo ""

BUILD_DIR="$(pwd)/.build"
MODE="${1:-boot}"

# Auto-build if no kernel artifact
if [ ! -f "$BUILD_DIR/onyx-kernel.elf" ]; then
    echo "[*] No builds found - running build-all first..."
    bash scripts/build-all.sh
fi

QEMU_MEM="${QEMU_MEM:-256M}"
QEMU_DISPLAY="${QEMU_DISPLAY:-gtk}"
QEMU_SERIAL="${QEMU_SERIAL:-file}"
SERIAL_LOG="$BUILD_DIR/serial.log"
: > "$SERIAL_LOG"

# Input devices for the QEMU window: virtio-input keyboard + tablet
# (mouse). The kernel picks one primary virtio-input device
# (drivers/virtio_input); the tablet doubles as pointer for the GUI.
INPUT_DEVICES=(-device virtio-keyboard-device -device virtio-tablet-device)

run_qemu() {
    case "$QEMU_SERIAL" in
        stdio)
            qemu-system-riscv64 "$@" "${INPUT_DEVICES[@]}" -serial stdio -display "$QEMU_DISPLAY" 2>&1 | tee "$SERIAL_LOG" &
            ;;
        file|log)
            qemu-system-riscv64 "$@" "${INPUT_DEVICES[@]}" -serial "file:$SERIAL_LOG" -display "$QEMU_DISPLAY" &
            ;;
        *)
            echo "[-] QEMU_SERIAL must be 'file' or 'stdio' (got '$QEMU_SERIAL')" >&2
            exit 1
            ;;
    esac
    QEMU_PID=$!
    echo "[*] QEMU running (pid=$QEMU_PID) — GUI window should appear now."
    echo "    Type in the QEMU window (virtio-keyboard); UART serial log: $SERIAL_LOG"
    if [ "$QEMU_SERIAL" = "stdio" ]; then
        echo "    Serial is also mirrored to this terminal — input works in both places."
    fi
    echo "    Press Ctrl+C here to stop, or close the QEMU window."
    wait "$QEMU_PID"
}

case "$MODE" in
    dev|quick)
        KERNEL="$BUILD_DIR/onyx-kernel.elf"
        echo "[*] Mode: dev (skipping OnyxBoot, QEMU loads kernel directly)"
        echo "    Kernel: $KERNEL"
        echo ""
        run_qemu \
            -machine virt \
            -m "$QEMU_MEM" \
            -bios default \
            -kernel "$KERNEL" \
            -device ramfb \
            ${QEMU_EXTRA:-}
        ;;

    boot|full)
        BOOT_BIN="$BUILD_DIR/onyx-boot.bin"
        DISK_IMG="$BUILD_DIR/onyx-boot-disk.img"

        if [ ! -f "$BOOT_BIN" ]; then
            echo "[-] $BOOT_BIN not found — run 'bash scripts/build-all.sh' first."
            exit 1
        fi
        if [ ! -f "$DISK_IMG" ]; then
            # Same script build-all.sh step 5 runs. It needs the artifacts
            # produced by build-all.sh (onyx-kernel.elf, osh.onx, apps.list)
            # plus parted/mkfs.fat/mcopy, so it is the only supported way to
            # produce the disk outside the full pipeline.
            echo "[*] Boot disk not found — creating it now..."
            if ! bash scripts/mk-onyxfs-disk.sh; then
                echo "[-] Failed to create $DISK_IMG." >&2
                echo "    Run 'bash scripts/build-all.sh' (needs parted, dosfstools, mtools)" >&2
                echo "    or use 'bash scripts/run-qemu-gui.sh dev' to skip OnyxBoot." >&2
                exit 1
            fi
        fi

        echo "[*] Mode: full boot chain (OpenSBI is replaced by OnyxBoot as -bios)"
        echo "    BIOS:    $BOOT_BIN"
        echo "    Disk:    $DISK_IMG"
        echo ""
        run_qemu \
            -machine virt \
            -m "$QEMU_MEM" \
            -bios "$BOOT_BIN" \
            -drive file="$DISK_IMG",format=raw,if=none,id=drive0 \
            -device virtio-blk-device,drive=drive0 \
            -device ramfb \
            ${QEMU_EXTRA:-}
        ;;

    *)
        echo "Usage: $0 [dev|boot]"
        echo "  dev   — skip OnyxBoot, load kernel directly (faster, no disk)"
        echo "  boot  — full chain: OnyxBoot reads kernel.elf from FAT32 disk (default)"
        echo ""
        echo "Env vars:"
        echo "  QEMU_MEM=256M       — RAM size"
        echo "  QEMU_DISPLAY=gtk    — QEMU display backend (gtk|sdl|none)"
        echo "  QEMU_SERIAL=file    — serial: file (.build/serial.log, default) or stdio"
        echo "  QEMU_EXTRA=\"...\"   — extra qemu args"
        exit 1
        ;;
esac
