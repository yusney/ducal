#!/usr/bin/env bash
# GNOME Shell helpers for ducal. Source after lib/common.sh.

DUCAL_EXTENSIONS=(
  user-theme@gnome-shell-extensions.gcampax.github.com # custom shell theme (ducal theme)
  blur-my-shell@aunetx                                 # blur behind the dock
  dash-to-dock@micxgx.gmail.com                        # auto-hiding dock
  just-perfection-desktop@just-perfection              # slim top bar
  forge@jmmaranan.com                                  # tiling windows
  space-bar@luchrioh                                   # numbered workspaces in the top bar
)

# Ubuntu defaults that clash with the ducal setup
DUCAL_CONFLICTING_EXTENSIONS=(
  ubuntu-dock@ubuntu.com      # replaced by dash-to-dock
  tiling-assistant@ubuntu.com # clashes with Forge
  ding@rastersoft.com         # desktop icons
  search-light@icedman.github.com # replaced by Ulauncher (Super+Space)
  clipboard-indicator@tudmotu.com # replaced by CopyQ (Super+Shift+V)
)

shell_major_version() { gnome-shell --version | awk '{print $3}' | cut -d. -f1; }

is_extension_installed() { gnome-extensions list 2>/dev/null | grep -qx "$1"; }

# installed_extension_supports UUID VERSION — false when the installed copy lists
# its GNOME Shell versions and VERSION is not one of them (GNOME will not load it)
installed_extension_supports() {
  local uuid=$1 version=$2 dir metadata=""
  for dir in "$HOME/.local/share/gnome-shell/extensions" /usr/share/gnome-shell/extensions; do
    [[ -f $dir/$uuid/metadata.json ]] && metadata=$dir/$uuid/metadata.json && break
  done
  [[ -n $metadata ]] || return 0
  python3 -c '
import json, sys
shells = json.load(open(sys.argv[1])).get("shell-version") or []
sys.exit(0 if not shells or any(str(v).split(".")[0] == sys.argv[2] for v in shells) else 1)
' "$metadata" "$version" 2>/dev/null || [[ $? -ne 1 ]]
}

# install_extension UUID — downloads the build for this GNOME Shell version
# from extensions.gnome.org. New extensions load at the next login.
# Fails with a warning when there is no build: a new GNOME often comes out
# before every extension supports it, and the rest of the desktop still installs.
# The site answers with its newest build even when that build does not list this
# GNOME Shell (GNOME would never load it), so the version list is checked too.
# An installed copy that does not support this GNOME Shell is replaced when a
# newer build does.
install_extension() {
  local uuid=$1 version info path rc=0 tmp
  version=$(shell_major_version)
  if is_extension_installed "$uuid"; then
    installed_extension_supports "$uuid" "$version" && return 0
  fi
  if ! info=$(curl -fsSL "https://extensions.gnome.org/extension-info/?uuid=$uuid&shell_version=$version"); then
    log_warn "$uuid is not available for GNOME Shell $version, skipping it"
    return 1
  fi
  path=$(python3 -c '
import json, sys
info = json.load(sys.stdin)
shells = info.get("shell_version_map")
if shells is not None and sys.argv[1] not in shells:
    sys.exit(3)
print(info["download_url"])
' "$version" <<<"$info") || rc=$?
  if ((rc == 3)); then
    log_warn "$uuid does not support GNOME Shell $version yet, skipping it"
    return 1
  elif ((rc != 0)); then
    log_warn "Unexpected answer from extensions.gnome.org for $uuid, skipping it"
    return 1
  fi
  tmp=$(mktemp -d)
  log_step "Installing extension $uuid"
  curl -fsSL --retry 3 -o "$tmp/ext.zip" "https://extensions.gnome.org$path" || die "Download failed: $uuid"
  gnome-extensions install --force "$tmp/ext.zip"
  rm -rf "$tmp"
}

# remove_custom_keybinding ID — takes a custom keybinding that ducal added out of
# the list and forgets its settings; the user's own shortcuts stay
remove_custom_keybinding() {
  local path="/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/$1/" list
  list=$(gsettings get org.gnome.settings-daemon.plugins.media-keys custom-keybindings)
  if [[ $list == *"'$path'"* ]]; then
    list=$(python3 - "$list" "$path" <<'EOF'
import ast, sys
value, path = sys.argv[1].strip(), sys.argv[2]
if value.startswith("@as "):
    value = value[4:]
print(str([p for p in ast.literal_eval(value) if p != path]))
EOF
    )
    gsettings set org.gnome.settings-daemon.plugins.media-keys custom-keybindings "$list"
  fi
  dconf reset -f "$path"
}

# add_custom_keybinding ID NAME COMMAND BINDING — a GNOME custom shortcut,
# added once and kept next to the user's own custom shortcuts.
add_custom_keybinding() {
  local id=$1 name=$2 command=$3 binding=$4 list path
  path="/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/$id/"
  list=$(gsettings get org.gnome.settings-daemon.plugins.media-keys custom-keybindings)
  list=$(python3 - "$list" "$path" <<'EOF'
import ast, sys
value, path = sys.argv[1].strip(), sys.argv[2]
if value.startswith("@as "):
    value = value[4:]
paths = ast.literal_eval(value) if value else []
if path not in paths:
    paths.append(path)
print(str(paths))
EOF
  )
  gsettings set org.gnome.settings-daemon.plugins.media-keys custom-keybindings "$list"
  dconf write "${path}name" "'$name'"
  dconf write "${path}command" "'$command'"
  dconf write "${path}binding" "'$binding'"
}

# update_extension_lists — enables ducal extensions and disables the conflicting
# ones, keeping every other extension the user has.
update_extension_lists() {
  local enabled disabled result
  enabled=$(gsettings get org.gnome.shell enabled-extensions)
  disabled=$(gsettings get org.gnome.shell disabled-extensions)
  result=$(python3 - "$enabled" "$disabled" "${DUCAL_EXTENSIONS[*]}" "${DUCAL_CONFLICTING_EXTENSIONS[*]}" <<'EOF'
import ast, sys

def parse(value):
    value = value.strip()
    if value.startswith("@as "):
        value = value[4:]
    return ast.literal_eval(value) if value else []

enabled, disabled = parse(sys.argv[1]), parse(sys.argv[2])
ours, conflicting = sys.argv[3].split(), sys.argv[4].split()
enabled = [e for e in enabled if e not in conflicting] + [e for e in ours if e not in enabled]
disabled = [d for d in disabled if d not in ours] + [c for c in conflicting if c not in disabled]
print(str(enabled))
print(str(disabled))
EOF
  )
  gsettings set org.gnome.shell enabled-extensions "$(sed -n 1p <<<"$result")"
  gsettings set org.gnome.shell disabled-extensions "$(sed -n 2p <<<"$result")"
}

# forge_float CLASS — a Forge rule that floats the windows of CLASS, next to the
# user's own rules. A missing, empty or broken rules file is made again from Forge's
# defaults: Forge does not start at all with one it cannot read.
forge_float() {
  local class=$1 dir defaults="" state
  local rules="$HOME/.config/forge/config/windows.json"
  for dir in "$HOME/.local/share/gnome-shell/extensions" /usr/share/gnome-shell/extensions; do
    [[ -f $dir/forge@jmmaranan.com/config/windows.json ]] && defaults=$dir/forge@jmmaranan.com/config/windows.json && break
  done
  [[ -n $defaults ]] || return 0
  state=$(python3 - "$rules" "$defaults" "$class" <<'EOF'
import json, os, sys, time

path, defaults, window_class = sys.argv[1:]
path = os.path.realpath(path)  # a link into the user's dotfiles stays a link

def load(file):
    with open(file) as f:
        data = json.load(f)
    if not isinstance(data, dict) or not isinstance(data.get("overrides"), list):
        raise ValueError("no overrides")
    return data

state = "added"
try:
    data = load(path)
except FileNotFoundError:
    data = load(defaults)
except ValueError:
    data, state = load(defaults), "repaired"
    if os.path.getsize(path):
        os.rename(path, path + time.strftime(".ducal-backup-%Y%m%d-%H%M%S"))
rule = {"wmClass": window_class, "mode": "float"}
if rule in data["overrides"]:
    print("same")
    sys.exit()
data["overrides"].append(rule)
os.makedirs(os.path.dirname(path), exist_ok=True)
# Written whole, then moved into place: never a half-written file
with open(path + ".new", "w") as f:
    json.dump(data, f, indent=4)
os.replace(path + ".new", path)
print(state)
EOF
  ) || { log_warn "Could not add the Forge rule for $class"; return 0; }
  case $state in
    # Any new number makes a running Forge read its rules again
    added) dconf write /org/gnome/shell/extensions/forge/window-overrides-reload-trigger "uint32 $(date +%s)" ;;
    repaired) log_warn "Forge's rules file was empty or broken, so tiling could not start: repaired. Log out and back in." ;;
  esac
}

# forge_apply_theme — the border of the active window in the ACCENT of the loaded
# palette, tiled or floating. Only replaces Forge's own colors and those of the ducal
# themes: a color you chose stays. The other layouts keep theirs, which tell them apart.
forge_apply_theme() {
  local dir ext="" tag changed css="$HOME/.config/forge/stylesheet/forge/stylesheet.css"
  for dir in "$HOME/.local/share/gnome-shell/extensions" /usr/share/gnome-shell/extensions; do
    [[ -f $dir/forge@jmmaranan.com/stylesheet.css ]] && ext=$dir/forge@jmmaranan.com && break
  done
  [[ -n $ext ]] || return 0
  # shellcheck disable=SC2046 # one argument per color
  changed=$(python3 - "$css" "$ext/stylesheet.css" "$ACCENT" \
    $(grep -hoP '\bACCENT=\K#[0-9a-fA-F]{6}' "$DUCAL_ROOT"/themes/*/palette.env) <<'EOF'
import os, re, sys

path, defaults, accent, *themes = sys.argv[1:]
path = os.path.realpath(path)  # a link into the user's dotfiles stays a link
rgb = lambda color: tuple(int(color[i:i + 2], 16) for i in (1, 3, 5))
ours = {(236, 94, 94), (180, 167, 214)} | {rgb(color) for color in themes}

def paint(match):
    if tuple(map(int, match.groups())) not in ours:
        return match[0]
    return "rgba(%d, %d, %d," % rgb(accent)

old = open(path if os.path.exists(path) else defaults).read()
new = re.sub(
    r"\.(tiled|floated|window-tiled-border|window-floated-border|window-tilepreview-tiled)\s*\{[^}]*\}",
    lambda rule: re.sub(r"rgba\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*,", paint, rule[0]),
    old,
)
if new != old:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path + ".new", "w") as f:
        f.write(new)
    os.replace(path + ".new", path)
    print("yes")
EOF
  ) || { log_warn "Could not color the window borders"; return 0; }
  [[ $changed == yes ]] || return 0
  # At its first start Forge replaces this file with its own, unless this says it did
  tag=$(sed -n 's/.*this\.cssTag = \([0-9]*\);.*/\1/p' "$ext/lib/shared/theme.js" 2>/dev/null)
  [[ -z $tag ]] || dconf write /org/gnome/shell/extensions/forge/css-last-update "uint32 $tag"
  # Any new value makes a running Forge read the file again
  dconf write /org/gnome/shell/extensions/forge/css-updated "'$(date +%s%N)'"
}
