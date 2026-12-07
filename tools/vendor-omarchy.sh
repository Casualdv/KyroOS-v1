#!/usr/bin/env bash
# =============================================================================
# vendor-omarchy.sh — pull Omarchy's desktop config into /etc/skel, safely.
#
# THE PROBLEM THIS SOLVES
#   Omarchy 4.x does not ship a drop-in ~/.config/hypr/hyprland.conf. It ships
#   hyprland.lua, which begins with
#       dofile((os.getenv("OMARCHY_PATH") or "/usr/share/omarchy")
#              .. "/default/hypr/bootstrap.lua")
#   and then requires Omarchy's own modules, binaries and a ~200-package base
#   set (aether, owe, omarchy-*, ...) that only exist in Omarchy's own repo.
#   Copying that tree into an ISO built from CachyOS repos yields a compositor
#   with no configuration — a black screen with a cursor.
#
# THE POLICY
#   * Omarchy's *assets* (foot, btop, tmux, git, chromium, themes, icons) are
#     plain files and are vendored directly.
#   * Anything we already ship a working version of (hypr, foot, fuzzel, mako,
#     waybar) is NOT overwritten: Omarchy's copy lands under
#     ~/.config/kyroos/omarchy/ as reference material.
#   * Offline / GitHub outage: fall back to the cached clone, then to the
#     built-in templates already committed in this profile. Never fail the
#     build over a vendor step.
# =============================================================================

set -uo pipefail

REPO="https://github.com/omacom/omarchy.git"
REF="v4.6.0"
DEST=""
CACHE=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --repo)  REPO="$2"; shift 2 ;;
        --ref)   REF="$2"; shift 2 ;;
        --dest)  DEST="$2"; shift 2 ;;
        --cache) CACHE="$2"; shift 2 ;;
        *) echo "vendor-omarchy: unknown arg $1" >&2; shift ;;
    esac
done

[[ -n "$DEST"  ]] || { echo "vendor-omarchy: --dest required" >&2; exit 2; }
[[ -n "$CACHE" ]] || CACHE="${TMPDIR:-/tmp}/kyroos-omarchy"

log()  { printf '[omarchy] %s\n' "$*"; }
warn() { printf '[omarchy] !! %s\n' "$*" >&2; }

mkdir -p "$CACHE"

# ------------------------------------------------------------------- fetch
fetch_ok=0
if [[ -d "$CACHE/.git" ]]; then
    log "updating cached clone in $CACHE"
    if git -C "$CACHE" fetch --depth 1 origin "$REF" >/dev/null 2>&1 \
       && git -C "$CACHE" checkout -q FETCH_HEAD >/dev/null 2>&1; then
        fetch_ok=1
    fi
fi

if (( fetch_ok == 0 )); then
    log "cloning $REPO at $REF"
    rm -rf "$CACHE.tmp"
    if git clone --depth 1 --branch "$REF" "$REPO" "$CACHE.tmp" >/dev/null 2>&1; then
        rm -rf "$CACHE"
        mv "$CACHE.tmp" "$CACHE"
        fetch_ok=1
    else
        rm -rf "$CACHE.tmp"
    fi
fi

if (( fetch_ok == 0 )); then
    if [[ -d "$CACHE/config" ]]; then
        warn "network fetch failed; using the cached clone (may be an older ref)"
        fetch_ok=1
    else
        warn "network fetch failed and no cache exists"
        warn "keeping the built-in KyroOS fallback configs (this is not an error)"
        exit 0
    fi
fi

SRC="$CACHE/config"
if [[ ! -d "$SRC" ]]; then
    warn "clone has no config/ directory; keeping built-in configs"
    exit 0
fi

# -------------------------------------------------------------------- merge
mkdir -p "$DEST/.config" "$DEST/.config/kyroos/omarchy"

vendored=0
merged=0
for entry in "$SRC"/*; do
    [[ -e "$entry" ]] || continue
    name="$(basename "$entry")"

    if [[ -e "$DEST/.config/$name" ]]; then
        # We ship a tuned version of this — keep ours, keep Omarchy's as reference.
        mkdir -p "$DEST/.config/kyroos/omarchy/$name"
        cp -a "$entry/." "$DEST/.config/kyroos/omarchy/$name/" 2>/dev/null || true
        merged=$((merged + 1))
    else
        cp -a "$entry" "$DEST/.config/" 2>/dev/null || true
        vendored=$((vendored + 1))
    fi
done

# Themes are used by the reference config and are safe to ship as data.
for extra in themes icons applications; do
    if [[ -d "$CACHE/$extra" ]]; then
        mkdir -p "$DEST/.local/share/kyroos/omarchy-$extra"
        cp -a "$CACHE/$extra/." "$DEST/.local/share/kyroos/omarchy-$extra/" 2>/dev/null || true
    fi
done

{
    printf 'source = %s\n' "$REPO"
    printf 'ref = %s\n' "$REF"
    printf 'commit = %s\n' "$(git -C "$CACHE" rev-parse --short HEAD 2>/dev/null || echo unknown)"
    printf 'vendored = %s\n' "$vendored"
    printf 'reference_only = %s\n' "$merged"
} >"$DEST/.config/kyroos/omarchy/VERSION"

printf '[omarchy] vendored %s new config trees, kept %s as reference under ~/.config/kyroos/omarchy/\n' \
    "$vendored" "$merged"
exit 0
