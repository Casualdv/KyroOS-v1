#!/usr/bin/env bash
# =============================================================================
# validate-packages.sh — resolve every package before mkarchiso is allowed to
# run, so a renamed/dropped package fails in 20 seconds instead of 20 minutes.
#
# Usage:
#   tools/validate-packages.sh --profile ./profile --keyring .cache/keyring/gnupg \
#                              --cache .cache/verify
#
# Exit codes: 0 = every package resolved, 1 = at least one did not.
# =============================================================================

set -uo pipefail

PROFILE=""
KEYRING=""
CACHE=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --profile)  PROFILE="$2"; shift 2 ;;
        --keyring)  KEYRING="$2"; shift 2 ;;
        --cache)    CACHE="$2"; shift 2 ;;
        *) echo "validate-packages: unknown arg $1" >&2; shift ;;
    esac
done

[[ -n "$PROFILE" ]] || { echo "validate-packages: --profile required" >&2; exit 2; }
[[ -n "$CACHE"   ]] || CACHE="${TMPDIR:-/tmp}/kyroos-verify"

MANIFEST="$PROFILE/packages.x86_64"
CONF="$PROFILE/pacman.conf"
[[ -f "$MANIFEST" ]] || { echo "validate-packages: no $MANIFEST" >&2; exit 2; }
[[ -f "$CONF"     ]] || { echo "validate-packages: no $CONF" >&2; exit 2; }

command -v pacman >/dev/null 2>&1 || { echo "validate-packages: pacman not found" >&2; exit 2; }

PAC_ARGS=(--config "$CONF" --dbpath "$CACHE" --noconfirm)
if [[ -n "$KEYRING" && -d "$KEYRING" ]]; then
    PAC_ARGS+=(--gpgdir "$KEYRING")
fi

mkdir -p "$CACHE"
: >"$CACHE/errors.log"

printf ':: syncing repository databases into %s\n' "$CACHE"
if ! pacman "${PAC_ARGS[@]}" -Sy >/dev/null 2>"$CACHE/sync.err"; then
    echo "validate-packages: could not sync databases" >&2
    sed 's/^/   /' "$CACHE/sync.err" >&2 || true
    exit 1
fi

total=0
missing=0
declare -a failures=()

while IFS= read -r raw; do
    # strip comments and whitespace
    pkg="${raw%%#*}"
    pkg="$(printf '%s' "$pkg" | tr -d '[:space:]')"
    [[ -z "$pkg" ]] && continue
    total=$((total + 1))

    # -Sp resolves the package and its dependency chain and prints URLs without
    # installing anything. A non-zero exit means pacman could not find it.
    if pacman "${PAC_ARGS[@]}" -Sp --print-format '%n' "$pkg" >/dev/null 2>"$CACHE/last.err"; then
        :
    else
        missing=$((missing + 1))
        failures+=("$pkg")
        # Keep the resolver's own words: "invalid or corrupted package",
        # "target not found", "wrong architecture" all need different fixes.
        printf '%s: %s\n' "$pkg" "$(tr '\n' ' ' <"$CACHE/last.err" 2>/dev/null)" \
            >>"$CACHE/errors.log"
    fi
done <"$MANIFEST"

echo
if (( missing == 0 )); then
    printf '\033[1;32m ok\033[0m  %s packages resolved against the configured repos\n' "$total"
    exit 0
fi

printf '\033[1;31mERR\033[0m  %s of %s packages could not be resolved:\n' "$missing" "$total"
for p in "${failures[@]}"; do
    printf '       - %s\n' "$p"
done
if [[ -s "$CACHE/errors.log" ]]; then
    echo
    echo "Resolver errors:"
    sort -u "$CACHE/errors.log" | sed 's/^/   /' | head -20
fi
if [[ -s "$CACHE/sync.err" ]]; then
    echo
    echo "Database sync errors:"
    sed 's/^/   /' "$CACHE/sync.err" | head -20
fi
cat <<'EOT'

How to fix:
  * The package was renamed: find the new name at https://packages.cachyos.org/
    or https://archlinux.org/packages/ and update profile/packages.x86_64.
  * It is AUR-only: remove it from the ISO manifest and install it on the
    installed system instead (see post-install-native for the precedent).
  * The mirror is stale: retry, or reorder the Server lines in pacman.conf.
EOT
exit 1
