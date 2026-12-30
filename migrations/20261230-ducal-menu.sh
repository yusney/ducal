# The ducal menu (Super+Alt+Space). It also repairs an empty Forge rules file,
# which keeps the tiling from starting.
# shellcheck source=../lib/apps.sh
source "$DUCAL_ROOT/lib/apps.sh"
# shellcheck source=../lib/gnome.sh
source "$DUCAL_ROOT/lib/gnome.sh"
# shellcheck source=../lib/menu.sh
source "$DUCAL_ROOT/lib/menu.sh"

has_cmd fzf || apt_install fzf

# Shortcuts only where ducal set up GNOME, not on a terminal-only install
has_gnome || return 0
keys=/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings
[[ -n $(dconf read "$keys/ducal-launcher/binding")$(dconf read "$keys/ducal-clipboard/binding") ]] || return 0

forge_float "$DUCAL_MENU_CLASS"
if install_menu; then
  gsettings set org.gnome.mutter center-new-windows true
  log_ok "Super+Alt+Space opens the ducal menu"
else
  log_warn "No menu on Super+Alt+Space: it needs fzf and kitty"
fi
