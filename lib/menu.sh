#!/usr/bin/env bash
# The ducal menu: themes, wallpapers, apps, updates and the session, in fzf.
# `ducal menu` opens it in the terminal; Super+Alt+Space, in its own kitty window.
# Source after lib/common.sh. menu_main is for bin/ducal; install_menu also needs
# lib/apps.sh and lib/gnome.sh.

DUCAL_MENU_CLASS=ducal-menu # window class: Forge floats it

# ---------------------------------------------------------------- setup

# install_menu — fzf and the Super+Alt+Space shortcut. Fails when fzf or kitty is
# missing. The callers also run forge_float, which repairs Forge even without the menu.
install_menu() {
  has_cmd fzf || apt_install fzf
  has_cmd fzf && has_cmd kitty || return 1
  add_custom_keybinding ducal-menu "ducal menu" "$HOME/.local/bin/ducal menu --window" "<Super><Alt>space"
}

# ---------------------------------------------------------------- menus

# menu_pick TITLE — shows the lines "ID<tab>LABEL" of stdin and prints the chosen
# ID. Fails on Esc.
menu_pick() {
  local colors chosen
  colors="fg:$FG_DIM,fg+:$FG,bg:-1,bg+:$BG_HOVER,gutter:-1,hl:$ACCENT,hl+:$ACCENT,prompt:$ACCENT"
  colors+=",pointer:$ACCENT,info:$MUTED,border:$BORDER,label:$ACCENT,query:$FG"
  # FZF_DEFAULT_OPTS: the user's own fzf options are not for this menu
  chosen=$(FZF_DEFAULT_OPTS='' fzf --delimiter='\t' --with-nth=2 --layout=reverse --cycle --no-multi \
    --info=hidden --border=rounded --border-label=" $1 " --padding=0,1 --prompt='> ' --pointer='>' \
    --color="$colors") || return 1
  printf '%s\n' "${chosen%%$'\t'*}"
}

menu_entry() { printf '%s\t%b  %s\n' "$1" "$2" "$3"; }

# menu_wait — keeps the output on screen: the window closes when the menu ends
menu_wait() {
  [[ -t 0 ]] || return 0
  echo
  read -r -p "Press Enter to close" _ || true
}

# menu_detached COMMAND... — runs on its own, so closing the window does not stop it
menu_detached() { setsid -f "$@" >/dev/null 2>&1 </dev/null; }

# Each submenu returns 0 when it did something (the menu closes, with its status in
# MENU_STATUS) and 1 on Esc (back to the main menu).

menu_theme() {
  local current name choice
  current=$(current_theme)
  choice=$(for name in "$THEMES_DIR"/*/; do
    name=$(basename "$name")
    if [[ $name == "$current" ]]; then menu_entry "$name" '\uf00c' "$name"; else menu_entry "$name" ' ' "$name"; fi
  done | menu_pick "Theme") || return 1
  "$DUCAL_ROOT/bin/ducal" theme "$choice" || { MENU_STATUS=1; menu_wait; }
}

menu_wallpaper() {
  local dir file choice
  dir=$(xdg-user-dir PICTURES 2>/dev/null) || dir=""
  [[ -d $dir && $dir != "$HOME" ]] || dir="$HOME/Pictures"
  choice=$({
    menu_entry reset '\uf0e2' "The theme's wallpaper"
    [[ ! -d $dir ]] || find -H "$dir" -maxdepth 4 -type f \
      \( -iname '*.png' -o -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.webp' -o -iname '*.svg' \) \
      -not -name $'*[\t\n]*' | sort | while IFS= read -r file; do
      menu_entry "$file" '\uf03e' "${file#"$dir"/}"
    done
  } | menu_pick "Wallpaper (images in $dir)") || return 1
  "$DUCAL_ROOT/bin/ducal" wallpaper "$choice" || { MENU_STATUS=1; menu_wait; }
}

# The shortcut guide, to search in it. Always goes back to the main menu.
menu_keys() {
  cmd_keys | awk 'NF { print NR "\t" $0 }' | menu_pick "Keyboard shortcuts" >/dev/null
  return 1
}

menu_install() {
  local items item choice
  items=${DUCAL_GROUP_ITEMS[languages]}
  is_wsl || items+=" ${DUCAL_GROUP_ITEMS[desktop-apps]}"
  choice=$(for item in $items; do menu_entry "$item" '\uf019' "${DUCAL_ITEM_LABEL[$item]}"; done |
    menu_pick "Install") || return 1
  # No groups: only the chosen item
  DUCAL_GROUPS_SELECTED="" DUCAL_EXTRAS=$choice "$DUCAL_ROOT/install.sh" --only apps || MENU_STATUS=1
  menu_wait
}

# menu_add_webapp NAME URL — adds it and opens it; stays on screen only when it fails
menu_add_webapp() {
  if webapp_add "$1" "$2"; then
    menu_detached gio launch "$(webapp_file "$1")"
  else
    MENU_STATUS=1
    menu_wait
  fi
}

# Sites to add, another address, and the ones to remove
menu_webapps() {
  local choice site name url added
  # shellcheck source=webapps.sh
  source "$DUCAL_ROOT/lib/webapps.sh"
  added=$(webapp_list | cut -f1)
  choice=$({
    menu_entry other '\uf067' "Another site..."
    if [[ -n $added ]]; then
      while IFS= read -r name; do menu_entry "remove:$name" '\uf1f8' "Remove $name"; done <<<"$added"
    fi
    for site in "${WEBAPP_SITES[@]}"; do
      name=${site%%|*}
      grep -qxF -- "$name" <<<"$added" || menu_entry "$name" '\uf0ac' "$name"
    done
  } | menu_pick "Web apps") || return 1
  case $choice in
    remove:*)
      webapp_remove "${choice#remove:}" || MENU_STATUS=1
      menu_wait
      ;;
    other)
      read -r -p "Name: " name && read -r -p "Address: " url && [[ -n $name && -n $url ]] || return 1
      menu_add_webapp "$name" "$url"
      ;;
    *)
      for site in "${WEBAPP_SITES[@]}"; do
        IFS='|' read -r name url _ <<<"$site"
        [[ $name != "$choice" ]] || menu_add_webapp "$name" "$url"
      done
      ;;
  esac
  return 0
}

menu_update() {
  "$DUCAL_ROOT/bin/ducal" update || MENU_STATUS=1
  menu_wait
}

# GNOME itself asks to confirm log out, restart and shut down
menu_doctor() {
  "$DUCAL_ROOT/bin/ducal" doctor || true # what it finds is not a failure of the menu
  menu_wait
}

menu_system() {
  case $({
    menu_entry lock '\uf023' "Lock"
    menu_entry suspend '\uf186' "Suspend"
    menu_entry logout '\uf08b' "Log out"
    menu_entry restart '\uf021' "Restart"
    menu_entry shutdown '\uf011' "Shut down"
  } | menu_pick "System") in
    lock) menu_detached loginctl lock-session ;;
    suspend) menu_detached systemctl suspend ;;
    logout) menu_detached gnome-session-quit --logout ;;
    restart) menu_detached gnome-session-quit --reboot ;;
    shutdown) menu_detached gnome-session-quit --power-off ;;
    *) return 1 ;;
  esac
}

# menu_main — the main menu, until something is done or Esc closes it
menu_main() {
  local theme choice
  MENU_STATUS=0
  if ! has_cmd fzf; then
    log_error "The menu needs fzf: sudo apt install fzf"
    return 1
  fi
  theme=$(current_theme)
  [[ -f $THEMES_DIR/$theme/palette.env ]] || theme=tokyo-night
  # shellcheck source=/dev/null
  source "$THEMES_DIR/$theme/palette.env"
  while true; do
    choice=$({
      menu_entry theme '\uf1fc' "Theme"
      if has_gnome; then
        menu_entry wallpaper '\uf03e' "Wallpaper"
        menu_entry keys '\uf11c' "Keyboard shortcuts"
      fi
      menu_entry install '\uf019' "Install an app or language"
      if has_gnome; then menu_entry webapps '\uf0ac' "Web apps"; fi
      menu_entry update '\uf021' "Update ducal"
      menu_entry doctor '\uf0f1' "Check this desktop"
      if has_gnome; then menu_entry system '\uf011' "Lock, log out, shut down"; fi
    } | menu_pick "ducal") || return 0
    "menu_$choice" && return "$MENU_STATUS"
  done
}

# menu_window — the menu in a small kitty window
menu_window() {
  # GNOME runs shortcuts with the session's PATH, which may lack it
  export PATH="$HOME/.local/bin:$PATH"
  has_cmd kitty || { log_error "The menu window needs kitty; use ducal menu in a terminal"; return 1; }
  menu_detached kitty --class "$DUCAL_MENU_CLASS" --title "ducal menu" \
    -o remember_window_size=no -o initial_window_width=70c -o initial_window_height=18c \
    -o hide_window_decorations=yes "$DUCAL_ROOT/bin/ducal" menu
}
