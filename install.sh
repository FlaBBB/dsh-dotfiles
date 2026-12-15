#!/usr/bin/env bash
# dsh-dotfiles installer — write this repository's profile compositions into a
# DeepSeek Harness home, link the local plugins, and seed the environment file.
#
#   ./install.sh                    # every profile in this repository
#   ./install.sh --profile desktop
#   ./install.sh --dry-run          # print every action, change nothing
#   ./install.sh --with-deps        # also run `dsh plugin --profile <p> install`
#   ./install.sh --dev-plugins      # link $DEV_DIR checkouts instead of the pinned submodules
#   ./install.sh --latest-plugins   # move each submodule to its branch tip before linking
#
# The repository is the source of truth: a file it manages is backed up to
# <name>.bak-<timestamp> before it is replaced. Restart dsh afterwards.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DSH_HOME="${DSH_HOME:-$HOME/.dsh}"
DEV_DIR="${DEV_DIR:-$HOME/dev}"
DSH_RESOURCES="${DSH_RESOURCES:-/usr/lib/DSH Tauri/resources}"
SELECTED=""
DRY_RUN=0
WITH_DEPS=0
MANIFEST=1
OFFLINE=0
DEV_PREF=0
LATEST=0

usage() { sed -n '2,15p' "$0"; }
die() { printf 'install.sh: %s\n' "$*" >&2; exit 1; }

while [ $# -gt 0 ]; do
  case "$1" in
    --profile)      [ $# -ge 2 ] || die "--profile needs a name"; SELECTED="$2"; shift 2 ;;
    --profile=*)    SELECTED="${1#*=}"; shift ;;
    --dsh-home)     [ $# -ge 2 ] || die "--dsh-home needs a path"; DSH_HOME="$2"; shift 2 ;;
    --dev-dir)      [ $# -ge 2 ] || die "--dev-dir needs a path"; DEV_DIR="$2"; shift 2 ;;
    --dry-run)      DRY_RUN=1; shift ;;
    --with-deps)    WITH_DEPS=1; shift ;;
    --no-manifest)  MANIFEST=0; shift ;;
    --offline)      OFFLINE=1; shift ;;
    --dev-plugins)  DEV_PREF=1; shift ;;
    --latest-plugins) LATEST=1; shift ;;
    -h|--help)      usage; exit 0 ;;
    *)              die "unknown argument $1" ;;
  esac
done

[ -d "$ROOT/profiles" ] || die "no profiles/ next to this script"

AVAILABLE="$(find "$ROOT/profiles" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort | tr '\n' ' ')"
[ -n "$SELECTED" ] || SELECTED="$AVAILABLE"

STAMP="$(date +%Y%m%d-%H%M%S)"

# Run a command, or describe it under --dry-run.
act() {
  if [ "$DRY_RUN" = 1 ]; then printf 'would  %s\n' "$*"; else "$@"; fi
}

# Back up a file that is about to be replaced.
backup() {
  [ -f "$1" ] || return 0
  act cp -a "$1" "$1.bak-$STAMP"
  printf 'backup %s\n' "${1#"$DSH_HOME"/}"
}

# Write stdin to a destination, honouring --dry-run.
put() {
  mkdir -p "$(dirname "$1")"
  if [ "$DRY_RUN" = 1 ]; then
    printf 'would  write %s\n' "${1#"$DSH_HOME"/}"
    cat >/dev/null
  else
    cat > "$1"
    printf 'write  %s\n' "${1#"$DSH_HOME"/}"
  fi
}

# A profile with its own node_modules resolves plugins there; one without falls
# back to the shared profiles/node_modules (that is how a fresh "headless" is
# composed).
modroot() {
  if [ -d "$1/node_modules" ]; then printf '%s\n' "$1/node_modules"
  else printf '%s\n' "$DSH_HOME/profiles/node_modules"; fi
}

# The module name a plugin resolves under: its package name, not its directory
# name — the loader row's `name:` has to match what node resolves.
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

# Each `# <repo> <url>` entry in plugins/manifest.txt resolves to a checkout.
#
# Order: the pinned copy in this repository (plugins/<repo>, normally a git
# submodule) — that is the version this dotfiles repo ships — then a
# side-by-side checkout in $DEV_DIR when --dev-plugins asks for it, then a
# shallow clone. An uninitialized submodule leaves an empty directory, which is
# initialized instead of cloned over.
resolve_plugins() {
  local manifest="$ROOT/plugins/manifest.txt" name url target inrepo pinned moved
  [ -f "$manifest" ] || return 0
  while read -r name url _; do
    case "$name" in ''|'#'*) continue ;; esac
    inrepo="$ROOT/plugins/$name"
    target=""
    # Track the plugin repository's own branch tip (`branch` in .gitmodules)
    # instead of the pinned commit, and say when the pin moved so it can be
    # committed.
    if [ "$LATEST" = 1 ] && [ -e "$ROOT/.git" ] && [ -d "$inrepo" ]; then
      pinned="$(git -C "$ROOT" ls-files -s "plugins/$name" 2>/dev/null | awk '{print $2}')"
      act git -C "$ROOT" submodule update --remote --init --depth 1 "plugins/$name" >&2
      if [ "$DRY_RUN" = 0 ]; then
        moved="$(git -C "$inrepo" rev-parse HEAD 2>/dev/null)"
        if [ -n "$moved" ] && [ "$moved" != "$pinned" ]; then
          printf 'note   pin plugins/%s %s -> %s (commit it)\n' \
            "$name" "${pinned:0:7}" "${moved:0:7}" >&2
        fi
      fi
    fi
    if [ "$DEV_PREF" = 1 ] && [ -d "$DEV_DIR/$name" ]; then
      target="$DEV_DIR/$name"
    elif [ -d "$inrepo" ] && [ -n "$(ls -A "$inrepo" 2>/dev/null)" ]; then
      target="$inrepo"
    elif [ -d "$DEV_DIR/$name" ]; then
      target="$DEV_DIR/$name"
    else
      target="$inrepo"
      if [ -d "$target" ] && [ -z "$(ls -A "$target" 2>/dev/null)" ] && [ -e "$ROOT/.git" ]; then
        act git -C "$ROOT" submodule update --init --depth 1 "plugins/$name" >&2
        [ -n "$(ls -A "$target" 2>/dev/null)" ] && { printf '%s\n' "$target"; continue; }
      fi
      if [ "$OFFLINE" = 1 ]; then
        printf 'skip   %s (no checkout, --offline)\n' "$name" >&2
        continue
      fi
      act git clone --quiet --depth 1 "$url" "$target" >&2
    fi
    printf '%s\n' "$target"
  done < "$manifest"
}

# Harness packages a plugin checkout imports at runtime, read from its own
# source. Node resolves an import from the importing file's realpath, so a
# checkout linked into a profile still cannot see the profile's node_modules;
# these are the packages it needs linked beside it.
plugin_deps() {
  grep -rhoE "from '@deepseek-ai/[a-z0-9-]+'" "$1/index.js" "$1/src" 2>/dev/null |
    sed -E "s|from '@deepseek-ai/([a-z0-9-]+)'|\1|" | sort -u
}

# Core patch + every optional fragment whose `# requires:` package is present.
compose_patch() {
  cat "$1/cordis.patch.yml"
  local extra req
  for extra in "$1"/optional/*.patch.yml; do
    [ -f "$extra" ] || continue
    req="$(sed -n 's/^# requires:[[:space:]]*//p' "$extra" | head -1)"
    if [ -n "$req" ] && [ ! -e "$2/$req" ]; then
      printf '\n# skipped optional/%s: %s is not installed in the module root\n' "$(basename "$extra")" "$req"
      continue
    fi
    printf '\n'
    cat "$extra"
  done
}

# Rewrite the machine-specific `link:` roots in a manifest.
render_manifest() {
  jq --arg dev "$DEV_DIR" --arg res "$DSH_RESOURCES" '
    .dependencies |= with_entries(
      if (.value | startswith("link:"))
      then .value = (
        .value
        | sub("^link:/home/FlaB/dev/"; "link:" + $dev + "/")
        | sub("^link:/usr/lib/DSH Tauri/resources/"; "link:" + $res + "/")
      )
      else . end
    )' "$1"
}

# Resolved once: resolution may clone, and both the manifest declaration and the
# module-root link need the same answer.
PLUGIN_DIRS="$(resolve_plugins)"
[ -n "$PLUGIN_DIRS" ] || printf 'warn  no plugin checkouts resolved\n'

# ── Profiles ─────────────────────────────────────────────────────────────────
for profile in $SELECTED; do
  src="$ROOT/profiles/$profile"
  [ -d "$src" ] || die "no such profile in this repository: $profile (have: $AVAILABLE)"
  dst="$DSH_HOME/profiles/$profile"
  act mkdir -p "$dst"
  modules="$(modroot "$dst")"
  act mkdir -p "$modules"

  printf '\n== profile %s\n' "$profile"

  # The entry list is the user's; create it only when it is absent.
  if [ ! -f "$dst/cordis.yml" ]; then
    act cp "$src/cordis.yml" "$dst/cordis.yml"
    [ "$DRY_RUN" = 1 ] || printf 'write  %s\n' "${dst#"$DSH_HOME"/}/cordis.yml"
  fi

  backup "$dst/cordis.patch.yml"
  compose_patch "$src" "$modules" | put "$dst/cordis.patch.yml"

  if [ "$MANIFEST" = 1 ] && [ -f "$src/package.json" ]; then
    if command -v jq >/dev/null 2>&1; then
      backup "$dst/package.json"
      tmp="$(mktemp)"
      render_manifest "$src/package.json" > "$tmp"

      # Declare every resolved plugin. The desktop application's patch-entry
      # preflight refuses an inserted row whose package is not a dependency of
      # the profile: PATCH_LAYER_ENTRY_UNRESOLVED with "declared": false. A
      # symlink in node_modules alone is not enough.
      while IFS= read -r plugin; do
        [ -n "$plugin" ] || continue
        pkg="$(package_name "$plugin")"
        jq --arg name "$pkg" --arg spec "link:$plugin" \
          '.dependencies = ((.dependencies // {}) + {($name): $spec})' "$tmp" > "$tmp.dep"
        mv "$tmp.dep" "$tmp"
        printf 'declare %s -> link:%s\n' "$pkg" "$plugin"
      done <<< "$PLUGIN_DIRS"

      dropped=()
      while IFS=$'\t' read -r key target; do
        [ -n "$key" ] || continue
        [ -e "$target" ] || dropped+=("$key")
      done < <(jq -r '.dependencies | to_entries[] | select(.value|startswith("link:"))
                       | [.key, (.value|sub("^link:";""))] | @tsv' "$tmp")

      if [ ${#dropped[@]} -gt 0 ]; then
        for key in "${dropped[@]}"; do printf 'drop   %s (link target missing)\n' "$key"; done
        drop_json="$(printf '%s\n' "${dropped[@]}" | jq -R . | jq -s .)"
        jq --argjson drop "$drop_json" '
          .dependencies |= with_entries(select(.key as $k | $drop | index($k) | not))
        ' "$tmp" > "$tmp.next"
        mv "$tmp.next" "$tmp"
      fi

      if [ "$DRY_RUN" = 1 ]; then
        printf 'would  write %s\n' "${dst#"$DSH_HOME"/}/package.json"
      else
        cp "$tmp" "$dst/package.json"
        printf 'write  %s\n' "${dst#"$DSH_HOME"/}/package.json"
      fi
      rm -f "$tmp"
    else
      printf 'skip   package.json (jq is not installed)\n'
    fi
  fi

  while IFS= read -r plugin; do
    [ -n "$plugin" ] && [ -d "$plugin" ] || continue
    name="$(package_name "$plugin")"
    act ln -sfn "$plugin" "$modules/$name"
    printf 'link   %s -> %s\n' "$name" "$plugin"

    # One checkout serves every profile it is linked into, so a dependency may
    # only be installed in another profile's tree (a stale shared root, for
    # example): resolve the first root that actually provides it.
    while IFS= read -r dep; do
      [ -n "$dep" ] || continue
      found=""
      for root in "$modules" "$DSH_HOME"/profiles/*/node_modules; do
        if [ -d "$root/@deepseek-ai/$dep" ]; then found="$root/@deepseek-ai/$dep"; break; fi
      done
      if [ -n "$found" ]; then
        act mkdir -p "$plugin/node_modules/@deepseek-ai"
        act ln -sfn "$found" "$plugin/node_modules/@deepseek-ai/$dep"
        printf 'deps   %s -> %s\n' "$name" "${found#"$DSH_HOME"/}"
      else
        printf 'warn   %s imports @deepseek-ai/%s, installed in no profile\n' "$name" "$dep" >&2
      fi
    done < <(plugin_deps "$plugin")
  done <<< "$PLUGIN_DIRS"

  if [ "$WITH_DEPS" = 1 ]; then
    command -v dsh >/dev/null 2>&1 || die "--with-deps needs dsh on PATH"
    act dsh plugin --profile "$profile" install
  fi
done

# ── Skills ───────────────────────────────────────────────────────────────────
act mkdir -p "$DSH_HOME/skills"
for skill in "$ROOT"/skills/*/; do
  [ -d "$skill" ] || continue
  name="$(basename "$skill")"
  if [ -e "$DSH_HOME/skills/$name" ]; then
    printf 'skip   skill %s (already installed)\n' "$name"
  else
    act cp -a "${skill%/}" "$DSH_HOME/skills/"
    printf 'skill  %s\n' "$name"
  fi
done

# ── Environment ──────────────────────────────────────────────────────────────
if [ -f "$DSH_HOME/.env" ]; then
  printf 'env    %s/.env left untouched\n' "$DSH_HOME"
else
  act cp "$ROOT/env.example" "$DSH_HOME/.env"
  [ "$DRY_RUN" = 1 ] || chmod 600 "$DSH_HOME/.env"
  printf 'env    seeded %s/.env — fill in the values\n' "$DSH_HOME"
fi

# ── Verify ───────────────────────────────────────────────────────────────────
for profile in $SELECTED; do
  dst="$DSH_HOME/profiles/$profile"
  [ -f "$dst/cordis.patch.yml" ] || continue
  modules="$(modroot "$dst")"
  printf '\n-- verify %s\n' "$profile"
  if command -v python3 >/dev/null 2>&1 && python3 -c 'import yaml' 2>/dev/null; then
    python3 - "$dst/cordis.patch.yml" "$modules" <<'PY'
import json
import os
import sys
import yaml

# Deployment patches may carry `!!js` expressions; accept the tag, ignore it.
yaml.SafeLoader.add_constructor('tag:yaml.org,2002:js', lambda loader, node: None)

path, modules = sys.argv[1], sys.argv[2]
try:
    with open(path, encoding='utf-8') as handle:
        rows = yaml.safe_load(handle)
except Exception as error:
    print(f"invalid YAML in {path}: {error}", file=sys.stderr)
    raise SystemExit(1)

if rows is None:
    rows = []
if not isinstance(rows, list):
    print(f"{path}: expected a top-level array", file=sys.stderr)
    raise SystemExit(1)

names = [
    item.get('name')
    for row in rows if isinstance(row, dict)
    for item in (row.get('insert') or []) if isinstance(item, dict)
]
missing = [name for name in names if name and not os.path.exists(os.path.join(modules, name))]

# The application's patch-entry preflight refuses an inserted row whose package
# is not a dependency of the profile; mirror that rule here.
manifest = os.path.join(os.path.dirname(path), 'package.json')
declared = {}
if os.path.exists(manifest):
    with open(manifest, encoding='utf-8') as handle:
        declared = (json.load(handle) or {}).get('dependencies') or {}
undeclared = [name for name in names if name and name not in declared]

print(f"patch  {len(rows)} rows; inserted plugins: {', '.join(names) or 'none'}")
if missing:
    print(f"warn   not resolvable from {modules}: {', '.join(missing)}", file=sys.stderr)
if undeclared:
    print(f"warn   not declared in profile package.json: {', '.join(undeclared)}", file=sys.stderr)
PY
  else
    printf 'skip   YAML check (python3 with PyYAML not available)\n'
  fi
done

printf '\nRestart dsh to load the composition.\n'
