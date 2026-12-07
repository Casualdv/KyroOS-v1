#!/usr/bin/env bash
# =============================================================================
# bootstrap-profile.sh — seed a profile from archiso's releng template.
#
# This project ships a complete, self-contained profile, so build.sh only calls
# this when profile/profiledef.sh is missing (fresh checkout gone wrong, or a
# user starting a new derivative from these scripts).
#
# It copies releng as a whole and then refuses to clobber anything the project
# already provides, because a half-releng, half-KyroOS profile is worse
# than either.
# =============================================================================

set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
RELENG="${RELENG:-/usr/share/archiso/configs/releng}"
DEST="${1:-$ROOT/profile}"

die() { printf 'ERR %s\n' "$*" >&2; exit 1; }

[[ -d "$RELENG" ]] || die "no archiso releng template at $RELENG (pacman -S archiso)"
[[ -e "$DEST/profiledef.sh" ]] && die "$DEST already has a profiledef.sh — refusing to overwrite"

mkdir -p "$DEST"
printf ':: copying releng scaffolding from %s\n' "$RELENG"
cp -a "$RELENG/." "$DEST/"

printf ':: releng copied. You now have a stock Arch ISO profile in %s\n' "$DEST"
printf '   Replace profiledef.sh / packages.x86_64 / pacman.conf with the\n'
printf '   KyroOS versions, or keep this as a starting point.\n'
