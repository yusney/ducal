#!/usr/bin/env bash
# What a theme needs from other projects: its GTK theme, Yazi flavor and VS Code
# extension. Downloaded the first time the theme is chosen, never redistributed.
# Every function reads the loaded palette (palette.env variables), does nothing when
# the piece is there or the theme does not name a source, and only warns on failure:
# the rest of the theme still applies. Source after lib/common.sh.

# download_gtk_theme — GTK_THEME into ~/.themes. With GTK_ARGS, the repository has an
# installer to run with them; without, the repository itself is the theme.
download_gtk_theme() {
  local themes="$HOME/.themes" tmp built cmd
  [[ -n ${GTK_REPO:-} && ! -d $themes/$GTK_THEME ]] || return 0
  if ! has_cmd git || { [[ -n $GTK_ARGS ]] && ! has_cmd sassc; }; then
    log_warn "The GTK theme needs git and sassc: sudo apt install git sassc"
    return 0
  fi
  log_step "Downloading the $GTK_THEME GTK theme (only this first time)"
  tmp=$(mktemp -d)
  # Built here and moved when complete: never a half-made theme in ~/.themes
  mkdir "$tmp/built"
  if [[ -n $GTK_ARGS ]]; then
    # Only the themes folder: these repositories also carry huge icon sets.
    # Some installers ask for a key at the end, hence yes and no exit status check,
    # and switch the desktop to their own choice, hence the commands that do nothing.
    mkdir "$tmp/bin"
    for cmd in gsettings dconf; do ln -s "$(type -P true)" "$tmp/bin/$cmd"; done
    # shellcheck disable=SC2086 # GTK_ARGS holds several arguments
    git clone --quiet --depth 1 --filter=blob:none --sparse "https://github.com/$GTK_REPO" "$tmp/repo" &&
      git -C "$tmp/repo" sparse-checkout set themes &&
      (cd "$tmp/repo/themes" && yes '' | PATH="$tmp/bin:$PATH" ./install.sh $GTK_ARGS -d "$tmp/built") >"$tmp/log" 2>&1
  elif git clone --quiet --depth 1 "https://github.com/$GTK_REPO" "$tmp/built/$GTK_THEME"; then
    # Not for GNOME: about 20 MB
    rm -rf "$tmp/built/$GTK_THEME"/{.git,kde,Art,src,extras}
  fi
  if [[ -d $tmp/built/$GTK_THEME/gtk-4.0 ]]; then
    mkdir -p "$themes"
    for built in "$tmp/built"/*; do
      [[ -e $themes/$(basename "$built") ]] || mv "$built" "$themes/"
    done
    log_ok "$GTK_THEME installed"
  else
    log_warn "Could not install the $GTK_THEME GTK theme"
    [[ ! -s $tmp/log ]] || tail -n 5 "$tmp/log" >&2
  fi
  rm -rf "$tmp"
}

download_yazi_flavor() {
  [[ -n ${YAZI_PACKAGE:-} && ! -d $HOME/.config/yazi/flavors/$YAZI_FLAVOR.yazi ]] || return 0
  has_cmd ya || return 0
  ya pkg add "$YAZI_PACKAGE" >/dev/null || log_warn "Could not add the $YAZI_FLAVOR yazi flavor"
}

# Only where ducal already manages the VS Code theme
download_vscode_theme() {
  local id=${VSCODE_EXTENSION:-} installed
  [[ -n $id ]] || return 0
  installed=("$HOME/.vscode/extensions/${id,,}"-*)
  [[ ! -d ${installed[0]} ]] || return 0
  has_cmd code && grep -qs '"workbench.colorTheme"' "$HOME/.config/Code/User/settings.json" || return 0
  code --install-extension "$VSCODE_EXTENSION" >/dev/null || log_warn "Could not install the $VSCODE_THEME theme for VS Code"
}
