#!/usr/bin/env bash
# deploy_local.sh — deploy the opencode HUD mod and/or the opencode-factorio plugin
# from this repo, from local sources, for local testing.
#
#   ./deploy_local.sh                  deploy both
#   ./deploy_local.sh --mod-only       deploy only the Factorio mod
#   ./deploy_local.sh --plugin-only    deploy only the opencode plugin
#   ./deploy_local.sh --remove         undo both
#   ./deploy_local.sh --mods-dir DIR   override the Factorio mods directory
#   ./deploy_local.sh --dry-run        show what would happen, change nothing
#
# The mod is copied into your Factorio mods folder as a folder named `opencode-hud`
# (no version suffix), so Factorio treats it as a dev mod and always loads it.
# The plugin is registered by adding the local src-plugin/ path to the plugins[] array
# in your global opencode config (~/.config/opencode/opencode.json) — the same way
# `opencode plugin add` registers packages; local paths can only go there.
# Restart any running opencode afterwards so it picks the plugin up.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MOD_SRC="$REPO_DIR/src-mod"
BRIDGE_DIR="$REPO_DIR/src-plugin"
MOD_NAME="opencode-hud"

MOD_ONLY=0
PLUGIN_ONLY=0
REMOVE=0
DRY_RUN=0
MODS_DIR="${FACTORIO_MODS_DIR:-}"
MODS_DIR_EXPLICIT=0

usage() { sed -n '2,13p' "$0"; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mod-only)    MOD_ONLY=1 ;;
    --plugin-only) PLUGIN_ONLY=1 ;;
    --remove)      REMOVE=1 ;;
    --dry-run)     DRY_RUN=1 ;;
    --mods-dir)    MODS_DIR="$2"; MODS_DIR_EXPLICIT=1; shift ;;
    -h|--help)     usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
  esac
  shift
done

[[ $MOD_ONLY -eq 1 && $PLUGIN_ONLY -eq 1 ]] && { echo "Pick one of --mod-only / --plugin-only, not both." >&2; exit 1; }
DEPLOY_MOD=1; DEPLOY_PLUGIN=1
[[ $MOD_ONLY -eq 1 ]] && DEPLOY_PLUGIN=0
[[ $PLUGIN_ONLY -eq 1 ]] && DEPLOY_PLUGIN=0 && DEPLOY_MOD=0

run() {
  if [[ $DRY_RUN -eq 1 ]]; then echo "  + $*"; else "$@"; fi
}

find_mods_dir() {
  if [[ -n "$MODS_DIR" ]]; then echo "$MODS_DIR"; return; fi
  case "$(uname -s)" in
    Linux*) echo "$HOME/.factorio/mods" ;;
    Darwin*) echo "$HOME/Library/Application Support/factorio/mods" ;;
    *) echo "" ;;
  esac
}

deploy_mod() {
  local mods_dir dest
  mods_dir="$(find_mods_dir)"
  if [[ -z "$mods_dir" ]]; then
    echo "Cannot determine the Factorio mods directory on this OS." >&2
    echo "Use --mods-dir DIR (Windows: %APPDATA%\\Factorio\\mods)." >&2
    exit 1
  fi
  if [[ ! -d "$mods_dir" ]]; then
    if [[ $MODS_DIR_EXPLICIT -eq 1 ]]; then
      run mkdir -p "$mods_dir"
    else
      echo "Factorio mods directory not found: $mods_dir" >&2
      echo "(Start Factorio once, or pass --mods-dir DIR.)" >&2
      exit 1
    fi
  fi
  dest="$mods_dir/$MOD_NAME"
  echo "Deploying mod: $MOD_SRC -> $dest"
  run rm -rf "$dest"
  run cp -r "$MOD_SRC" "$dest"
  local zips
  zips="$(ls "$mods_dir"/opencode-hud_*.zip 2>/dev/null || true)"
  if [[ -n "$zips" ]]; then
    echo
    echo "  NOTE: a packaged copy of the mod also exists in the mods folder:"
    echo "        $zips"
    echo "        Factorio may load that instead of the dev copy. Move it out of the way."
  fi
}

remove_mod() {
  local mods_dir dest
  mods_dir="$(find_mods_dir)"
  if [[ -z "$mods_dir" ]]; then
    echo "Cannot determine the Factorio mods directory on this OS (use --mods-dir)." >&2
    exit 1
  fi
  dest="$mods_dir/$MOD_NAME"
  echo "Removing mod: $dest"
  if [[ -d "$dest" ]]; then run rm -rf "$dest"; else echo "  (not deployed)"; fi
}

# Global opencode config: ~/.config/opencode/opencode.json(c)
opencode_config_file() {
  local dir="${OPENCODE_CONFIG_DIR:-$HOME/.config/opencode}"
  if [[ -f "$dir/opencode.json" ]]; then echo "$dir/opencode.json"
  elif [[ -f "$dir/opencode.jsonc" ]]; then echo "$dir/opencode.jsonc"
  else echo "$dir/opencode.json"; fi
}

deploy_plugin() {
  local cfg
  cfg="$(opencode_config_file)"
  echo "Deploying plugin: $BRIDGE_DIR"
  echo "  -> plugins[] in $cfg"

  mkdir -p "$(dirname "$cfg")"
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "  + add \"$BRIDGE_DIR\" to plugins[] in $cfg"
    return
  fi
  if [[ -f "$cfg" && "$cfg" == *.jsonc ]]; then
    echo "  $cfg contains comments; add this entry manually:" >&2
    echo "    \"$BRIDGE_DIR\"" >&2
    return
  fi
  node -e '
    const fs = require("fs");
    const file = process.argv[1], target = process.argv[2];
    let cfg = {};
    try { cfg = JSON.parse(fs.readFileSync(file, "utf8")); } catch {}
    const plugins = Array.isArray(cfg.plugins) ? cfg.plugins : [];
    if (!plugins.includes(target)) plugins.push(target);
    cfg.plugins = plugins;
    fs.writeFileSync(file, JSON.stringify(cfg, null, 2) + "\n");
    console.log("  added to plugins[] in " + file);
    if (plugins.includes("opencode-factorio")) {
      console.log("  NOTE: the npm package \"opencode-factorio\" is also in plugins[].");
      console.log("        Both copies load; the one listed first wins the UDP port.");
      console.log("        For testing this local copy, consider removing the npm entry.");
    }
  ' "$cfg" "$BRIDGE_DIR"
}

remove_plugin() {
  local cfg
  cfg="$(opencode_config_file)"
  echo "Removing plugin: $BRIDGE_DIR"
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "  + remove \"$BRIDGE_DIR\" from plugins[] in $cfg"
    return
  fi
  if [[ -f "$cfg" && "$cfg" == *.jsonc ]]; then
    echo "  $cfg contains comments; remove the \"$BRIDGE_DIR\" entry manually." >&2
    return
  fi
  [[ -f "$cfg" ]] || { echo "  (no $cfg)"; return; }
  node -e '
    const fs = require("fs");
    const file = process.argv[1], target = process.argv[2];
    let cfg = {};
    try { cfg = JSON.parse(fs.readFileSync(file, "utf8")); } catch { process.exit(0); }
    if (Array.isArray(cfg.plugins)) {
      cfg.plugins = cfg.plugins.filter((p) => p !== target && !(typeof p === "object" && p !== null && p.package === target));
      fs.writeFileSync(file, JSON.stringify(cfg, null, 2) + "\n");
      console.log("  removed from plugins[] in " + file);
    }
  ' "$cfg" "$BRIDGE_DIR"
}

if [[ $DEPLOY_MOD -eq 1 ]]; then
  if [[ $REMOVE -eq 1 ]]; then remove_mod; else deploy_mod; fi
fi
if [[ $DEPLOY_PLUGIN -eq 1 ]]; then
  if [[ $REMOVE -eq 1 ]]; then remove_plugin; else deploy_plugin; fi
fi

if [[ $REMOVE -eq 0 && $DRY_RUN -eq 0 ]]; then
  echo
  echo "Done. Next steps:"
  [[ $DEPLOY_PLUGIN -eq 1 ]] && echo "  - Restart opencode's background service (it hosts the plugin and holds the bridge port): opencode service restart"
  echo "  - Start Factorio with the launch option: --enable-lua-udp 34321"
  echo "  - In game: Alt+O -> + New session (the setup window ticks off each step)."
fi
