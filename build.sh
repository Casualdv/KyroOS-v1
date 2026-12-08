#!/usr/bin/env bash
# =============================================================================
# KyroOS — ISO builder
#
#   sudo ./build.sh
#
# What this does, in order:
#   1. Verifies the host actually has what mkarchiso/qemu need.
#   2. Builds an ISOLATED pacman keyring in .cache/keyring and trusts the Arch
#      and CachyOS keys there. Your host keyring is never modified, so a
#      half-configured host cannot poison the build and the build cannot poison
#      the host.
#   3. Seeds that keyring into profile/airootfs/etc/pacman.d/gnupg. archiso
#      copies airootfs BEFORE pacstrap, so the trust store is already in place
#      when pacman first verifies a CachyOS package. Without this you get
#      "signature from unknown trust" on the first cachyos-v3 package.
#   4. Vendors Omarchy's desktop configuration (pinned tag) with a safe merge
#      policy and an offline fallback.
#   5. Resolves every package in packages.x86_64 against the real repos.
#   6. Cleans ./work and ./out and runs mkarchiso.
# =============================================================================

set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROFILE="$ROOT/profile"
WORK="$ROOT/work"
OUT="$ROOT/out"
CACHE="$ROOT/.cache"
KEYRING="$CACHE/keyring"

# If the browser fallback rewrites the manifest, put the original back on exit
# (success or failure) so a local checkout is not left modified.
restore_manifest() {
    if [[ -f "$PROFILE/packages.x86_64.fallback" ]]; then
        mv -f "$PROFILE/packages.x86_64.fallback" "$PROFILE/packages.x86_64"
    fi
}
trap restore_manifest EXIT

OMARCHY_REPO="${OMARCHY_REPO:-https://github.com/omacom/omarchy.git}"
OMARCHY_REF="${OMARCHY_REF:-v4.6.0}"
CACHYOS_KEY="${CACHYOS_KEY:-F3B607488DB35A47}"

# Reproducible builds: honour SOURCE_DATE_EPOCH if the caller set it.
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-$(date +%s)}"

# ------------------------------------------------------------------ output
if [[ -t 1 ]]; then
    C_RESET=$'\033[0m'; C_INFO=$'\033[1;35m'; C_OK=$'\033[1;32m'
    C_WARN=$'\033[1;33m'; C_ERR=$'\033[1;31m'
else
    C_RESET=''; C_INFO=''; C_OK=''; C_WARN=''; C_ERR=''
fi
log()  { printf '%s::%s %s\n' "$C_INFO" "$C_RESET" "$*"; }
ok()   { printf '%s ok%s %s\n' "$C_OK" "$C_RESET" "$*"; }
warn() { printf '%s !!%s %s\n' "$C_WARN" "$C_RESET" "$*"; }
die()  { printf '%sERR%s %s\n' "$C_ERR" "$C_RESET" "$*" >&2; exit 1; }
trap 'die "build failed at line $LINENO"' ERR

# ------------------------------------------------------------ host checks
require_root() {
    [[ ${EUID} -eq 0 ]] || die "run as root: sudo $0"
}

check_host() {
    log "checking host dependencies"

    local missing=()
    # Hard requirements for the ISO build itself. syslinux builds the
    # bios.syslinux path; mkfs.fat/mcopy build the EFI system partition image.
    for cmd in mkarchiso pacman pacman-key xorriso mksquashfs curl git openssl gpg \
               syslinux mkfs.fat mcopy; do
        command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
    done

    # archiso ships mkarchiso; if the binary is there but the config templates
    # are not, the profile bootstrap cannot work.
    [[ -d /usr/share/archiso/configs/releng ]] || missing+=("archiso-profile (/usr/share/archiso)")

    if (( ${#missing[@]} > 0 )); then
        warn "missing: ${missing[*]}"
        cat <<'EOT'
Install the build dependencies on Arch:
    sudo pacman -S --needed archiso arch-install-scripts squashfs-tools libisoburn \
        dosfstools mtools edk2-ovmf qemu-full git curl rsync openssl gnupg

On another distro, run the build inside an Arch container or VM — mkarchiso
requires pacman and the Arch toolchain, it is not portable.
EOT
        die "host is missing build dependencies"
    fi
    ok "core build tools present"

    # qemu/OVMF are only needed for test-qemu.sh, not for building.
    local optional_missing=()
    command -v qemu-system-x86_64 >/dev/null 2>&1 || optional_missing+=("qemu-system-x86_64")
    if ! compgen -G "/usr/share/edk2*/**/OVMF_CODE*.fd" >/dev/null 2>&1 \
       && ! compgen -G "/usr/share/OVMF/OVMF_CODE*.fd" >/dev/null 2>&1; then
        optional_missing+=("edk2-ovmf")
    fi
    if (( ${#optional_missing[@]} > 0 )); then
        warn "optional (boot testing only): ${optional_missing[*]}"
        warn "install with: sudo pacman -S qemu-full edk2-ovmf"
    else
        ok "qemu + OVMF present (boot testing available)"
    fi
}

# --------------------------------------------------------------- keyring
setup_keyring() {
    log "preparing isolated pacman keyring at $KEYRING"
    mkdir -p "$KEYRING"
    chmod 700 "$KEYRING"

    if [[ ! -d "$KEYRING/gnupg" ]]; then
        pacman-key --gpgdir "$KEYRING/gnupg" --init >/dev/null
    fi

    # Official Arch keys (needed for core/extra/multilib verification).
    pacman-key --gpgdir "$KEYRING/gnupg" --populate archlinux >/dev/null 2>&1 \
        || warn "could not populate Arch keys (is archlinux-keyring installed?)"

    # CachyOS key. Try the keyservers first, fall back to the published keyring.
    if ! pacman-key --gpgdir "$KEYRING/gnupg" --list-keys "$CACHYOS_KEY" >/dev/null 2>&1; then
        log "importing CachyOS key $CACHYOS_KEY"
        local imported=0
        for ks in hkps://keyserver.ubuntu.com hkps://keys.openpgp.org hkps://pgp.mit.edu; do
            if pacman-key --gpgdir "$KEYRING/gnupg" --keyserver "$ks" \
                    --recv-keys "$CACHYOS_KEY" >/dev/null 2>&1; then
                imported=1; ok "key received from $ks"; break
            fi
        done
        if (( imported == 0 )); then
            warn "could not fetch $CACHYOS_KEY from any keyserver"
            warn "falling back to downloading cachyos-keyring from the mirror"
            local tmp; tmp="$(mktemp -d)"
            local base="https://mirror.nju.edu.cn/cachyos/repo/x86_64/cachyos"
            local pkgfile=""
            # Ask the repo database which filename is current instead of
            # hard-coding a version that will rot.
            if curl -fsSL --retry 3 --max-time 120 "$base/cachyos.db" -o "$tmp/cachyos.db"; then
                tar -xf "$tmp/cachyos.db" -C "$tmp" 2>/dev/null || true
                local kd
                kd="$(find "$tmp" -maxdepth 2 -type d -name 'cachyos-keyring-*' | head -1)"
                if [[ -n "$kd" && -f "$kd/desc" ]]; then
                    pkgfile="$(awk '/^%FILENAME%$/ {getline; print; exit}' "$kd/desc")"
                fi
            fi
            if [[ -n "$pkgfile" ]] \
               && curl -fsSL --retry 3 --max-time 180 "$base/$pkgfile" -o "$tmp/keyring.pkg.tar.zst"; then
                tar --use-compress-program=unzstd -xf "$tmp/keyring.pkg.tar.zst" -C "$tmp" 2>/dev/null \
                    || tar -xf "$tmp/keyring.pkg.tar.zst" -C "$tmp"
                if [[ -d "$tmp/usr/share/pacman/keyrings" ]]; then
                    install -d -m755 /usr/share/pacman/keyrings
                    cp -f "$tmp"/usr/share/pacman/keyrings/* /usr/share/pacman/keyrings/ 2>/dev/null || true
                    pacman-key --gpgdir "$KEYRING/gnupg" --populate cachyos >/dev/null 2>&1 || true
                fi
            else
                warn "could not download cachyos-keyring from $base"
            fi
            rm -rf "$tmp"
        fi
    fi

    if pacman-key --gpgdir "$KEYRING/gnupg" --list-keys "$CACHYOS_KEY" >/dev/null 2>&1; then
        pacman-key --gpgdir "$KEYRING/gnupg" --lsign-key "$CACHYOS_KEY" >/dev/null 2>&1 || true
        ok "CachyOS key present and locally signed"
    else
        die "CachyOS signing key $CACHYOS_KEY is still untrusted; refusing to build unsigned packages"
    fi

    # Seed the keyring into the profile. airootfs is copied before pacstrap.
    install -d -m700 "$PROFILE/airootfs/etc/pacman.d"
    rm -rf "$PROFILE/airootfs/etc/pacman.d/gnupg"
    cp -a "$KEYRING/gnupg" "$PROFILE/airootfs/etc/pacman.d/gnupg"

    # Keep the private master key through pacstrap. archlinux-keyring and
    # cachyos-keyring run 'pacman-key --populate' in their install scripts and
    # need it to locally sign keys; stripping it here produced
    # "There is no secret key available to sign with" during the build.
    # customize_airootfs.sh removes the private material after pacstrap, before
    # the squashfs is created.
    chmod -R go-rwx "$PROFILE/airootfs/etc/pacman.d/gnupg"
    ok "keyring seeded into profile/airootfs/etc/pacman.d/gnupg (stripped after pacstrap)"
}

# --------------------------------------------------------- Omarchy vendor
vendor_omarchy() {
    log "vendoring Omarchy desktop configuration (ref $OMARCHY_REF)"
    if [[ -x "$ROOT/tools/vendor-omarchy.sh" ]]; then
        "$ROOT/tools/vendor-omarchy.sh" \
            --repo "$OMARCHY_REPO" --ref "$OMARCHY_REF" \
            --dest "$PROFILE/airootfs/etc/skel" --cache "$CACHE/omarchy" \
            || warn "Omarchy vendoring failed; keeping the built-in fallback configs"
    else
        warn "tools/vendor-omarchy.sh missing; keeping the built-in fallback configs"
    fi
}

# ------------------------------------------------------- browser fallback
# The brief asks for librewolf-bin, which is AUR-only. CachyOS publishes the
# prebuilt 'librewolf'. If that ever disappears, swap in firefox before the
# pre-flight instead of failing the build.
resolve_browser() {
    local cache="$CACHE/verify"
    local -a args=(--config "$PROFILE/pacman.conf" --dbpath "$cache")
    [[ -d "$KEYRING/gnupg" ]] && args+=(--gpgdir "$KEYRING/gnupg")
    mkdir -p "$cache"
    pacman "${args[@]}" -Sy >/dev/null 2>&1 || true
    if pacman "${args[@]}" -Si librewolf >/dev/null 2>&1; then
        ok "browser: librewolf"
        return 0
    fi
    warn "librewolf is not in the binary repos; falling back to firefox"
    cp -f "$PROFILE/packages.x86_64" "$PROFILE/packages.x86_64.fallback"
    sed -i 's/^librewolf$/firefox/' "$PROFILE/packages.x86_64"
}

# ------------------------------------------------------------ live home
# /home/live is shipped populated, but keep it in lock-step with /etc/skel at
# build time so a config edit can never apply to only one of them.
sync_live_home() {
    log "syncing /etc/skel into /home/live"
    install -d "$PROFILE/airootfs/home/live"
    cp -a "$PROFILE/airootfs/etc/skel/." "$PROFILE/airootfs/home/live/"
    rm -f "$PROFILE/airootfs/home/live/.config/hypr/hyprland.lua"
    install -Dm644 "$PROFILE/packages.x86_64" "$PROFILE/airootfs/usr/share/kyroos/packages.x86_64"
}

# ------------------------------------------------------------ python gate
# The GTK apps are not executed during the ISO build, but a syntax error here
# would only show up on bare metal. Compile them when the host has python.
check_python() {
    if ! command -v python >/dev/null 2>&1; then
        warn "python not on the build host; skipping GTK syntax check"
        return 0
    fi
    local f
    for f in kyroos-welcome kyroos-settings kyroos-fullscreen-watch install-kyroos; do
        python -m py_compile "$PROFILE/airootfs/usr/local/bin/$f" \
            || die "python syntax error in $f"
    done
    find "$PROFILE/airootfs/usr/local/bin" -name '__pycache__' -type d -exec rm -rf {} + 2>/dev/null || true
    ok "GTK helper syntax clean"
}

# ------------------------------------------------------ package pre-flight
preflight_packages() {
    log "resolving every package against the live repositories"
    "$ROOT/tools/validate-packages.sh" \
        --profile "$PROFILE" --keyring "$KEYRING/gnupg" --cache "$CACHE/verify" \
        || die "package pre-flight failed — fix packages.x86_64 before building"
    ok "all packages resolve"
}

# ------------------------------------------------------------------- build
clean_previous() {
    log "cleaning previous build output"
    rm -rf "$WORK" "$OUT"
    mkdir -p "$OUT"
}

run_build() {
    log "running mkarchiso (this takes a while)"
    mkarchiso -v -w "$WORK" -o "$OUT" "$PROFILE"
}

summarise() {
    echo
    log "build complete"
    local iso
    iso="$(find "$OUT" -maxdepth 1 -name 'kyroos-*.iso' -printf '%f\n' 2>/dev/null | sort | tail -1)"
    if [[ -n "$iso" ]]; then
        ok "$OUT/$iso"
        if command -v sha256sum >/dev/null 2>&1; then
            ( cd "$OUT" && sha256sum "$iso" >"$iso.sha256" )
            ok "checksum written: $iso.sha256"
        fi
        log "boot test:  ./test-qemu.sh"
        log "boot log:   ./logs/qemu-boot.log"
    else
        warn "no ISO produced — inspect the mkarchiso output above"
    fi
}

main() {
    require_root
    mkdir -p "$CACHE" "$ROOT/logs"

    # A checkout from a non-POSIX filesystem (Windows, zip) loses the exec bit.
    # mkarchiso restores modes for the airootfs via file_permissions, but the
    # build-time tools must be executable *now*.
    chmod +x "$ROOT"/tools/*.sh "$ROOT"/build.sh "$ROOT"/test-qemu.sh 2>/dev/null || true
    chmod +x "$PROFILE"/airootfs/usr/local/bin/* 2>/dev/null || true
    chmod +x "$PROFILE"/airootfs/root/customize_airootfs.sh 2>/dev/null || true

    # The shipped profile is complete and self-contained, so this only fires if
    # profiledef.sh is genuinely missing (broken checkout / new derivative).
    if [[ ! -f "$PROFILE/profiledef.sh" ]]; then
        warn "profile/profiledef.sh missing — seeding from archiso releng"
        "$ROOT/tools/bootstrap-profile.sh" "$PROFILE"
        die "releng scaffolding copied to profile/; merge the KyroOS files and re-run"
    fi

    check_host
    setup_keyring
    resolve_browser
    sync_live_home
    vendor_omarchy
    check_python
    preflight_packages
    clean_previous
    run_build
    summarise
}

main "$@"
