#!/usr/bin/env bash
# KyroOS — build-time chroot configuration.
#
# archiso runs this inside the freshly pacstrapped root, after packages are
# installed. It is the only place where 'systemctl enable' can run, because the
# airootfs overlay itself is just files and cannot contain working symlinks
# created on a non-Linux build host.
#
# archiso marks this hook deprecated, but it remains the supported mechanism for
# post-install chroot actions; migrate to an airootfs generator when upstream
# removes it.

set -euo pipefail

msg() { printf '[customize] %s\n' "$*"; }

# ------------------------------------------------------------------ locale
msg "generating locales"
# Re-assert the locale explicitly: if a package installed its own commented-out
# /etc/locale.gen over ours, LANG=en_US.UTF-8 would point at a locale that was
# never built and every app would warn.
sed -i 's/^#[[:space:]]*\(en_US\.UTF-8[[:space:]]\+UTF-8\)/\1/' /etc/locale.gen 2>/dev/null || true
locale-gen || true

# ------------------------------------------------------------------ keyring
# Normally build.sh has already seeded a trustable keyring into the overlay.
# This is the fallback for a build that starts from a clean profile.
if ! pacman-key --list-keys F3B607488DB35A47 >/dev/null 2>&1; then
    msg "CachyOS key not present, initialising keyring"
    pacman-key --init >/dev/null 2>&1 || true
    pacman-key --populate archlinux >/dev/null 2>&1 || true
    pacman-key --recv-keys F3B607488DB35A47 >/dev/null 2>&1 || true
    pacman-key --lsign-key F3B607488DB35A47 >/dev/null 2>&1 || true
fi

# The overlay copy does not preserve modes; gpg requires 0700 on its homedir.
# Private keys were needed by the keyring packages during pacstrap; they must
# not remain in a downloadable ISO.
rm -rf /etc/pacman.d/gnupg/private-keys-v1.d /etc/pacman.d/gnupg/secring.gpg 2>/dev/null || true
chmod -R go-rwx /etc/pacman.d/gnupg 2>/dev/null || true
# sudo/polkit expect 0750 on their drop-in directories.
chmod 750 /etc/sudoers.d 2>/dev/null || true
chmod 750 /etc/polkit-1/rules.d 2>/dev/null || true

# --------------------------------------------------------- service enabling
# enable_unit <unit>: enable only if the unit file actually exists, so a package
# rename upstream degrades to a warning instead of aborting the whole build.
enable_unit() {
    if systemctl list-unit-files "$1" >/dev/null 2>&1 && \
       [[ -n "$(systemctl list-unit-files --no-legend "$1" 2>/dev/null)" ]]; then
        systemctl enable "$1" >/dev/null 2>&1 && msg "enabled $1" || msg "warn: could not enable $1"
    else
        msg "warn: $1 not installed, skipped"
    fi
}

enable_unit greetd.service
enable_unit NetworkManager.service
enable_unit bluetooth.service
enable_unit ananicy-cpp.service
enable_unit scx.service
enable_unit power-profiles-daemon.service
enable_unit switcheroo-control.service
# thermald is Intel-only; enabling it on AMD produces a failed unit every boot.
# kyroos-hw-tune starts it only when the CPU vendor is Intel.
enable_unit lactd.service
enable_unit systemd-oomd.service
enable_unit fstrim.timer
enable_unit pkgfile-update.timer
enable_unit kyroos-hw-tune.service
enable_unit ryzen-thermal-boost.service
# Bring-up diagnostic: writes the real unit state to /dev/ttyS0 20 s after boot
# so the CI harness can assert graphical/greetd without reading the journal.
# Keep it: it costs one short-lived oneshot and makes boot failures diagnosable.
enable_unit kyroos-boot-debug.timer
enable_unit systemd-timesyncd.service

# ------------------------------------------------------------------- masks
# These three are the classic idle-RAM and boot-time offenders on a live image.
# Masking (symlink to /dev/null) is stronger than disable: nothing can pull them
# in as a dependency later.
for unit in ModemManager.service avahi-daemon.service NetworkManager-wait-online.service; do
    if [[ -e "/usr/lib/systemd/system/${unit}" || -e "/etc/systemd/system/${unit}" ]]; then
        systemctl mask "${unit}" >/dev/null 2>&1 && msg "masked ${unit}" || true
    fi
done

# A live ISO must never stop at an interactive first-boot wizard.
systemctl mask systemd-firstboot.service >/dev/null 2>&1 || true

# greetd owns vt 1. A getty on the same VT makes greetd fail to open it and
# leaves the machine at a text login. tty2+ remain available for recovery.
systemctl mask getty@tty1.service >/dev/null 2>&1 || true

# --------------------------------------------------------------- defaults
systemctl set-default graphical.target >/dev/null 2>&1 || true
timedatectl set-timezone UTC >/dev/null 2>&1 || true

# ------------------------------------------------------------- live home
# Belt and braces: the profile ships /home/live, but if a package or a
# display manager created an empty home, seed it from skel and fix ownership.
mkdir -p /home/live
if [[ ! -s /home/live/.config/hypr/hyprland.conf ]]; then
    cp -a /etc/skel/. /home/live/ 2>/dev/null || true
fi
rm -f /home/live/.config/hypr/hyprland.lua 2>/dev/null || true
chown -R 1000:1000 /home/live 2>/dev/null || true
chmod 750 /home/live 2>/dev/null || true
[[ -d /home/live/.config ]] && chmod 755 /home/live/.config 2>/dev/null || true

# Desktop database / font cache: cheap at build time, avoids first-login stalls.
command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database -q 2>/dev/null || true
command -v fc-cache >/dev/null 2>&1 && fc-cache -f >/dev/null 2>&1 || true

# ------------------------------------------------------------------ tidy
# The pacman sync DBs and package cache are useless inside a squashfs and cost
# tens of MB of ISO size.
rm -rf /var/cache/pacman/pkg/* /var/lib/pacman/sync/* 2>/dev/null || true
rm -f /etc/machine-id 2>/dev/null || true
: >/etc/machine-id

msg "done"
