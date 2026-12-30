#!/usr/bin/env bash
# Module: gnome — extensions, dock, top bar, tiling, launcher and shortcuts.
# Sourced by install.sh (DUCAL_ROOT and lib/common.sh are already loaded).

# shellcheck source=../lib/groups.sh
source "$DUCAL_ROOT/lib/groups.sh"
if ! group_on gnome; then
  log_ok "GNOME desktop not chosen, skipping"
  return 0
fi

# shellcheck source=../lib/gnome.sh
source "$DUCAL_ROOT/lib/gnome.sh"

has_cmd gnome-shell || die "GNOME Shell not found: ducal needs a GNOME desktop"

# Only the extensions that installed get enabled
installed=()
for uuid in "${DUCAL_EXTENSIONS[@]}"; do
  if install_extension "$uuid"; then installed+=("$uuid"); fi
done
DUCAL_EXTENSIONS=("${installed[@]}")
# Without dash-to-dock, keep Ubuntu's dock: it reads the same dock settings
if [[ " ${DUCAL_EXTENSIONS[*]} " != *" dash-to-dock@micxgx.gmail.com "* ]]; then
  kept=()
  for uuid in "${DUCAL_CONFLICTING_EXTENSIONS[@]}"; do
    [[ $uuid == ubuntu-dock@ubuntu.com ]] || kept+=("$uuid")
  done
  DUCAL_CONFLICTING_EXTENSIONS=("${kept[@]}")
fi
log_ok "Extensions installed"

update_extension_lists
for uuid in "${DUCAL_CONFLICTING_EXTENSIONS[@]}"; do
  gnome-extensions disable "$uuid" 2>/dev/null || true
done
log_ok "Extensions enabled (new ones load at your next login)"

# Strip comments: dconf load does not accept them
grep -vE '^\s*#' "$DUCAL_ROOT/config/gnome/settings.ini" | dconf load /
log_ok "Desktop settings applied"

# Super+Space opens Ulauncher, which also searches the web (g, yt, gh): it
# replaces Search Light and the old Super+B search box. Without it, GNOME's own
# app grid takes Super+Space.
# shellcheck source=../lib/apps.sh
source "$DUCAL_ROOT/lib/apps.sh"
# shellcheck source=../lib/launcher.sh
source "$DUCAL_ROOT/lib/launcher.sh"
remove_custom_keybinding ducal-search
app_view=org.gnome.shell.keybindings
if install_ulauncher; then
  if [[ $(gsettings get $app_view toggle-application-view) == *"<Super>space"* ]]; then
    gsettings reset $app_view toggle-application-view
  fi
  add_custom_keybinding ducal-launcher "Launcher" "ulauncher-toggle" "<Super>space"
  log_ok "Super+Space opens Ulauncher (g, yt or gh and a space search the web)"
else
  remove_custom_keybinding ducal-launcher
  gsettings set $app_view toggle-application-view "['<Super>a', '<Super>space']"
  log_ok "Super+Space opens the app grid (Ulauncher could not be installed)"
fi

# Super+Shift+V opens CopyQ next to the mouse pointer: type to filter, Enter
# pastes. It replaces Clipboard Indicator (Super+V is Forge's vertical split).
# shellcheck source=../lib/clipboard.sh
source "$DUCAL_ROOT/lib/clipboard.sh"
if install_copyq; then
  add_custom_keybinding ducal-clipboard "Clipboard history" "copyq showAt" "<Shift><Super>v"
  log_ok "Super+Shift+V opens the clipboard history (CopyQ)"
else
  remove_custom_keybinding ducal-clipboard
  log_warn "No clipboard history: CopyQ could not be installed"
fi

# Super+Alt+Space opens the ducal menu
# shellcheck source=../lib/menu.sh
source "$DUCAL_ROOT/lib/menu.sh"
forge_float "$DUCAL_MENU_CLASS"
if install_menu; then
  log_ok "Super+Alt+Space opens the ducal menu"
else
  remove_custom_keybinding ducal-menu
  log_warn "No menu on Super+Alt+Space: it needs fzf and kitty"
fi

# Ctrl+Alt+T opens kitty instead of GNOME Terminal
gsettings set org.gnome.desktop.default-applications.terminal exec "$HOME/.local/bin/kitty"
# Ubuntu 25.04+ asks xdg-terminal-exec, which reads this list (first line wins)
terminals="$HOME/.config/ubuntu-xdg-terminals.list"
mkdir -p "$(dirname "$terminals")"
{
  echo kitty.desktop
  [[ -f $terminals ]] && grep -vx 'kitty.desktop' "$terminals"
} >"$terminals.new" || true
mv "$terminals.new" "$terminals"
log_ok "Ctrl+Alt+T opens kitty"
