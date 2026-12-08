#!/usr/bin/env bash
# CopyQ: the clipboard history on Super+Shift+V. It opens next to the mouse
# pointer, filters as you type, and Enter pastes the item into the window you
# came from. Source after lib/common.sh; install_copyq also needs lib/apps.sh.

DUCAL_COPYQ_CONF="$HOME/.config/copyq/copyq.conf"

copyq_running() { copyq eval 1 >/dev/null 2>&1; }

# copyq_set CONF SECTION KEY=VALUE... — sets keys in one section of CopyQ's
# settings file and leaves every other line as it is (CopyQ rewrites the file
# from memory, so it must not be running).
copyq_set() {
  local conf=$1
  mkdir -p "$(dirname "$conf")"
  python3 - "$@" <<'EOF'
import os, sys

path, section, pairs = sys.argv[1], sys.argv[2], sys.argv[3:]
wanted = dict(p.split("=", 1) for p in pairs)
lines = open(path).read().splitlines() if os.path.exists(path) else []

header = "[%s]" % section
start = next((i for i, l in enumerate(lines) if l.strip() == header), None)
if start is None:
    if lines and lines[-1].strip():
        lines.append("")
    lines.append(header)
    start = len(lines) - 1
end = next((i for i in range(start + 1, len(lines)) if lines[i].startswith("[")), len(lines))

done = set()
for i in range(start + 1, end):
    key = lines[i].split("=", 1)[0]
    if "=" in lines[i] and key in wanted:
        lines[i] = "%s=%s" % (key, wanted[key])
        done.add(key)
missing = ["%s=%s" % (k, v) for k, v in wanted.items() if k not in done]
while end > start + 1 and not lines[end - 1].strip():
    end -= 1
lines[end:end] = missing

with open(path, "w") as f:
    f.write("\n".join(lines) + "\n")
EOF
}

# copyq_while_stopped COMMAND... — runs COMMAND with CopyQ stopped, then starts
# it again when it was running, or when START_COPYQ=1 and there is a desktop.
copyq_while_stopped() {
  local was_running=0 i
  if copyq_running; then
    was_running=1
    copyq exit >/dev/null 2>&1 || true
    for i in 1 2 3 4 5 6 7 8 9 10; do copyq_running || break; sleep 0.5; done
  fi
  "$@"
  if ((was_running)) || [[ ${START_COPYQ:-0} == 1 && -n ${DISPLAY:-}${WAYLAND_DISPLAY:-} ]]; then
    # it starts the server in the background and returns
    copyq --start-server >/dev/null 2>&1 || log_warn "Could not start CopyQ: it starts at your next login"
  fi
}

copyq_write_options() {
  # Enter (or a click) pastes into the window the history was opened from,
  # and the window closes when it loses focus
  copyq_set "$DUCAL_COPYQ_CONF" Options \
    activate_closes=true activate_focuses=true activate_pastes=true \
    close_on_unfocus=true autostart=true
  # CopyQ keeps this file in step with the autostart option once it runs
  local autostart="$HOME/.config/autostart/copyq.desktop"
  if [[ ! -f $autostart ]]; then
    mkdir -p "$(dirname "$autostart")"
    cat >"$autostart" <<'EOF'
[Desktop Entry]
Name=CopyQ
Icon=copyq
GenericName=Clipboard Manager
Type=Application
Terminal=false
Exec=copyq
X-GNOME-Autostart-Delay=3
X-GNOME-Autostart-enabled=true
EOF
  fi
}

copyq_write_theme() {
  copyq_set "$DUCAL_COPYQ_CONF" Theme \
    style_main_window=true \
    bg="$BG" fg="$FG" alt_bg="$BG_ALT" edit_bg="$BG_ALT" edit_fg="$FG" \
    sel_bg="$ACCENT" sel_fg="$BG" find_bg="$ACCENT" find_fg="$BG" num_fg="$MUTED" \
    notes_bg="$BG_ALT" notes_fg="$FG_DIM" notification_bg="$BG_ALT" notification_fg="$FG"
}

# copyq_apply_theme — CopyQ in the colors of the loaded palette (palette.env
# variables). A running CopyQ restarts to read them; its history is kept.
copyq_apply_theme() { copyq_while_stopped copyq_write_theme; }

# install_copyq — CopyQ from the Ubuntu archive, set up to paste on Enter, in
# the current ducal theme's colors, and started now and at every login. Keeps
# every other setting and the history the user already has.
install_copyq() {
  if ! is_pkg_installed copyq; then
    apt_install copyq
    is_pkg_installed copyq || return 1
  fi
  START_COPYQ=1 copyq_while_stopped copyq_write_settings
}

copyq_write_settings() {
  copyq_write_options
  (
    # shellcheck source=/dev/null
    source "$DUCAL_ROOT/themes/$(cat "$DUCAL_CONFIG_DIR/current" 2>/dev/null || echo tokyo-night)/palette.env"
    copyq_write_theme
  )
}
