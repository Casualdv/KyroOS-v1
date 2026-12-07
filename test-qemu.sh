#!/usr/bin/env bash
# =============================================================================
# KyroOS — QEMU boot test
#
#   ./test-qemu.sh [--headless] [--tcg] [--iso PATH] [--memory 6G] [--smp 4]
#
# Boots the newest ISO from ./out under UEFI (OVMF) with KVM, and tees the
# firmware + kernel console to ./logs/qemu-boot.log.
#
# WHY UEFI AND A WRITABLE VARS COPY
#   The firmware needs a writable NVRAM to record its boot entry. Using
#   OVMF_CODE.fd read-only and a throwaway copy of OVMF_VARS.fd means the test
#   cannot corrupt your host's EFI variables and every run starts clean.
#
# WHY THE SERIAL LOG MATTERS
#   A black screen tells you nothing. With 'console=ttyS0' first in the kernel
#   command line, the entire boot — firmware, bootloader, initramfs, systemd —
#   is captured to a file you can read after the VM dies.
# =============================================================================

set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
OUT="$ROOT/out"
LOGS="$ROOT/logs"
LOG="$LOGS/qemu-boot.log"

ISO=""
MEMORY="6G"
SMP="4"
HEADLESS=0
FORCE_TCG=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --iso)      ISO="$2"; shift 2 ;;
        --memory|-m) MEMORY="$2"; shift 2 ;;
        --smp)      SMP="$2"; shift 2 ;;
        --headless) HEADLESS=1; shift ;;
        --tcg)      FORCE_TCG=1; shift ;;
        -h|--help)  sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
done

die() { printf '\033[1;31mERR\033[0m %s\n' "$*" >&2; exit 1; }
log() { printf '\033[1;35m::\033[0m %s\n' "$*"; }
warn(){ printf '\033[1;33m!!\033[0m %s\n' "$*"; }

command -v qemu-system-x86_64 >/dev/null 2>&1 || die "qemu-system-x86_64 not found (pacman -S qemu-full)"

# ------------------------------------------------------------------- ISO
if [[ -z "$ISO" ]]; then
    ISO="$(find "$OUT" -maxdepth 1 -name 'kyroos-*.iso' -printf '%T@ %p\n' 2>/dev/null \
           | sort -n | tail -1 | cut -d' ' -f2-)"
fi
[[ -n "$ISO" && -f "$ISO" ]] || die "no kyroos-*.iso in $OUT — run ./build.sh first"
log "ISO: $ISO ($(du -h "$ISO" | cut -f1))"

# ------------------------------------------------------------------ OVMF
find_ovmf() {
    local code vars
    for pair in \
        "/usr/share/edk2/x64/OVMF_CODE.4m.fd:/usr/share/edk2/x64/OVMF_VARS.4m.fd" \
        "/usr/share/edk2/x64/OVMF_CODE.fd:/usr/share/edk2/x64/OVMF_VARS.fd" \
        "/usr/share/edk2-ovmf/x64/OVMF_CODE.fd:/usr/share/edk2-ovmf/x64/OVMF_VARS.fd" \
        "/usr/share/OVMF/OVMF_CODE.fd:/usr/share/OVMF/OVMF_VARS.fd" \
        "/usr/share/ovmf/OVMF_CODE.fd:/usr/share/ovmf/OVMF_VARS.fd"
    do
        code="${pair%%:*}"; vars="${pair##*:}"
        if [[ -f "$code" && -f "$vars" ]]; then
            printf '%s\n%s\n' "$code" "$vars"
            return 0
        fi
    done
    return 1
}

mapfile -t OVMF < <(find_ovmf || true)
if (( ${#OVMF[@]} != 2 )); then
    die "OVMF firmware not found — install edk2-ovmf (Arch: /usr/share/edk2/x64/OVMF_CODE.4m.fd)"
fi
OVMF_CODE="${OVMF[0]}"
OVMF_VARS_SRC="${OVMF[1]}"
log "firmware: $OVMF_CODE"

mkdir -p "$LOGS"
OVMF_VARS="$LOGS/OVMF_VARS_kyroos.fd"
cp -f "$OVMF_VARS_SRC" "$OVMF_VARS"
chmod u+w "$OVMF_VARS"

# ------------------------------------------------------------------- KVM
ACCEL_ARGS=()
if (( FORCE_TCG == 0 )) && [[ -r /dev/kvm && -w /dev/kvm ]]; then
    ACCEL_ARGS=(-enable-kvm -cpu host)
    log "KVM acceleration enabled"
else
    if (( FORCE_TCG == 0 )); then
        warn "/dev/kvm not accessible; falling back to TCG (very slow)"
    fi
    ACCEL_ARGS=(-accel tcg -cpu max)
fi

# --------------------------------------------------------------- display
DISPLAY_ARGS=(-device virtio-vga-gl -display gtk,gl=on)
if (( HEADLESS == 1 )); then
    # virtio-vga-gl needs a GL-capable display backend; for a pure serial run
    # use the plain virtio GPU and no window.
    DISPLAY_ARGS=(-device virtio-gpu-pci -display none)
    log "headless: serial log only"
fi

# ------------------------------------------------------------------ run
: >"$LOG"
log "booting… console output -> $LOG"
log "press Ctrl-A X in the QEMU monitor, or close the window, to stop"

set +e
qemu-system-x86_64 \
    -machine q35 \
    "${ACCEL_ARGS[@]}" \
    -smp "$SMP" \
    -m "$MEMORY" \
    -drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE" \
    -drive if=pflash,format=raw,file="$OVMF_VARS" \
    -drive file="$ISO",media=cdrom,readonly=on \
    -boot order=d \
    "${DISPLAY_ARGS[@]}" \
    -device qemu-xhci \
    -device usb-tablet \
    -netdev user,id=net0 -device virtio-net-pci,netdev=net0 \
    -rtc base=localtime \
    -serial "file:$LOG" \
    -monitor none \
    -no-reboot
rc=$?
set -e

echo
if grep -qiE 'Kernel panic|not syncing|Failed to mount|dracut|archiso.*not found' "$LOG" 2>/dev/null; then
    warn "boot log contains errors:"
    grep -inE 'Kernel panic|not syncing|Failed to mount|archiso.*not found' "$LOG" | tail -20
else
    log "no fatal patterns in $LOG"
fi
log "boot log: $LOG"
exit "$rc"
