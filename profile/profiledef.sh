########################################################################
# KyroOS — archiso profile definition
#
# Only variables consumed by mkarchiso belong here. mkarchiso substitutes
# %ARCHISO_LABEL%, %INSTALL_DIR%, %ARCH%, %KERNEL_PARAMS% and
# %ARCHISO_UUID% in the efiboot/ and syslinux/ trees.
#
# NOTE ON FILE MODES: mkarchiso copies airootfs with mode 644/755 and
# ownership root:root. Anything that must be executable *must* appear in
# file_permissions below, otherwise it lands 0644 and silently fails to run.
########################################################################

iso_name="kyroos"
iso_label="KYROOS_140"
iso_publisher="KyroOS <https://github.com/Casualdv/KyroOS-v1>"
iso_application="KyroOS V1.4.0 Live / Install Medium (x86-64-v3)"
# VX.Y.Z release naming, matching os-release VERSION_ID.
iso_version="1.4.0"

install_dir="kyroos"
arch="x86_64"

# 'iso' is the only buildmode we support. Add 'netboot' if you know you
# want PXE images; it needs mkinitcpio-nfs-utils and a dhcp server.
buildmodes=('iso')

# Two independent boot paths. Recent archiso refuses to build uefi.systemd-boot
# and uefi.grub into the same image (both claim the same EFI boot path), so
# systemd-boot is the UEFI path and syslinux covers legacy BIOS. The GRUB tree
# was removed rather than left as dead configuration.
bootmodes=('bios.syslinux' 'uefi.systemd-boot')

pacman_conf="pacman.conf"

airootfs_image_type="squashfs"
# zstd@15 is ~8-12% larger than xz -9e but decompresses far faster. On the
# 4GB/low-core machines this ISO targets, boot time matters more than
# download bytes, and zstd keeps one CPU core from pinning at 100% for
# 30 seconds while the live root is mounted.
airootfs_image_tool_options=('-comp' 'zstd' '-Xcompression-level' '15' '-b' '1M')

bootstrap_tarball_compression=('zstd' '-c' '-T0' '--auto-threads=logical' '--long' '-19')

# Kernel command line (exact required set — do not reorder or drop tokens).
# Rationale per token:
#   nvidia_drm.modeset/fbdev=1  -> required for Wayland + an early framebuffer.
#   amd_pstate=active           -> amd-pstate EPP driver instead of acpi-cpufreq.
#   intel_pstate=active         -> same for Intel; ignored on AMD (and vice
#                                  versa), so one image boots both correctly.
#   preempt=full                -> low-latency desktop scheduling (linux-cachyos
#                                  is PREEMPT_DYNAMIC, so this is a runtime choice).
#   tsc=reliable clocksource=tsc-> skip slow clocksource probing; the TSC is
#                                  invariant on every CPU this distro supports.
#   nowatchdog                  -> no NMI watchdog, less idle power/heat.
#   nvme_core.default_ps_max_latency_us=0 -> never let NVMe APST add latency.
#   split_lock_detect=off       -> stop #AC traps from 32-bit game code
#                                  (Proton/Wine) on modern cores.
# The serial console tokens live in the boot-entry files, not here: they exist
# only so test-qemu.sh can capture a boot log and must not be baked into the
# release command line.
kernel_params_x86_64="nvidia_drm.modeset=1 nvidia_drm.fbdev=1 amd_pstate=active intel_pstate=active preempt=full tsc=reliable clocksource=tsc nowatchdog nvme_core.default_ps_max_latency_us=0 split_lock_detect=off"

# uid:gid:mode. /etc/shadow must not be world-readable; every helper script
# must be executable or it is dead weight.
file_permissions=(
  ["/etc/shadow"]="0:0:400"
  # sudo refuses world-readable drop-ins; 0440 is the documented maximum.
  ["/etc/sudoers.d/wheel"]="0:0:440"
  ["/etc/sudoers.d/10-live"]="0:0:440"
  ["/root"]="0:0:750"
  # Seeded by build.sh before mkarchiso runs. mkarchiso copies airootfs with
  # 644/755, and gpg refuses to use a homedir that is not 0700, so this entry
  # is load-bearing: without it the in-image keyring is unusable.
  ["/etc/pacman.d/gnupg"]="0:0:700"

  # The live home is pre-populated (not just /etc/skel) so a display manager
  # that creates the home before copying skel cannot leave Hyprland without a
  # config. customize_airootfs.sh re-applies this recursively.
  ["/home/live"]="1000:1000:750"
  ["/home/live/.config"]="1000:1000:755"

  ["/usr/local/bin/kyroos-hw-tune"]="0:0:755"
  ["/usr/local/bin/kyroos-power-profile"]="0:0:755"
  ["/usr/local/bin/kyroos-welcome"]="0:0:755"
  ["/usr/local/bin/kyroos-settings"]="0:0:755"
  ["/usr/local/bin/kyroos-browser"]="0:0:755"
  ["/usr/local/bin/kyroos-btop"]="0:0:755"
  ["/usr/local/bin/kyroos-clipboard"]="0:0:755"
  ["/usr/local/bin/kyroos-doctor"]="0:0:755"
  ["/usr/local/bin/kyroos-archinstall"]="0:0:755"
  ["/usr/local/bin/kyroos-boot-report"]="0:0:755"
  ["/usr/local/bin/kyroos-osd"]="0:0:755"
  ["/usr/local/bin/kyroos-cpu-status"]="0:0:755"
  ["/usr/local/bin/kyroos-dock"]="0:0:755"
  ["/usr/local/bin/kyroos-fullscreen-watch"]="0:0:755"
  ["/usr/local/bin/kyroos-gpumode"]="0:0:755"
  ["/usr/local/bin/kyroos-gpu-mode"]="0:0:755"
  ["/usr/local/bin/kyroos-gpu-status"]="0:0:755"
  ["/usr/local/bin/kyroos-install-express"]="0:0:755"
  ["/usr/local/bin/kyroos-limine-theme"]="0:0:755"
  ["/usr/local/bin/kyroos-night-status"]="0:0:755"
  ["/usr/local/bin/kyroos-night-toggle"]="0:0:755"
  ["/usr/local/bin/kyroos-power-menu"]="0:0:755"
  ["/usr/local/bin/kyroos-scx"]="0:0:755"
  ["/usr/local/bin/kyroos-thermal"]="0:0:755"
  ["/usr/local/bin/kyroos-toggle-launcher"]="0:0:755"
  ["/usr/local/bin/start-hyprland-smart"]="0:0:755"
  ["/usr/local/bin/ryzen-thermal-boost"]="0:0:755"
  ["/usr/local/bin/gamemode-hypr-hook"]="0:0:755"
  ["/usr/local/bin/fast-update"]="0:0:755"
  ["/usr/local/bin/post-install-native"]="0:0:755"
  ["/usr/local/bin/install-kyroos"]="0:0:755"

  ["/root/customize_airootfs.sh"]="0:0:755"
)
