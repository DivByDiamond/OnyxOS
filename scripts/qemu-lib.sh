#!/usr/bin/env bash
# qemu-lib.sh — shared helpers for scripts that launch QEMU.
# Not executable: source it from scripts/*.sh:
#   source "$(dirname "$0")/qemu-lib.sh"
# After sourcing, call onyx_cd_root to chdir into the OnyxOS root.

# cd into the OnyxOS root (the parent of the directory holding the caller script).
onyx_cd_root() {
    cd "$(dirname "${BASH_SOURCE[1]}")/.."
}

# Fail unless qemu-system-riscv64 is on PATH.
qemu_require() {
    command -v qemu-system-riscv64 >/dev/null 2>&1 || {
        echo "[-] qemu-system-riscv64 not installed"
        exit 1
    }
}

# Fail unless every file argument exists.
require_files() {
    local f
    for f in "$@"; do
        [ -f "$f" ] || { echo "[-] $f not found"; exit 1; }
    done
}

# Create a fresh serial-log temp file; echoes its path. $1 = name prefix.
new_serial_log() {
    mktemp "/tmp/$1.XXXXXX.log"
}

# Fill the nameref array with the base QEMU args shared by every script.
# QEMU_MEM overrides the default 256M.
qemu_base_args() {
    local -n out=$1
    out=(-machine virt -m "${QEMU_MEM:-256M}" -nographic)
}

# Print the tail of a serial log (default 40 lines).
log_tail() { # $1 = log file, $2 = line count (default 40)
    tail -"${2:-40}" "$1" || true
}
