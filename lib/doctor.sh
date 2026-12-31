#!/usr/bin/env bash
# ducal doctor: looks for what is broken in this desktop and says how to fix it. It
# only reads, never changes anything. Source from bin/ducal, after its own helpers.
#
# Problems (✗) are things that do not work. Notices (!) may be on purpose, such as
# an extension you turned off. Parts that ducal did not install are not checked.

# shellcheck source=gnome.sh
source "$DUCAL_ROOT/lib/gnome.sh"
# shellcheck source=webapps.sh
source "$DUCAL_ROOT/lib/webapps.sh"
# shellcheck source=clipboard.sh
source "$DUCAL_ROOT/lib/clipboard.sh"

DOCTOR_TOOLS=(git fish nvim starship btop rg fd gh fzf lazygit yazi claude opencode)
DOCTOR_MIN_FREE_KB=1048576 # 1 GB
KEYBINDINGS=/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings

doctor_problems=0
doctor_notices=0

# doctor_problem WHAT FIX / doctor_notice WHAT FIX — on stdout, in order with the rest
doctor_problem() {
  log_error "$1" 2>&1
  echo "      → $2"
  doctor_problems=$((doctor_problems + 1))
}
doctor_notice() {
  log_warn "$1" 2>&1
  echo "      → $2"
  doctor_notices=$((doctor_notices + 1))
}

# doctor_section FUNCTION OK_MESSAGE — runs a check; OK_MESSAGE when it found nothing
doctor_section() {
  local before=$((doctor_problems + doctor_notices))
  "$1"
  ((before != doctor_problems + doctor_notices)) || log_ok "$2"
}

doctor_module() { echo "$DUCAL_ROOT/install.sh --only $1"; }

# doctor_from_ducal PATH — whether PATH is a link into a copy of ducal
doctor_from_ducal() { [[ -L $1 && ($(readlink "$1") == "$DUCAL_ROOT"/* || $(readlink "$1") == */ducal/*) ]]; }

doctor_has_terminal() { doctor_from_ducal "$HOME/.config/fish/config.fish" || doctor_from_ducal "$HOME/.config/nvim"; }
doctor_has_kitty() { doctor_from_ducal "$HOME/.config/kitty/kitty.conf"; }
doctor_has_desktop() {
  has_gnome || return 1
  [[ -d $HOME/.local/share/gnome-shell/extensions/space-bar@luchrioh ||
    $(gsettings get org.gnome.settings-daemon.plugins.media-keys custom-keybindings) == */ducal-* ]]
}

# ---------------------------------------------------------------- ducal itself

doctor_ducal() {
  local file free theme
  for file in "$DUCAL_ROOT"/migrations/*.sh; do
    [[ -e $file ]] || continue
    grep -qxF -- "$(basename "$file" .sh)" "$MIGRATIONS_FILE" 2>/dev/null && continue
    doctor_problem "Not up to date: $(basename "$file" .sh) has not run" "ducal update"
  done
  theme=$(current_theme)
  if [[ -z $theme || ! -f $THEMES_DIR/$theme/palette.env ]]; then
    doctor_problem "No valid theme is set${theme:+ ($theme does not exist)}" "ducal theme tokyo-night"
  fi
  # Programs that cannot finish writing their settings leave them empty
  free=$(df --output=avail -k "$HOME" 2>/dev/null | tail -1)
  if [[ $free =~ ^\ *[0-9]+$ ]] && ((free < DOCTOR_MIN_FREE_KB)); then
    doctor_problem "The disk is almost full: $((free / 1024)) MB left" "free some space; settings can be lost when it fills up"
  fi
}

# doctor_config PATH FIX — a configuration file that is gone, or a link to nothing.
# Your own file in its place is fine.
doctor_config() {
  [[ -e $1 ]] && return 0
  if [[ -L $1 ]]; then
    doctor_problem "Broken link: ${1/#"$HOME"/\~} points to $(readlink "$1"), which does not exist" "$2"
  else
    doctor_problem "Missing: ${1/#"$HOME"/\~}" "$2"
  fi
}

# ---------------------------------------------------------------- terminal

doctor_tools() {
  local tool missing=()
  for tool in "${DOCTOR_TOOLS[@]}"; do has_cmd "$tool" || missing+=("$tool"); done
  ((${#missing[@]} == 0)) || doctor_problem "Not installed: ${missing[*]}" "$(doctor_module apps)"
}

doctor_terminal_config() {
  local theme file
  theme="ducal theme $(doctor_theme)"
  doctor_config "$HOME/.config/fish/config.fish" "$(doctor_module config)"
  doctor_config "$HOME/.config/nvim" "$(doctor_module config)"
  for file in fish/conf.d/ducal-theme.fish starship.toml lazygit/config.yml; do doctor_config "$HOME/.config/$file" "$theme"; done
}

# doctor_theme — the current theme, or the default when it is not valid
doctor_theme() {
  local theme
  theme=$(current_theme)
  if [[ -n $theme && -f $THEMES_DIR/$theme/palette.env ]]; then echo "$theme"; else echo tokyo-night; fi
}

doctor_kitty() {
  has_cmd kitty || doctor_problem "Not installed: kitty" "$(doctor_module apps)"
  doctor_config "$HOME/.config/kitty/kitty.conf" "$(doctor_module config)"
  doctor_config "$HOME/.config/kitty/current-theme.conf" "ducal theme $(doctor_theme)"
  # grep reads it all: with -q, fc-list could die of a closed pipe and pipefail see it
  if has_cmd fc-list && ! fc-list | grep -i 'JetBrainsMono.*Nerd' >/dev/null; then
    doctor_problem "The JetBrainsMono Nerd Font is missing: icons look like boxes" "$(doctor_module apps)"
  fi
}

# ---------------------------------------------------------------- GNOME

doctor_extension_dir() {
  local dir
  for dir in "$HOME/.local/share/gnome-shell/extensions" /usr/share/gnome-shell/extensions; do
    [[ -d $dir/$1 ]] && echo "$dir/$1" && return 0
  done
  return 1
}

# GNOME turns most extensions off while the screen is locked, and on again after
doctor_screen_locked() {
  [[ $(gdbus call --session --timeout 3 --dest org.gnome.ScreenSaver --object-path /org/gnome/ScreenSaver \
    --method org.gnome.ScreenSaver.GetActive 2>/dev/null) == "(true,)" ]]
}

doctor_extensions() {
  local uuid state enabled locked=0 unchecked=0 again="log out and back in"
  if [[ $(gsettings get org.gnome.shell disable-user-extensions) == true ]]; then
    doctor_problem "GNOME has every extension turned off" "gsettings set org.gnome.shell disable-user-extensions false"
    return 0
  fi
  if ! gnome-extensions list >/dev/null 2>&1; then
    doctor_notice "GNOME Shell does not answer, so its extensions were not checked" "run ducal doctor from the desktop"
    return 0
  fi
  enabled=$(gsettings get org.gnome.shell enabled-extensions)
  ! doctor_screen_locked || locked=1
  for uuid in "${DUCAL_EXTENSIONS[@]}"; do
    state=$(LC_ALL=C gnome-extensions info "$uuid" 2>/dev/null | sed -n 's/^ *State: *//p')
    case $state in
      ACTIVE | ENABLED) ;;
      ERROR) doctor_problem "$uuid failed to start" "$again; if it fails again: $(doctor_module gnome)" ;;
      "OUT OF DATE") doctor_problem "$uuid does not support this GNOME version" "$(doctor_module gnome) looks for a newer one" ;;
      *)
        if ! doctor_extension_dir "$uuid" >/dev/null; then
          doctor_notice "$uuid is not installed (there may be none for this GNOME version)" "$(doctor_module gnome) looks for it again"
        elif [[ $enabled != *"'$uuid'"* ]]; then
          doctor_notice "$uuid is turned off" "gnome-extensions enable $uuid"
        elif ((locked)); then
          unchecked=$((unchecked + 1))
        else
          doctor_problem "$uuid is turned on but has not started" "$again"
        fi
        ;;
    esac
  done
  ((unchecked == 0)) || doctor_notice "The screen is locked, so $unchecked extensions could not be checked" "unlock it and run ducal doctor again"
  for uuid in "${DUCAL_CONFLICTING_EXTENSIONS[@]}"; do
    [[ $enabled == *"'$uuid'"* ]] || continue
    # Kept on purpose when Dash to Dock could not be installed
    [[ $uuid != ubuntu-dock@* ]] || doctor_extension_dir dash-to-dock@micxgx.gmail.com >/dev/null || continue
    doctor_notice "$uuid is on and clashes with ducal" "gnome-extensions disable $uuid"
  done
}

doctor_tiling() {
  local rules="$HOME/.config/forge/config/windows.json" dir on
  dir=$(doctor_extension_dir forge@jmmaranan.com) || return 0
  if [[ -e $rules ]] && ! python3 -c '
import json, sys
sys.exit(not isinstance(json.load(open(sys.argv[1]))["overrides"], list))' "$rules" 2>/dev/null; then
    doctor_problem "Forge's rules file is empty or broken, so tiling cannot start" "$(doctor_module gnome), then log out and back in"
  fi
  on=$(dconf read /org/gnome/shell/extensions/forge/tiling-mode-enabled)
  [[ $on != false ]] || doctor_notice "Tiling is switched off: windows do not arrange themselves" "press Super+W, which switches it on and off"
}

# doctor_shortcut ID KEYS WHAT
doctor_shortcut() {
  local list command
  list=$(gsettings get org.gnome.settings-daemon.plugins.media-keys custom-keybindings)
  command=$(dconf read "$KEYBINDINGS/$1/command")
  if [[ $list != *"'$KEYBINDINGS/$1/'"* || -z $command || -z $(dconf read "$KEYBINDINGS/$1/binding") ]]; then
    doctor_notice "No shortcut for $3 ($2)" "$(doctor_module gnome)"
    return 0
  fi
  command=${command//\'/}
  has_cmd "${command%% *}" || doctor_problem "$2 ($3) runs ${command%% *}, which is not installed" "$(doctor_module gnome)"
}

doctor_shortcuts() {
  doctor_shortcut ducal-launcher Super+Space "the launcher"
  doctor_shortcut ducal-clipboard Super+Shift+V "the clipboard history"
  doctor_shortcut ducal-menu Super+Alt+Space "the ducal menu"
}

doctor_services() {
  if has_cmd ulauncher && ! systemctl --user --quiet is-active ulauncher.service; then
    doctor_problem "The launcher is not running" "systemctl --user enable --now ulauncher.service"
  fi
  if has_cmd copyq && ! copyq_running; then
    doctor_problem "The clipboard history is not running" "copyq --start-server"
  fi
}

doctor_look() {
  local name uri file fix
  fix="ducal theme $(doctor_theme)"
  name=$(gsettings get org.gnome.desktop.interface gtk-theme)
  name=${name//\'/}
  if [[ -n $name && ! -d $HOME/.themes/$name && ! -d $HOME/.local/share/themes/$name && ! -d /usr/share/themes/$name ]]; then
    doctor_problem "The app theme $name is not installed" "$(doctor_module assets), then $fix"
  fi
  name=$(gsettings get org.gnome.desktop.interface icon-theme)
  name=${name//\'/}
  if [[ -n $name && ! -d $HOME/.icons/$name && ! -d $HOME/.local/share/icons/$name && ! -d /usr/share/icons/$name ]]; then
    doctor_problem "The icon theme $name is not installed" "$(doctor_module assets), then $fix"
  fi
  [[ -f $SHELL_OVERLAY ]] || doctor_problem "The theme of the top bar is missing" "$fix"
  uri=$(gsettings get org.gnome.desktop.background picture-uri-dark)
  uri=${uri//\'/}
  if [[ $uri == file://* ]]; then
    file=$(python3 -c 'import sys,urllib.parse;print(urllib.parse.unquote(sys.argv[1][7:]))' "$uri")
    [[ -e $file ]] || doctor_problem "The wallpaper does not exist: $file" "$fix"
  fi
}

doctor_webapps() {
  local file name url command icon
  for file in "$WEBAPP_DIR"/ducal-webapp-*.desktop; do
    [[ -e $file ]] || continue
    name=$(sed -n 's/^Name=//p' "$file")
    url=$(sed -n 's/^X-Ducal-URL=//p' "$file")
    command=$(sed -n 's/^Exec=\([^ ]*\).*/\1/p' "$file")
    icon=$(sed -n 's/^Icon=//p' "$file")
    if ! has_cmd "$command"; then
      doctor_problem "The web app $name needs $command, which is not installed" "ducal webapp add \"$name\" $url uses another browser"
    elif [[ ! -f $icon ]]; then
      doctor_problem "The web app $name lost its icon" "ducal webapp add \"$name\" $url"
    fi
  done
}

# doctor_main — true when there are no problems; notices do not count
doctor_main() {
  # Where ducal installs its own commands; a GNOME shortcut may not have it
  export PATH="$HOME/.local/bin:$PATH"
  log_step "ducal"
  doctor_section doctor_ducal "No pending changes, a valid theme and free disk space"
  if doctor_has_terminal; then
    log_step "Terminal"
    doctor_section doctor_tools "Every tool is installed"
    doctor_section doctor_terminal_config "Settings of fish, Neovim, Starship and lazygit"
  fi
  if doctor_has_kitty; then
    log_step "kitty"
    doctor_section doctor_kitty "kitty, its settings and its font"
  fi
  if doctor_has_desktop; then
    log_step "GNOME desktop"
    doctor_section doctor_extensions "Extensions"
    doctor_section doctor_tiling "Tiling windows"
    doctor_section doctor_shortcuts "Shortcuts"
    doctor_section doctor_services "Launcher and clipboard history"
    doctor_section doctor_look "Theme, icons and wallpaper"
    doctor_section doctor_webapps "Web apps"
  fi
  echo
  if ((doctor_problems + doctor_notices == 0)); then
    log_ok "Everything looks fine"
  else
    echo "$doctor_problems to fix, $doctor_notices to look at (maybe you want them that way)"
  fi
  ((doctor_problems == 0))
}
