# KyroOS

A reproducible `archiso` profile for a gaming-focused Arch derivative built on
CachyOS's `x86-64-v3` binary repositories. It is tuned for maximum sustained
wattage, low 1% frametimes and cool thermals on an **AMD Ryzen 5 7535HS
(Zen 3+) + NVIDIA RTX 3050** hybrid laptop, and it steps itself down to run
well on a **4 GB / 4-thread** machine.

- OS id / hostname / unit prefix / install dir: `kyroos`
- Distro name: **KyroOS**
- ISO: `kyroos-YYYY.MM-x86_64.iso`
- Live user: `live` / password `live`, passwordless sudo
- Installer: `archinstall` via the `install-kyroos` launcher
- Desktop: Hyprland + Waybar + foot + fuzzel + mako, no X11, no Electron shell

> **Status: built successfully in GitHub Actions on 2026-12-07 — not yet booted.**
> `kyroos-2026.12-x86_64.iso` (3.8 GiB), SHA-256
> `a9ffe095fc98b30371880e91e902aca360c888c8b317dbe57e99f0c503cf4ada`,
> artifact from
> [run 47902838935](https://github.com/Casualdv/KyroOS-v1/actions/runs/47902838935).
> The machine this was authored on is Windows 11 with WSL disabled, so the build
> runs in CI; booting, idle-RAM numbers, RTD3 and thermals still need real
> hardware or QEMU. See
> [What was actually verified](#what-was-actually-verified).

---

## Build, test, inspect

On any Arch host (or the shipped CI container):

```bash
sudo pacman -S --needed archiso arch-install-scripts squashfs-tools libisoburn \
    dosfstools mtools edk2-ovmf qemu-full git curl rsync openssl gnupg

sudo ./build.sh            # host checks → isolated keyring → package audit → mkarchiso
./test-qemu.sh             # newest ISO under UEFI + KVM, serial log
less ./logs/qemu-boot.log  # firmware + kernel + systemd output
```

Headless (CI / no display):

```bash
./test-qemu.sh --headless
```

`build.sh` refuses to start `mkarchiso` unless **all 167 packages** resolve
against the configured repositories, so a renamed upstream package fails in
seconds with a named list instead of 25 minutes into a build.

GitHub Actions: **Actions → build-iso → Run workflow**. The workflow builds in
`archlinux:latest`, writes `SHA256SUMS`, and uploads `out/*.iso` +
`out/SHA256SUMS` as artifacts.

---

## Layout

```
kyroos/
├── build.sh                     host checks, isolated keyring, pre-flight, mkarchiso
├── test-qemu.sh                 UEFI + KVM boot test with serial capture
├── profile/
│   ├── profiledef.sh            iso identity, bootmodes, kernel cmdline, file modes
│   ├── packages.x86_64          167 packages, audited against live repo DBs
│   ├── pacman.conf              cachyos-v3 → cachyos-core-v3 → cachyos-extra-v3
│   │                            → cachyos → core → extra → multilib
│   ├── efiboot/                 systemd-boot entry
│   ├── syslinux/                BIOS menu (with a nomodeset recovery entry)
│   └── airootfs/
│       ├── etc/                 sysctl, udev, modprobe, systemd, greetd, skel
│       ├── usr/local/bin/       hw-tune, power-profile, thermal, installer, …
│       └── root/customize_airootfs.sh
├── tools/
│   ├── validate-packages.sh     pre-flight resolver (used by build.sh)
│   └── vendor-omarchy.sh        pinned Omarchy asset import with offline fallback
└── .github/workflows/build-iso.yml
```

---

## Hardware tiers (`kyroos-hw-tune`)

The tiering unit runs once per boot and writes `/run/kyroos/hw.env` plus the
Hyprland snippet `/run/kyroos/hw-profile.conf`. `start-hyprland-smart` copies
that snippet into `~/.config/hypr/hw-profile.conf`, which the compositor
sources last.

| Tier | Condition | ZRAM | Compositor at the desktop |
|---|---|---|---|
| `low` | **RAM ≤ 8192 MB OR threads ≤ 4** | `lz4`, 1.5× RAM (≤ 16 GB) | blur, shadows, animations **off**, rounding 2 |
| `balanced` | RAM > 8192 MB **and** 6–8 threads | `lz4`, 1.5× RAM | animations on, lightweight blur (1 pass), rounding 6 |
| `performance` | **RAM ≥ 16384 MB AND threads ≥ 8** | `zstd` if the device is unused (fallback `lz4`), up to 16 GB | full polish: blur 2 passes, shadows, rounding 8 |

The `OR` in the low tier is deliberate. A 6-core/12-thread laptop with 8 GB of
single-channel RAM is memory-bound, not CPU-bound; giving it blur because it has
enough threads is exactly the mistake that makes such machines feel worse than
a 4 GB netbook with a lighter desktop.

**Games are stripped regardless of tier.** `gamemode-hypr-hook` turns off blur,
shadows and animations when a game starts, and on exit re-copies the boot-time
tier profile and reloads Hyprland, so the desktop returns to *this machine's*
budget rather than to a hard-coded default.

Live algorithm switching is honest about its limits: zram-generator has already
created `zram0` when the unit runs, so `hw-tune` retunes the live device
(`swapoff → reset → zstd → swapon`) **only when it holds no swapped pages**. If
anything has been swapped, `lz4` stays for that boot; recompressing memory under
pressure would be the worst possible moment to allocate.

---

## How the performance story works

| Goal | Mechanism | Where |
|---|---|---|
| < 380 MB idle RAM (target) | volatile journald (24 MB cap), ModemManager/avahi/wait-online masked, `foot --server` (one process for all terminals), Waybar instead of a JS shell, no Electron | `journald.conf.d/00-ram.conf`, `customize_airootfs.sh`, `hyprland.conf` |
| No OOM freezes on 4–8 GB | ZRAM at `min(ram×1.5, 16 GB)`, `page-cluster=0`, `swappiness=133` | `zram-generator.conf`, `99-zz-kyroos.conf` |
| Cheap swap on weak cores | `lz4` baseline; only the performance tier upgrades to `zstd` | `zram-generator.conf`, `kyroos-hw-tune` |
| FPS / low latency | `scx_lavd --autopower`, `preempt=full`, `tsc` clocksource, NVMe `ps_max_latency=0` | `/etc/default/scx`, kernel cmdline |
| Direct scanout | `allow_tearing`, `windowrule immediate` for fullscreen, blur off during games | `hyprland.conf`, `gamemode-hypr-hook` |
| Steam doesn't wake the dGPU | `steam -cef-disable-gpu` desktop override (~350 MB VRAM/RAM) | `skel/.local/share/applications/steam.desktop` |
| dGPU sleeps at idle (0 W) | `NVreg_DynamicPowerManagement=0x02` + PCIe `power/control=auto` for `0x10de`, no persistenced | `99-zz-nvidia.conf`, `80-nvidia-pm.rules` |
| Cool CPU on AC, silent on battery | turbo 1/0, EPP, platform_profile driven by a udev → systemd oneshot | `99-zz-ac-performance.rules`, `kyroos-power-profile` |
| Quiet Ryzen laptops | `ryzenadj` sustained envelope, `--tctl-temp=86` (80 in cool mode) | `ryzen-thermal-boost` |
| Fast package management | `paru`, `cachyos-rate-mirrors`, `pkgfile`, `aria2`, `ParallelDownloads=15`, `up`/`install` aliases | `packages.x86_64`, `pacman.conf`, `.bashrc` |

### Why these kernel parameters

```
nvidia_drm.modeset=1 nvidia_drm.fbdev=1
amd_pstate=active intel_pstate=active
preempt=full tsc=reliable clocksource=tsc nowatchdog
nvme_core.default_ps_max_latency_us=0 split_lock_detect=off
```

Each vendor's pstate parameter is ignored by the other vendor; shipping both
means one image is correct on the Ryzen target *and* on Intel low-end hardware.
`preempt=full` is a runtime choice because `linux-cachyos` is
`PREEMPT_DYNAMIC`. `split_lock_detect=off` stops `#AC` traps from 32-bit
Proton/Wine code on modern cores. `nowatchdog` removes the NMI watchdog's idle
power cost.

The serial-console tokens (`console=ttyS0,115200n8 console=tty0`) are appended
by the **boot-entry files**, not by `kernel_params_x86_64`, so the release
command line stays exactly the required set while `test-qemu.sh` can still
capture a boot log. `tty0` is last so systemd's `/dev/console` stays on screen.

---

## What was actually verified

Verified here, against live upstream data downloaded on **2026-12-07**:

| Check | Result |
|---|---|
| Repository layout | `x86_64_v3/{cachyos-v3,cachyos-core-v3,cachyos-extra-v3}` and `x86_64/cachyos` all exist and serve `.db` files |
| Package manifest | **167 / 167** names present in the real `cachyos-*` / `core` / `extra` / `multilib` databases (extracted and matched exactly, not assumed) |
| CI ISO build | **completed** on 2026-12-07: `kyroos-2026.12-x86_64.iso`, 3.8 GiB, SHA-256 `a9ffe095…cf4ada` (artifact uploaded by run 47902838935) |
| Deliberately invalid names in the brief | 4 found and substituted — see below |
| `scx-scheds` integration | ships `etc/default/scx` and `usr/lib/systemd/system/scx.service`; `/etc/default/scx` is the correct interface |
| systemd unit names | `lactd.service`, `greetd.service`, `scx.service` confirmed in their packages |
| Hyprland config format | Hyprland 0.57 still parses `.conf`; the shipped config is self-contained |
| `mkarchiso` kernel discovery | globs `vmlinuz-*` / `initramfs-*.img`, so `linux-cachyos` names work unchanged |
| Microcode strategy | `mkarchiso` only copies external `*-ucode.img` when the initramfs lacks microcode; the `microcode` hook embeds both vendors |
| airootfs overlay order | copied **before** pacstrap; `/etc/passwd` + `/etc/shadow` is the documented live-user path |
| Password hash | real SHA-512 crypt (`$6$…`) generated with `openssl passwd -6` |
| Shell syntax | every shell script and `profiledef.sh` passes `bash -n` |
| Line endings | every file is LF-only |

**Not verified (cannot be, on this host):** the ISO booting, idle-RAM numbers,
ZRAM retune behaviour, RTD3 reaching `D3cold`, frametimes, and any visual
judgement. Treat **< 380 MB idle RAM** as a design target with a measurable
definition:

```bash
free -m | awk '/^Mem:/ {print $3 " MB used"}'
cat /run/kyroos/hw.env
```

The tier boundaries (8 GB / 4 threads; 8 threads + 16 GB) are reasoned from the
compositor's cost model, not measured on each class of machine. They are one
file and one `elif`; adjust `kyroos-hw-tune` after a real 4 GB test.

---

## Deviations from the brief (and why)

These are deliberate. Each is a case where following the text literally would
produce a build that fails or a system that misbehaves.

### 1. `nvidia-open-dkms` → `linux-cachyos-nvidia-open`
DKMS compiles against a *running* kernel. At ISO build time no kernel is
running, so the module is never built and the ISO ships a dead package.
CachyOS publishes the prebuilt open module for this exact kernel; the ISO uses
that. `post-install-native --kernel` builds a native kernel on the installed
system, where DKMS has a kernel to build against.

### 2. `ryzenadj` is not in any binary repository
It is AUR-only. Listing it in `packages.x86_64` aborts `pacstrap`. It is
installed on demand: `post-install-native --undervolt` runs
`paru -S --noconfirm ryzenadj-git` as the invoking user (paru refuses root), and
`ryzen-thermal-boost` exits 0 cleanly when it is absent.

### 3. `calamares` → `archinstall`
The only Calamares packages are `cachyos-calamares-qt6-*`, bound to CachyOS's
own ISO layout, branding, module list and netinstall. Dropped into a foreign
ISO they start and then fail at partitioning. `archinstall` is
upstream-supported and works; it gets a desktop launcher and a Btrfs profile
recommendation (`noatime,compress=zstd:1,ssd,discard=async`).

### 4. `libva-mesa-driver` no longer exists
Mesa absorbed it. Replaced with `libva`, `libva-nvidia-driver` (NVDEC on the
RTX 3050) and the Vulkan drivers, which cover the same decode path.

### 5. Omarchy is vendored as *assets*, not as a compositor config
Omarchy 4.x's `hyprland.lua` begins with
`dofile((os.getenv("OMARCHY_PATH") or "/usr/share/omarchy") .. "/default/hypr/bootstrap.lua")`
and then requires Omarchy's own modules, binaries and ~200 packages that exist
only in Omarchy's repository. Vendoring that config without the runtime yields a
compositor with no configuration.

So `tools/vendor-omarchy.sh` pins a ref and copies Omarchy's **standalone
assets** (foot, btop, tmux, git, themes, icons) into `~/.config`; anything we
already ship (hypr, fuzzel, mako, waybar) is kept as ours and Omarchy's copy is
parked under `~/.config/kyroos/omarchy/` as reference. The session always boots
from KyroOS's self-contained `hyprland.conf`. Offline → cached clone → built-in
templates, in that order; the build never fails over this step.

### 6. Early microcode is embedded, not referenced from boot entries
`mkarchiso` only places `*-ucode.img` in the ISO when the initramfs does *not*
already contain microcode, so a boot entry that hardcodes them can point at a
missing file. The `microcode` hook embeds **both** vendors ahead of everything
else, with no way to misconfigure it. `nomodeset` recovery entries exist in
syslinux.

### 7. `/etc/group` and `/etc/gshadow` are deliberately not shipped
The `filesystem` package owns them and defines the numeric GIDs that udev rules
and packages expect (`video`, `render`, `audio`, `wheel`, …). Hand-writing them
silently orphans those groups. Membership is declared additively in
`/usr/lib/sysusers.d/kyroos-live.conf`. `/etc/passwd` and `/etc/shadow` *are*
shipped, which is the archiso-documented live-user path.

### 8. `thermald` is installed but not enabled at build time
It is Intel-only; enabling it on the Ryzen target produces a failed unit every
boot. `kyroos-hw-tune` starts it only when `/proc/cpuinfo` says GenuineIntel and
stops it otherwise.

### 9. ZRAM algorithm switching happens live, within the boot
See the tier section. The alternative — editing the config and rebooting — does
not help the session the user is in, and the alternative to *that* —
recompressing under pressure — is worse than doing nothing.

### 10. Only `x86-64-v3`, never v4/znver4
The Ryzen 5 7535HS (Zen 3+) has no AVX-512, and neither do most shareable
laptops. A `cachyos-v4` binary would die with `SIGILL` on the majority of the
hardware this ISO is meant to run on. The repository list enforces v3.

### 11. Package-management substitutions
| Brief | Shipped | Reason |
|---|---|---|
| `paru-bin` | `paru` | `paru-bin` is not published in CachyOS repos; `paru` is already the prebuilt Rust binary |
| `cachyos-ananicy-rules-git` | `cachyos-ananicy-rules` | `-git` is AUR-only; the packaged rules are the same data, versioned |
| `proton-cachyos` | `proton-cachyos-slr` | upstream split into `-native`/`-slr`; `-slr` is the Steam Linux Runtime build Steam can launch |
| `proton-ge-custom-bin` | — | not present in any configured repo |
| `irqbalance` | *(omitted)* | `scx_lavd` owns placement; running both fights over affinity |

### 12. `Architecture = x86_64 x86_64_v3`, not `auto`
The first CI run proved this the hard way: stock pacman with `auto` detects
`x86_64` and rejects every `x86_64_v3` package. Because the v3 repositories sit
above `extra`, pacman does not fall through to the compatible `x86_64` copy in
`extra`; it fails the name outright. 112 of 167 packages "did not exist" for
that reason alone. Listing both architectures makes the repository order work
on any Arch build host, not only CachyOS's patched pacman.

### 13. One UEFI bootmode, not two
Current `mkarchiso` refuses to build `uefi.systemd-boot` and `uefi.grub` into the
same image — both claim the same EFI boot path. The profile keeps
`uefi.systemd-boot` (with `bios.syslinux` for legacy firmware) and the unused
GRUB tree was deleted rather than left as dead config.

### 14. The sync origin is the primary mirror
On the first successful pacstrap attempt, `cdn77` advertised `glibc`, `gcc` and
`lib32-gcc-libs` versions it served as 404, and NJU was one package behind on
`hyprutils`. `mirror.cachyos.org` held all four files, so it is now first in
each CachyOS repository, with the other two kept as fallbacks. A mirror that is
fast but incomplete is worse than one that is complete.

---

## Building

### On an Arch host (or Arch container/VM)

```bash
git clone <this repo> kyroos && cd kyroos
chmod +x build.sh test-qemu.sh tools/*.sh
sudo ./build.sh
```

`build.sh` performs, in order:

1. host dependency checks (archiso, pacman, mkarchiso, xorriso, squashfs,
   syslinux, dosfstools/mtools, curl, openssl; qemu/OVMF are checked and
   reported for the boot test);
2. an **isolated** pacman keyring in `.cache/keyring` — Arch keys plus CachyOS
   key `F3B607488DB35A47` — seeded into
   `profile/airootfs/etc/pacman.d/gnupg` with secret keys stripped;
3. Omarchy asset vendoring with offline fallbacks;
4. a full `pacman -Sp` resolution of every package in the manifest;
5. `rm -rf work out` and `mkarchiso -v -w ./work -o ./out ./profile`.

### On Windows

`mkarchiso` needs pacman and the Arch toolchain; it is not portable. Use the
GitHub Action, an Arch VM, or WSL2 with an Arch distro (`wsl --install -d
archlinux`), then run the same commands inside it.

### After installing to disk

`archinstall` writes a standard Arch `pacman.conf` to the target, so the
installed system starts as plain Arch even though the live medium is CachyOS.
Before using `--kernel`, add the CachyOS repositories and keyring on the
installed system (same block as `profile/pacman.conf`), then:

```bash
sudo pacman -S --needed cachyos-keyring cachyos-mirrorlist paru
```

Otherwise `--kernel` will correctly refuse: it needs `paru` and the
`linux-cachyos` PKGBUILD.

```bash
sudo post-install-native --verify            # health dashboard
sudo post-install-native --undervolt -15     # AMD Curve Optimizer, -5..-25
sudo post-install-native --cool-mode         # Tctl 80 °C, silent curve
sudo post-install-native --kernel            # modprobed-db + native -march + thin LTO
```

- `--undervolt` writes `/etc/systemd/system/ryzen-undervolt.service`;
  if `ryzenadj` is missing it installs `ryzenadj-git` as the invoking user.
- `--cool-mode` persists through `/etc/kyroos/thermal-mode` and additionally
  asserts `ryzenadj --tctl-temp=80`.
- `--kernel` records loaded modules with `modprobed-db`, then rebuilds
  `linux-cachyos` with `-march=native`, `RUSTFLAGS=-C target-cpu=native` and
  `_lto_mode=thin`. It never removes the previous kernel.
- `--verify` checks `scx_lavd`, `ntsync`, NVIDIA runtime-D3, `/run/kyroos/hw.env`,
  ZRAM, `paru` and the Vulkan ICDs.

---

## Controls

| Input | Action |
|---|---|
| `Super+Return` | terminal (`footclient`) |
| `Super+Space` | launcher (`fuzzel`) |
| `Super+E` | file manager (`thunar`) |
| `Super+B` | browser (`firefox`) |
| `Super+Q` | close window |
| `Super+Shift+Q` | logout |
| `Super+1…0` | workspace |
| `Print` | screenshot region to clipboard (`grim` + `slurp`) |
| `Super+Shift+R` | reload Hyprland |

Run games with `gamemoderun %command%` in Steam to get the compositor stripping
and the power profile switch.

---

## Troubleshooting

| Symptom | Likely cause | Check |
|---|---|---|
| Build stops at “signature from unknown trust” | CachyOS key not seeded | `pacman-key --gpgdir .cache/keyring/gnupg --list-keys F3B607488DB35A47` |
| Pre-flight lists a package | upstream rename | `pacman -Si <name>` against `profile/pacman.conf`, update the manifest |
| Black screen after bootloader | GPU driver/KMS | boot the `nomodeset` recovery entry; check `logs/qemu-boot.log` |
| No serial log | `console=ttyS0` missing | boot entries append it; confirm `test-qemu.sh -serial file:…` |
| Hyprland starts with stock look | `hw-profile.conf` missing | `cat /run/kyroos/hw.env`, then `ls ~/.config/hypr/hw-profile.conf` |
| `hw-tune` did not run | unit ordering | `systemctl status kyroos-hw-tune`, `journalctl -b -u kyroos-hw-tune` |
| dGPU never sleeps | something holds it open | `cat /sys/bus/pci/devices/*/power/runtime_status`; check for `nvidia-persistenced` |
| `thermald` failed | running on AMD | expected; hw-tune only starts it on Intel |
| DataStore-like “read-only” behaviour | n/a | live sessions are ephemeral by design; install to disk |

---

## Checklist before calling a build good

- [ ] `bash -n` clean on every script (already true in the tree)
- [ ] `./build.sh` completes and prints a `kyroos-YYYY.MM-x86_64.iso`
- [ ] `./test-qemu.sh` reaches a Hyprland desktop
- [ ] `/run/kyroos/hw.env` exists and the tier matches the VM's RAM/threads
- [ ] `free -m` used-RAM at idle is measured and recorded (target < 380 MB)
- [ ] `systemctl --failed` is empty (thermald aside, on AMD)
- [ ] `post-install-native --verify` passes on installed hardware
- [ ] one fullscreen game runs with `gamemoderun %command%` and the compositor effects drop
