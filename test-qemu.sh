#!/usr/bin/env bash
# =============================================================================
# KyroOS — QEMU/OVMF boot test
#
#   ./test-qemu.sh [--headless] [--tcg] [--iso PATH] [--memory 4G] [--smp 4]
#                  [--vga virtio|std] [--timeout SECONDS] [--check|--no-check]
#
# Boots the newest ./out/kyroos-*.iso under UEFI with a serial log. In
# --headless mode it asserts that the boot actually reached a graphical
# session, instead of only proving that QEMU started:
#
#   * Reached target Graphical Interface
#   * greetd started
#   * a KYROOS_SESSION marker written by start-hyprland-smart
#   * no kernel panic / failed archiso mount
#
# The same script is used by GitHub Actions with --headless --timeout 240.
# =============================================================================

set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
OUT="$ROOT/out"
LOGS="$ROOT/logs"
LOG="$LOGS/qemu-boot.log"

ISO=""
MEMORY="4G"
SMP="4"
VGA="${KYROOS_VGA:-virtio}"
HEADLESS=0
FORCE_TCG=0
TIMEOUT=0
CHECK=-1

while [[ $# -gt 0 ]]; do
    case "$1" in
        --iso)      ISO="$2"; shift 2 ;;
        --memory|-m) MEMORY="$2"; shift 2 ;;
        --smp)      SMP="$2"; shift 2 ;;
        --vga)      VGA="$2"; shift 2 ;;
        --timeout)  TIMEOUT="$2"; shift 2 ;;
        --headless) HEADLESS=1; shift ;;
        --tcg)      FORCE_TCG=1; shift ;;
        --check)    CHECK=1; shift ;;
        --no-check) CHECK=0; shift ;;
        -h|--help)  sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
done

die()  { printf '\033[1;31mERR\033[0m %s\n' "$*" >&2; exit 1; }
log()  { printf '\033[1;35m::\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m ok \033[0m %s\n' "$*"; }

command -v qemu-system-x86_64 >/dev/null 2>&1 || die "qemu-system-x86_64 not found (pacman -S qemu-system-x86)"

if [[ -z "$ISO" ]]; then
    ISO="$(find "$OUT" -maxdepth 1 -name 'kyroos-*.iso' -printf '%T@ %p\n' 2>/dev/null \
           | sort -n | tail -1 | cut -d' ' -f2-)"
fi
[[ -n "$ISO" && -f "$ISO" ]] || die "no kyroos-*.iso in $OUT — run ./build.sh first"
log "ISO: $ISO ($(du -h "$ISO" | cut -f1))"

# ------------------------------------------------------------------ OVMF
find_ovmf() {
    local pair code vars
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
(( ${#OVMF[@]} == 2 )) || die "OVMF firmware not found — install edk2-ovmf"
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
    ACCEL_ARGS=(-accel kvm -cpu host)
    log "KVM acceleration enabled"
else
    if (( FORCE_TCG == 0 )); then
        warn "/dev/kvm not accessible; falling back to TCG (slow)"
    fi
    ACCEL_ARGS=(-accel tcg,thread=multi -cpu max)
fi

# --------------------------------------------------------------- display
# Arch splits QEMU's display devices into optional packages, so a machine with
# only qemu-system-x86 has -vga std but no virtio-vga. Ask QEMU what it has and
# fall back instead of failing the boot test on a missing device.
if [[ "$VGA" == "virtio" ]] && \
   ! qemu-system-x86_64 -device help 2>/dev/null | grep -qi 'name "virtio-vga'; then
    warn "this QEMU build has no virtio-vga; falling back to -vga std"
    VGA="std"
fi
log "display: -vga $VGA"

if (( HEADLESS == 1 )); then
    DISPLAY_ARGS=(-vga "$VGA" -display none)
    [[ "$CHECK" == "-1" ]] && CHECK=1
    log "headless: serial log + boot assertions"
else
    DISPLAY_ARGS=(-vga "$VGA" -display gtk)
    [[ "$CHECK" == "-1" ]] && CHECK=0
fi

# ------------------------------------------------------------------ run
: >"$LOG"
log "booting… console -> $LOG (timeout: ${TIMEOUT:-none}s)"
if (( TIMEOUT > 0 )); then
    log "QEMU will be terminated after ${TIMEOUT}s"
fi

QEMU=(
    qemu-system-x86_64
    -machine q35
    "${ACCEL_ARGS[@]}"
    -smp "$SMP"
    -m "$MEMORY"
    -drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE"
    -drive if=pflash,format=raw,file="$OVMF_VARS"
    -drive file="$ISO",media=cdrom,readonly=on
    -boot order=d
    "${DISPLAY_ARGS[@]}"
    -device qemu-xhci
    -device usb-tablet
    -netdev user,id=net0 -device virtio-net-pci,netdev=net0
    -rtc base=localtime
    -serial "file:$LOG"
    -monitor none
    -no-reboot
)

set +e
if (( TIMEOUT > 0 )) && command -v timeout >/dev/null 2>&1; then
    timeout --foreground "$TIMEOUT" "${QEMU[@]}"
    rc=$?
else
    "${QEMU[@]}"
    rc=$?
fi
set -e

(( rc == 124 )) && warn "QEMU hit the ${TIMEOUT}s timeout; checking the partial log"

# ---------------------------------------------------------------- assert
fatal_pattern='Kernel panic|not syncing|Failed to mount|archiso.*not found'
if grep -qiE "$fatal_pattern" "$LOG"; then
    warn "fatal patterns found in boot log:"
    grep -inE "$fatal_pattern" "$LOG" | tail -20
    exit 1
fi

if (( CHECK == 1 )); then
    fail=0
    if grep -q 'KYROOS_BOOT_REPORT' "$LOG"; then
        ok "boot report received on the serial console"
    else
        warn "no KYROOS_BOOT_REPORT (timer did not run or serial console unavailable)"
        fail=1
    fi
    if grep -qi 'Reached target Graphical Interface' "$LOG" || \
       grep -q '^graphical: active' "$LOG"; then
        ok "reached Graphical Interface"
    else
        warn "boot log never reached Graphical Interface"
        fail=1
    fi
    if grep -qiE 'Started (greetd|Greetd)' "$LOG" || \
       grep -q '^greetd   : active' "$LOG"; then
        ok "greetd running"
    else
        warn "boot log has no greetd startup"
        fail=1
    fi
    if grep -q 'KYROOS_SESSION' "$LOG"; then
        ok "start-hyprland-smart reached the compositor exec"
    else
        warn "no KYROOS_SESSION marker (greetd autologin did not run start-hyprland-smart)"
        fail=1
    fi
    if grep -q 'KYROOS_HYPRLAND_ALIVE' "$LOG"; then
        ok "Hyprland process alive after 3s"
    else
        warn "no KYROOS_HYPRLAND_ALIVE marker (headless GPU may lack EGL; verify on hardware)"
    fi
    if (( fail == 0 )); then
        ok "boot smoke test passed"
    else
        warn "boot log tail:"
        tail -80 "$LOG"
        exit 1
    fi
else
    log "no assertions requested (--check enables them)"
fi

log "boot log: $LOG"
exit 0
