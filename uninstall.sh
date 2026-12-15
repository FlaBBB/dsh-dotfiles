#!/usr/bin/env bash
# Restore the profile files this repository replaced, using the backups
# install.sh wrote. Never deletes .env or installed skills.
#
#   ./uninstall.sh                 # every profile
#   ./uninstall.sh --profile desktop
#   ./uninstall.sh --dry-run
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DSH_HOME="${DSH_HOME:-$HOME/.dsh}"
DEV_DIR="${DEV_DIR:-$HOME/dev}"
SELECTED=""
DRY_RUN=0

usage() { sed -n '2,7p' "$0"; }
die() { printf 'uninstall.sh: %s\n' "$*" >&2; exit 1; }
act() { if [ "$DRY_RUN" = 1 ]; then printf 'would  %s\n' "$*"; else "$@"; fi }

while [ $# -gt 0 ]; do
  case "$1" in
    --profile)   [ $# -ge 2 ] || die "--profile needs a name"; SELECTED="$2"; shift 2 ;;
    --profile=*) SELECTED="${1#*=}"; shift ;;
    --dsh-home)  [ $# -ge 2 ] || die "--dsh-home needs a path"; DSH_HOME="$2"; shift 2 ;;
    --dev-dir)   [ $# -ge 2 ] || die "--dev-dir needs a path"; DEV_DIR="$2"; shift 2 ;;
    --dry-run)   DRY_RUN=1; shift ;;
    -h|--help)   usage; exit 0 ;;
    *)           die "unknown argument $1" ;;
  esac
done

AVAILABLE="$(find "$ROOT/profiles" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort | tr '\n' ' ')"
[ -n "$SELECTED" ] || SELECTED="$AVAILABLE"

# The module name a plugin resolves under (its package name), else its directory.
package_name() {
  local manifest="$1/package.json" name=""
  if [ -f "$manifest" ]; then
    if command -v jq >/dev/null 2>&1; then
      name="$(jq -r '.name // empty' "$manifest")"
    else
      name="$(sed -n 's/^[[:space:]]*"name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$manifest" | head -1)"
    fi
  fi
  if [ -n "$name" ]; then printf '%s\n' "$name"; else basename "$1"; fi
}

# Restore the newest backup of one file, if any.
restore() {
  local dst="$1" latest
  latest="$(ls -t "$dst".bak-* 2>/dev/null | head -1 || true)"
  if [ -z "$latest" ]; then
    printf 'skip   %s (no backup)\n' "${dst#"$DSH_HOME"/}"
    return 0
  fi
  act cp -a "$latest" "$dst"
  printf 'restore %s from %s\n' "${dst#"$DSH_HOME"/}" "$(basename "$latest")"
}

for profile in $SELECTED; do
  dst="$DSH_HOME/profiles/$profile"
  [ -d "$dst" ] || continue
  printf '\n== profile %s\n' "$profile"

  restore "$dst/cordis.patch.yml"
  restore "$dst/package.json"

  modules="$dst/node_modules"
  [ -d "$modules" ] || modules="$DSH_HOME/profiles/node_modules"
  manifest="$ROOT/plugins/manifest.txt"
  if [ -f "$manifest" ]; then
    while read -r repo _url _; do
      case "$repo" in ''|'#'*) continue ;; esac
      # The link may point at the pinned submodule or at a dev checkout, so
      # resolve the package name from whichever exists and also match the
      # symlink's own target directory.
      name="$repo"
      for candidate in "$ROOT/plugins/$repo" "$DEV_DIR/$repo"; do
        [ -f "$candidate/package.json" ] && { name="$(package_name "$candidate")"; break; }
      done
      if [ -L "$modules/$name" ]; then
        act rm -f "$modules/$name"
        printf 'unlink %s\n' "$name"
      fi
      for link in "$modules/$repo"; do
        if [ -L "$link" ] && [ "$repo" != "$name" ]; then
          act rm -f "$link"
          printf 'unlink %s\n' "$repo"
        fi
      done
    done < "$manifest"
  fi
done

printf '\nRestart dsh to unload the composition.\n'
