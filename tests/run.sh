#!/usr/bin/env bash
# Test runner for ducal. Every test runs against a throwaway HOME with stubbed
# desktop commands (gsettings, dconf, pkill), so it never touches the real system.
#   tests/run.sh           every test
#   tests/run.sh PATTERN   only the tests whose name matches the regular expression
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
PASS=0 FAIL=0 CURRENT=""

setup_sandbox() {
  SANDBOX=$(mktemp -d) || exit 1
  export HOME="$SANDBOX/home" STUB_LOG="$SANDBOX/calls.log"
  unset XDG_CONFIG_HOME XDG_DATA_HOME DUCAL_CONFIG_DIR DUCAL_DATA_DIR DUCAL_ROOT
  # keep the runtime directory away from the real session
  export XDG_RUNTIME_DIR="$SANDBOX/run"
  mkdir -p "$HOME" "$SANDBOX/stubs" "$XDG_RUNTIME_DIR"
  for cmd in gsettings dconf pkill gnome-extensions systemctl; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "$STUB_LOG"\n' "$cmd" > "$SANDBOX/stubs/$cmd"
    chmod +x "$SANDBOX/stubs/$cmd"
  done
  # sudo: never the real one. Tests that need it bring their own stub.
  printf '#!/usr/bin/env bash\necho "sudo $*" >> "$STUB_LOG"\nexit 1\n' > "$SANDBOX/stubs/sudo"
  chmod +x "$SANDBOX/stubs/sudo"
  # copyq: never the real one, whose server runs in the user's session. Running
  # while $SANDBOX/copyq-running exists; `copyq exit` stops it.
  cat > "$SANDBOX/stubs/copyq" <<EOF
#!/usr/bin/env bash
echo "copyq \$*" >> "\$STUB_LOG"
case \$1 in
  eval) [[ -f "$SANDBOX/copyq-running" ]] ;;
  exit) rm -f "$SANDBOX/copyq-running" ;;
esac
EOF
  chmod +x "$SANDBOX/stubs/copyq"
  export PATH="$SANDBOX/stubs:$ORIG_PATH"
  : > "$STUB_LOG"
}

teardown_sandbox() { rm -rf "$SANDBOX"; }

fail() { echo "    FAIL [$CURRENT]: $*"; FAIL_THIS=1; }
assert_eq() { [[ $1 == "$2" ]] || fail "expected '$2', got '$1'${3:+ ($3)}"; }
assert_contains() { grep -qF -- "$2" "$1" 2>/dev/null || fail "'$1' does not contain '$2'"; }
assert_not_contains() { ! grep -qF -- "$2" "$1" 2>/dev/null || fail "'$1' should not contain '$2'"; }
assert_link() { [[ $(readlink "$1") == "$2" ]] || fail "$1 -> '$(readlink "$1")', expected '$2'"; }

# Each test runs in a subshell, so nothing it sets reaches the next one
run_test() {
  if (
    CURRENT=$1 FAIL_THIS=0
    setup_sandbox
    "$1"
    teardown_sandbox
    exit "$FAIL_THIS"
  ); then PASS=$((PASS + 1)); echo "  ok   $1"; else FAIL=$((FAIL + 1)); echo "  FAIL $1"; fi
}

# ---------------------------------------------------------------- helpers
test_link_file_backs_up_existing_file_and_is_idempotent() {
  source "$ROOT/lib/common.sh"
  echo src > "$SANDBOX/src"; echo old > "$HOME/dest"
  link_file "$SANDBOX/src" "$HOME/dest" 2>/dev/null
  link_file "$SANDBOX/src" "$HOME/dest" 2>/dev/null
  assert_link "$HOME/dest" "$SANDBOX/src"
  assert_eq "$(find "$HOME" -maxdepth 1 -name 'dest.ducal-backup-*' | wc -l)" "1" "exactly one backup"
  assert_eq "$(cat "$HOME"/dest.ducal-backup-*)" "old"
}

# ---------------------------------------------------------------- ducal theme
test_theme_without_args_lists_themes() {
  local out
  out=$("$ROOT/bin/ducal" theme); local rc=$?
  assert_eq "$rc" "0"
  [[ $out == *tokyo-night* && $out == *gruvbox* ]] || fail "list missing themes: $out"
}

test_theme_unknown_name_fails() {
  local err
  err=$("$ROOT/bin/ducal" theme nope 2>&1 >/dev/null); local rc=$?
  assert_eq "$rc" "1"
  [[ $err == *"Unknown theme: nope"* ]] || fail "stderr: $err"
}

test_theme_apply_switches_every_target() {
  mkdir -p "$HOME/.config/btop" "$HOME/.config/Code/User" "$HOME/.config/gtk-4.0"
  printf 'color_theme = "/usr/share/btop/themes/tokyo-night.theme"\n' > "$HOME/.config/btop/btop.conf"
  printf '{\n  "workbench.colorTheme": "Tokyo Night",\n  "editor.fontSize": 17\n}\n' > "$HOME/.config/Code/User/settings.json"
  printf '@import url("file:///old.css");\n/* user rules */\n' > "$HOME/.config/gtk-4.0/gtk.css"

  "$ROOT/bin/ducal" theme gruvbox >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  local t="$ROOT/themes/gruvbox"
  assert_link "$HOME/.config/kitty/current-theme.conf" "$t/kitty.conf"
  assert_link "$HOME/.config/fish/conf.d/ducal-theme.fish" "$t/fish.fish"
  assert_link "$HOME/.config/starship.toml" "$t/starship.toml"
  assert_link "$HOME/.config/lazygit/config.yml" "$t/lazygit.yml"
  assert_contains "$HOME/.config/btop/btop.conf" 'gruvbox_material_dark.theme'
  assert_contains "$HOME/.config/Code/User/settings.json" '"workbench.colorTheme": "Gruvbox Dark Medium"'
  assert_contains "$HOME/.config/Code/User/settings.json" '"editor.fontSize": 17'
  assert_contains "$HOME/.config/gtk-4.0/gtk.css" '/* user rules */'
  assert_eq "$(cat "$HOME/.config/ducal/current")" "gruvbox"
  local ul="$HOME/.config/ulauncher/user-themes/ducal"
  assert_contains "$ul/theme.css" '@define-color bg_color #282828;'
  assert_not_contains "$ul/theme.css" '{{'
  assert_contains "$ul/manifest.json" '"name": "ducal"'
  assert_contains "$HOME/.config/ulauncher/settings.json" '"theme-name": "ducal"'
  assert_contains "$HOME/.config/copyq/copyq.conf" "bg=#282828"
  assert_contains "$STUB_LOG" "dconf write /org/gnome/shell/extensions/user-theme/name 'Ducal'"
  assert_contains "$HOME/.themes/Ducal/gnome-shell/gnome-shell.css" '#282828'
  assert_not_contains "$HOME/.themes/Ducal/gnome-shell/gnome-shell.css" '{{'
}

test_theme_apply_without_gnome_only_themes_the_terminal() {
  rm -f "$SANDBOX/stubs/gsettings" "$SANDBOX/stubs/dconf"
  LC_ALL=C PATH="$SANDBOX/stubs:/usr/bin:/bin" DUCAL_NO_GNOME=1 "$ROOT/bin/ducal" theme gruvbox >/dev/null 2>"$SANDBOX/err"; local rc=$?
  assert_eq "$rc" "0"
  assert_link "$HOME/.config/starship.toml" "$ROOT/themes/gruvbox/starship.toml"
  assert_link "$HOME/.config/fish/conf.d/ducal-theme.fish" "$ROOT/themes/gruvbox/fish.fish"
  assert_not_contains "$SANDBOX/err" "not found"
  [[ ! -d $HOME/.local/share/ducal/wallpapers ]] || fail "wallpaper generated without GNOME"
  [[ ! -e $HOME/.themes/Ducal ]] || fail "shell theme written without GNOME"
}

test_theme_apply_twice_is_idempotent() {
  "$ROOT/bin/ducal" theme tokyo-night >/dev/null 2>&1
  "$ROOT/bin/ducal" theme tokyo-night >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_eq "$(find "$HOME" -name '*.ducal-backup-*' | wc -l)" "0" "no backups of our own links"
}

# ---------------------------------------------------------------- installer
test_install_list_shows_modules() {
  local out
  out=$("$ROOT/install.sh" --list); local rc=$?
  assert_eq "$rc" "0"
  [[ $out == *config* ]] || fail "modules: $out"
}

test_install_unknown_module_fails() {
  "$ROOT/install.sh" --only nope >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "1"
}

test_config_module_links_configs_and_cli_idempotently() {
  mkdir -p "$HOME/.config/kitty"; echo "old kitty" > "$HOME/.config/kitty/kitty.conf"
  "$ROOT/install.sh" --only config >/dev/null 2>&1; local rc1=$?
  "$ROOT/install.sh" --only config >/dev/null 2>&1; local rc2=$?
  assert_eq "$rc1/$rc2" "0/0"
  assert_link "$HOME/.config/kitty/kitty.conf" "$ROOT/config/kitty/kitty.conf"
  assert_link "$HOME/.config/nvim" "$ROOT/config/nvim"
  assert_link "$HOME/.local/bin/ducal" "$ROOT/bin/ducal"
  assert_eq "$(find "$HOME/.config/kitty" -name 'kitty.conf.ducal-backup-*' | wc -l)" "1" "user file kept once"
  [[ -f $HOME/.config/btop/btop.conf && ! -L $HOME/.config/btop/btop.conf ]] || fail "btop.conf must be a copy"
}

test_config_module_never_overwrites_seeded_files() {
  mkdir -p "$HOME/.config/btop"; echo "my btop" > "$HOME/.config/btop/btop.conf"
  "$ROOT/install.sh" --only config >/dev/null 2>&1
  assert_eq "$(cat "$HOME/.config/btop/btop.conf")" "my btop"
}

test_config_module_sets_up_the_claude_status_line() {
  printf '#!/usr/bin/env bash\n' > "$SANDBOX/stubs/ccstatusline"; chmod +x "$SANDBOX/stubs/ccstatusline"
  mkdir -p "$HOME/.claude"; echo '{"model": "opus", "env": {"A": "1"}}' > "$HOME/.claude/settings.json"
  "$ROOT/install.sh" --only config >/dev/null 2>&1; local rc1=$?
  "$ROOT/install.sh" --only config >/dev/null 2>&1; local rc2=$?
  assert_eq "$rc1/$rc2" "0/0"
  assert_eq "$(jq -c '.statusLine' "$HOME/.claude/settings.json")" '{"type":"command","command":"ccstatusline","padding":0,"refreshInterval":10}'
  assert_eq "$(jq -c '[.model, .env.A]' "$HOME/.claude/settings.json")" '["opus","1"]' "existing settings kept"
  assert_eq "$(jq -r '.powerline.theme' "$HOME/.config/ccstatusline/settings.json")" "tokyonight"
}

test_config_module_keeps_an_existing_claude_status_line() {
  printf '#!/usr/bin/env bash\n' > "$SANDBOX/stubs/ccstatusline"; chmod +x "$SANDBOX/stubs/ccstatusline"
  mkdir -p "$HOME/.claude" "$HOME/.config/ccstatusline"
  echo '{"statusLine": {"type": "command", "command": "mine"}}' > "$HOME/.claude/settings.json"
  echo '{"mine": true}' > "$HOME/.config/ccstatusline/settings.json"
  # without a terminal (or with DUCAL_CLAUDE_STATUSLINE=keep) yours stays
  # setsid: no controlling terminal, as when nobody can answer
  setsid -w "$ROOT/install.sh" --only config >/dev/null 2>&1 </dev/null
  assert_eq "$(jq -r '.statusLine.command' "$HOME/.claude/settings.json")" "mine"
  assert_eq "$(cat "$HOME/.config/ccstatusline/settings.json")" '{"mine": true}'
}

test_config_module_replaces_the_status_line_when_asked() {
  printf '#!/usr/bin/env bash\n' > "$SANDBOX/stubs/ccstatusline"; chmod +x "$SANDBOX/stubs/ccstatusline"
  mkdir -p "$HOME/.claude" "$HOME/.config/ccstatusline"
  echo '{"model": "opus", "statusLine": {"type": "command", "command": "mine"}}' > "$HOME/.claude/settings.json"
  echo '{"mine": true}' > "$HOME/.config/ccstatusline/settings.json"
  DUCAL_CLAUDE_STATUSLINE=replace "$ROOT/install.sh" --only config >"$SANDBOX/out" 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_eq "$(jq -c '.statusLine' "$HOME/.claude/settings.json")" '{"type":"command","command":"ccstatusline","padding":0,"refreshInterval":10}'
  assert_eq "$(jq -r '.model' "$HOME/.claude/settings.json")" "opus" "other settings kept"
  assert_eq "$(jq -r '.powerline.theme' "$HOME/.config/ccstatusline/settings.json")" "tokyonight"
  # the previous style is backed up, not lost
  assert_eq "$(cat "$HOME"/.config/ccstatusline/settings.json.ducal-backup-*)" '{"mine": true}'
  assert_contains "$SANDBOX/out" "Claude Code status line ready"
}

test_config_module_does_not_ask_when_the_status_line_is_already_ducal() {
  printf '#!/usr/bin/env bash\n' > "$SANDBOX/stubs/ccstatusline"; chmod +x "$SANDBOX/stubs/ccstatusline"
  "$ROOT/install.sh" --only config >/dev/null 2>&1
  # ccstatusline adds its own install info: still the ducal style
  jq '. + {installation: {installedVersion: "2.2.34", method: "pinned"}}' "$HOME/.config/ccstatusline/settings.json" > "$SANDBOX/s" &&
    cp "$SANDBOX/s" "$HOME/.config/ccstatusline/settings.json"
  DUCAL_CLAUDE_STATUSLINE=replace "$ROOT/install.sh" --only config >"$SANDBOX/out" 2>&1
  assert_not_contains "$SANDBOX/out" "Replace it with the ducal one"
  [[ -z $(ls "$HOME"/.config/ccstatusline/*ducal-backup* 2>/dev/null) ]] || fail "no backup expected"
  assert_eq "$(jq -r '.installation.method' "$HOME/.config/ccstatusline/settings.json")" "pinned"
}

test_config_module_skips_the_status_line_without_ccstatusline() {
  PATH="$SANDBOX/stubs:/usr/bin:/bin" "$ROOT/install.sh" --only config >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  [[ ! -e $HOME/.claude/settings.json ]] || fail "settings.json must not be created without ccstatusline"
}

# ---------------------------------------------------------------- preflight
# A healthy Ubuntu 24.04 x86_64 with sudo, internet and every prerequisite.
# Tweak: $SANDBOX/arch, $SANDBOX/uid, $SANDBOX/sudo-fails, $SANDBOX/offline, $SANDBOX/installed
stub_preflight() {
  stub_package_tools
  local s="$SANDBOX/stubs"
  printf '%s\n' curl git python3 ca-certificates whiptail > "$SANDBOX/installed"
  echo x86_64 > "$SANDBOX/arch"; echo 1000 > "$SANDBOX/uid"
  printf '#!/usr/bin/env bash\n[[ $1 == -m ]] && cat "%s/arch" || /usr/bin/uname "$@"\n' "$SANDBOX" > "$s/uname"
  printf '#!/usr/bin/env bash\n[[ $1 == -u ]] && cat "%s/uid" || /usr/bin/id "$@"\n' "$SANDBOX" > "$s/id"
  printf '#!/usr/bin/env bash\nif [[ $1 == -v ]]; then echo "sudo -v" >> "$STUB_LOG"; [[ ! -f "%s/sudo-fails" ]]; exit; fi\n"$@"\n' "$SANDBOX" > "$s/sudo"
  # with -I, prints the HTTP headers in $SANDBOX/headers (the server Date)
  printf '#!/usr/bin/env bash\necho "curl $*" >> "$STUB_LOG"\n[[ ! -f "%s/offline" ]] || exit 1\n[[ $1 == -*I* && -f "%s/headers" ]] && cat "%s/headers"\nexit 0\n' "$SANDBOX" "$SANDBOX" "$SANDBOX" > "$s/curl"
  chmod +x "$s"/*
  export DUCAL_SYSROOT="$SANDBOX/root"
  mkdir -p "$DUCAL_SYSROOT/etc"
  printf 'NAME="Ubuntu"\nVERSION_ID="24.04"\nID=ubuntu\n' > "$DUCAL_SYSROOT/etc/os-release"
}

# preflight CODE — runs CODE with lib/preflight.sh loaded
preflight() { bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/groups.sh'; source '$ROOT/lib/preflight.sh'; $1" </dev/null; }

test_preflight_passes_on_a_ready_system() {
  stub_preflight
  preflight preflight_system >"$SANDBOX/out" 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_contains "$SANDBOX/out" "Ubuntu 24.04"
  assert_contains "$STUB_LOG" "sudo -v"
  assert_contains "$STUB_LOG" "curl -fsS --max-time 10 -o /dev/null https://github.com"
  assert_not_contains "$STUB_LOG" "apt-get"
}

# apt rejects package lists "not valid yet" when the clock is behind
test_preflight_stops_when_the_clock_is_off() {
  stub_preflight
  printf 'HTTP/2 200\r\ndate: %s\r\n' "$(LC_ALL=C date -u -d '+3 hours 30 seconds' '+%a, %d %b %Y %H:%M:%S GMT')" > "$SANDBOX/headers"
  preflight preflight_system >"$SANDBOX/out" 2>&1; local rc=$?
  assert_eq "$rc" "1"
  assert_contains "$SANDBOX/out" "Your clock is off by 180 minutes"
  assert_contains "$SANDBOX/out" "sudo timedatectl set-ntp true"
}

test_preflight_accepts_a_clock_in_time() {
  stub_preflight
  printf 'HTTP/2 200\r\ndate: %s\r\n' "$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S GMT')" > "$SANDBOX/headers"
  preflight preflight_system >"$SANDBOX/out" 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_contains "$SANDBOX/out" "Clock in time"
}

test_preflight_installs_missing_prerequisites() {
  stub_preflight
  printf '%s\n' curl python3 ca-certificates > "$SANDBOX/installed"
  preflight preflight_system >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_contains "$STUB_LOG" "apt-get update"
  assert_contains "$STUB_LOG" "apt-get install -y git whiptail"
}

test_preflight_stops_when_a_prerequisite_is_not_available() {
  stub_preflight
  printf '%s\n' curl python3 ca-certificates git > "$SANDBOX/installed"
  echo whiptail > "$SANDBOX/no-candidate"
  preflight preflight_system >/dev/null 2>"$SANDBOX/err"; local rc=$?
  assert_eq "$rc" "1"
  assert_contains "$SANDBOX/err" "whiptail is not available from apt"
  assert_not_contains "$STUB_LOG" "apt-get install"
}

test_preflight_stops_on_an_unsupported_system() {
  stub_preflight
  local err
  echo aarch64 > "$SANDBOX/arch"
  err=$(preflight preflight_system 2>&1); assert_eq "$?" "1" "arch"
  [[ $err == *"x86_64"*"aarch64"* ]] || fail "arch message: $err"
  echo x86_64 > "$SANDBOX/arch"; echo 0 > "$SANDBOX/uid"
  err=$(preflight preflight_system 2>&1); assert_eq "$?" "1" "root"
  [[ $err == *"not as root"* ]] || fail "root message: $err"
  echo 1000 > "$SANDBOX/uid"; touch "$SANDBOX/sudo-fails"
  err=$(preflight preflight_system 2>&1); assert_eq "$?" "1" "sudo"
  [[ $err == *"sudo"* ]] || fail "sudo message: $err"
  rm "$SANDBOX/sudo-fails"; touch "$SANDBOX/offline"
  err=$(preflight preflight_system 2>&1); assert_eq "$?" "1" "offline"
  [[ $err == *"internet"* ]] || fail "offline message: $err"
  # nothing was installed on the way out
  assert_not_contains "$STUB_LOG" "apt-get install"
}

test_preflight_needs_apt() {
  stub_preflight
  rm "$SANDBOX/stubs/apt-get"
  local err; err=$(PATH="$SANDBOX/stubs:/bin/nonexistent" /bin/bash -c "PATH='$SANDBOX/stubs'; source '$ROOT/lib/common.sh'; source '$ROOT/lib/groups.sh'; source '$ROOT/lib/preflight.sh'; preflight_system" 2>&1); local rc=$?
  assert_eq "$rc" "1"
  [[ $err == *"apt"* ]] || fail "apt message: $err"
}

test_preflight_warns_on_an_untested_version() {
  stub_preflight
  printf 'NAME="Ubuntu"\nVERSION_ID="22.04"\nID=ubuntu\n' > "$DUCAL_SYSROOT/etc/os-release"
  preflight preflight_system >/dev/null 2>"$SANDBOX/err"; local rc=$?
  assert_eq "$rc" "0"
  assert_contains "$SANDBOX/err" "22.04 is untested"
  assert_contains "$SANDBOX/err" "ducal supports 24.04 or newer"
}

test_preflight_accepts_newer_ubuntu_releases() {
  stub_preflight
  local v
  for v in 24.10 25.04 25.10 26.04 30.10; do
    printf 'NAME="Ubuntu"\nVERSION_ID="%s"\nID=ubuntu\n' "$v" > "$DUCAL_SYSROOT/etc/os-release"
    preflight preflight_system >"$SANDBOX/out" 2>"$SANDBOX/err"; local rc=$?
    assert_eq "$rc" "0" "$v"
    assert_not_contains "$SANDBOX/err" "untested"
    assert_contains "$SANDBOX/out" "System: Ubuntu $v x86_64"
  done
}

test_preflight_needs_gnome_for_the_desktop_groups() {
  stub_preflight
  local err
  err=$(PATH="$SANDBOX/stubs:/usr/bin:/bin" DUCAL_NO_GNOME=1 DUCAL_GROUPS_SELECTED="terminal gnome" preflight preflight_groups 2>&1); assert_eq "$?" "1"
  [[ $err == *"GNOME"*"--profile dev"* ]] || fail "gnome message: $err"
  DUCAL_NO_GNOME=1 DUCAL_GROUPS_SELECTED="terminal languages" preflight preflight_groups >/dev/null 2>&1; assert_eq "$?" "0" "dev groups need no GNOME"
}

test_preflight_install_with_gnome_groups_changes_nothing() {
  stub_preflight
  DUCAL_NO_GNOME=1 "$ROOT/install.sh" --profile desktop >/dev/null 2>"$SANDBOX/err"; assert_eq "$?" "1"
  assert_contains "$SANDBOX/err" "--profile dev"
  assert_not_contains "$STUB_LOG" "apt-get"
  [[ -z $(ls -A "$HOME") ]] || fail "HOME changed: $(ls -A "$HOME")"
}

test_preflight_wsl_desktop_profile_drops_gnome() {
  stub_preflight
  DUCAL_WSL=1 DUCAL_NO_GNOME=1 DUCAL_PROFILE=desktop preflight 'select_install; preflight_groups' >/dev/null 2>&1
  assert_eq "$?" "0"
}

test_preflight_offline_with_a_missing_prerequisite_installs_nothing() {
  stub_preflight
  sed -i '/^whiptail$/d' "$SANDBOX/installed"; touch "$SANDBOX/offline"
  preflight preflight_system >/dev/null 2>&1; assert_eq "$?" "1"
  assert_not_contains "$STUB_LOG" "apt-get"
}

test_preflight_low_disk_only_warns() {
  stub_preflight
  printf '#!/usr/bin/env bash\necho h\necho "/dev/x 1 1 1000 99%% /"\n' > "$SANDBOX/stubs/df"; chmod +x "$SANDBOX/stubs/df"
  preflight preflight_system >/dev/null 2>"$SANDBOX/err"; assert_eq "$?" "0"
  assert_contains "$SANDBOX/err" "Less than 5 GB free"
}

test_preflight_disk_check_failure_does_not_stop_the_install() {
  stub_preflight
  printf '#!/usr/bin/env bash\nexit 1\n' > "$SANDBOX/stubs/df"; chmod +x "$SANDBOX/stubs/df"
  preflight 'set -euo pipefail; preflight_system' >/dev/null 2>&1; assert_eq "$?" "0"
}

test_install_runs_the_preflight_before_anything() {
  stub_preflight
  echo aarch64 > "$SANDBOX/arch"
  DUCAL_GROUPS=terminal "$ROOT/install.sh" >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "1"
  assert_not_contains "$STUB_LOG" "apt-get"
  # --only keeps running a module without the checks
  DUCAL_GROUPS_SELECTED="languages" "$ROOT/install.sh" --only config >/dev/null 2>&1
  assert_eq "$?" "0" "--only skips the preflight"
}

# ---------------------------------------------------------------- boot
# fake_ducal_repo DIR — a git repo whose install.sh logs its arguments
fake_ducal_repo() {
  mkdir -p "$1"
  printf '#!/usr/bin/env bash\necho "install $*" >> "$STUB_LOG"\n' > "$1/install.sh"
  chmod +x "$1/install.sh"
  git -C "$1" init -q && git -C "$1" add . && git -C "$1" -c user.name=t -c user.email=t@t commit -qm init
}

test_boot_clones_ducal_and_runs_the_installer() {
  fake_ducal_repo "$SANDBOX/repo"
  DUCAL_REPO="$SANDBOX/repo" bash -s -- --profile dev < "$ROOT/boot.sh" >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  [[ -x $HOME/.local/share/ducal/install.sh ]] || fail "ducal not cloned into ~/.local/share/ducal"
  assert_contains "$STUB_LOG" "install --profile dev"
}

test_boot_updates_an_existing_copy() {
  fake_ducal_repo "$SANDBOX/repo"
  DUCAL_REPO="$SANDBOX/repo" bash < "$ROOT/boot.sh" >/dev/null 2>&1
  echo new > "$SANDBOX/repo/NEW" && git -C "$SANDBOX/repo" add NEW && git -C "$SANDBOX/repo" -c user.name=t -c user.email=t@t commit -qm new
  DUCAL_REPO="$SANDBOX/repo" bash < "$ROOT/boot.sh" >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  [[ -f $HOME/.local/share/ducal/NEW ]] || fail "existing copy not updated"
  assert_eq "$(grep -c '^install' "$STUB_LOG")" "2"
}

# ~/.local/share/ducal is also where ducal keeps its wallpapers and downloads: on a
# desktop installed from another copy it exists without the repository
test_boot_downloads_into_a_folder_with_ducal_files_and_keeps_them() {
  fake_ducal_repo "$SANDBOX/repo"
  local dir="$HOME/.local/share/ducal"
  mkdir -p "$dir/wallpapers" && echo svg > "$dir/wallpapers/ducal-gruvbox.svg"
  DUCAL_REPO="$SANDBOX/repo" bash -s -- --only gnome < "$ROOT/boot.sh" >"$SANDBOX/out" 2>&1; local rc=$?
  assert_eq "$rc" "0"
  [[ -x $dir/install.sh ]] || fail "ducal not downloaded: $(cat "$SANDBOX/out")"
  assert_eq "$(cat "$dir/wallpapers/ducal-gruvbox.svg")" "svg"
  assert_contains "$STUB_LOG" "install --only gnome"
  # later runs update it like any other copy
  echo new > "$SANDBOX/repo/NEW" && git -C "$SANDBOX/repo" add NEW && git -C "$SANDBOX/repo" -c user.name=t -c user.email=t@t commit -qm new
  DUCAL_REPO="$SANDBOX/repo" bash < "$ROOT/boot.sh" >/dev/null 2>&1
  [[ -f $dir/NEW ]] || fail "not updated on the next run"
}

# A file in the way of the repository stops the download, untouched, with no
# half-made repository left behind for the next run
test_boot_stops_when_a_file_is_in_the_way_and_leaves_it() {
  fake_ducal_repo "$SANDBOX/repo"
  local dir="$HOME/.local/share/ducal"
  mkdir -p "$dir" && echo mine > "$dir/install.sh"
  DUCAL_REPO="$SANDBOX/repo" bash < "$ROOT/boot.sh" >"$SANDBOX/out" 2>&1; local rc=$?
  [[ $rc -ne 0 ]] || fail "should fail"
  assert_eq "$(cat "$dir/install.sh")" "mine"
  [[ ! -e $dir/.git ]] || fail "half-made repository left behind"
  assert_contains "$SANDBOX/out" "Could not download ducal into $dir"
}

test_boot_reports_the_installer_failure() {
  fake_ducal_repo "$SANDBOX/repo"
  printf '#!/usr/bin/env bash\nexit 3\n' > "$SANDBOX/repo/install.sh"
  git -C "$SANDBOX/repo" -c user.name=t -c user.email=t@t commit -qam fail
  DUCAL_REPO="$SANDBOX/repo" bash < "$ROOT/boot.sh" >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "3"
}

# ---------------------------------------------------------------- groups
# groups CODE — runs CODE with lib/groups.sh loaded, outside a terminal
groups() { bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/groups.sh'; $1" </dev/null; }

test_groups_parse_validates_and_orders() {
  assert_eq "$(DUCAL_WSL=0 groups 'parse_groups "gnome, terminal"')" "terminal gnome"
  assert_eq "$(DUCAL_WSL=0 groups 'parse_groups all')" "terminal languages desktop-apps gnome system cleanup"
  assert_eq "$(DUCAL_WSL=0 groups 'parse_groups none')" ""
  local err; err=$(DUCAL_WSL=0 groups 'parse_groups terminal,games' 2>&1); local rc=$?
  assert_eq "$rc" "1"
  [[ $err == *"Unknown group: games"* ]] || fail "unknown group message: $err"
}

test_groups_on_wsl_only_offer_the_terminal_ones() {
  assert_eq "$(DUCAL_WSL=1 groups 'available_groups')" "terminal languages"
  local err; err=$(DUCAL_WSL=1 groups 'parse_groups terminal,gnome,languages' 2>"$SANDBOX/err")
  assert_eq "$err" "terminal languages"
  assert_contains "$SANDBOX/err" "gnome is not available on WSL"
}

test_groups_profiles() {
  assert_eq "$(DUCAL_WSL=0 groups 'profile_groups desktop')" "terminal desktop-apps gnome"
  assert_eq "$(DUCAL_WSL=0 groups 'profile_groups dev')" "terminal languages"
  DUCAL_WSL=0 groups 'profile_groups gaming' >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "1"
}

test_groups_resolve_without_a_terminal() {
  assert_eq "$(DUCAL_WSL=0 groups 'resolve_groups')" "terminal desktop-apps gnome" "desktop default"
  assert_eq "$(DUCAL_WSL=1 groups 'resolve_groups')" "terminal languages" "WSL default"
  assert_eq "$(DUCAL_WSL=0 DUCAL_PROFILE=dev groups 'resolve_groups')" "terminal languages"
  assert_eq "$(DUCAL_WSL=0 DUCAL_PROFILE=dev DUCAL_GROUPS=terminal,system groups 'resolve_groups')" "terminal system" "DUCAL_GROUPS wins"
}

# whiptail stub: logs its arguments, answers with $SANDBOX/picked on stderr (cancels without it)
stub_whiptail() {
  printf '#!/usr/bin/env bash\necho "whiptail $*" >> "$STUB_LOG"\n[[ -f "%s/picked" ]] || exit 1\ncat "%s/picked" >&2\n' "$SANDBOX" "$SANDBOX" > "$SANDBOX/stubs/whiptail"
  chmod +x "$SANDBOX/stubs/whiptail"
}

test_groups_menu_uses_a_checklist() {
  stub_whiptail
  printf 'terminal\nlanguages\n' > "$SANDBOX/picked"
  assert_eq "$(DUCAL_WSL=0 groups 'menu_groups')" "terminal languages"
  assert_contains "$STUB_LOG" "--checklist"
  assert_contains "$STUB_LOG" "desktop-apps"
  # WSL: only the terminal groups are offered
  : > "$STUB_LOG"
  DUCAL_WSL=1 groups 'menu_groups' >/dev/null
  assert_not_contains "$STUB_LOG" "gnome"
  assert_contains "$STUB_LOG" "languages"
}

test_groups_menus_offer_everything_first() {
  stub_whiptail
  printf 'all\n' > "$SANDBOX/picked"
  assert_eq "$(DUCAL_WSL=0 groups 'menu_groups')" "terminal languages desktop-apps gnome system cleanup"
  assert_eq "$(DUCAL_WSL=1 groups 'menu_groups')" "terminal languages" "WSL: everything it offers"
  assert_eq "$(groups 'menu_items languages')" "node go rust docker"
  # "all" is the first entry of the checklist
  grep -qE -- '--checklist .* [0-9]+ all Everything below ' "$STUB_LOG" || fail "all is not the first entry: $(head -1 "$STUB_LOG")"
  # ticking all plus some others is still all
  printf 'all\ngo\n' > "$SANDBOX/picked"
  assert_eq "$(groups 'menu_items languages')" "node go rust docker"
}

test_groups_question_fallback_offers_everything_first() {
  local answers
  answers=$(printf 'y\n' | PATH="$SANDBOX/stubs:/usr/bin:/bin" DUCAL_WSL=0 DUCAL_NO_WHIPTAIL=1 \
    bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/groups.sh'; menu_groups" 2>/dev/null)
  assert_eq "$answers" "terminal languages desktop-apps gnome system cleanup"
}

test_groups_menu_cancel_aborts() {
  stub_whiptail
  DUCAL_WSL=0 groups 'menu_groups' >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "1"
}

test_groups_items_menu_picks_extras() {
  stub_whiptail
  printf 'node\nrust\n' > "$SANDBOX/picked"
  assert_eq "$(groups 'menu_items languages')" "node rust"
  assert_contains "$STUB_LOG" "docker"
}

test_groups_menu_falls_back_to_questions_without_whiptail() {
  local answers
  answers=$(printf 'n\ny\nn\nn\nn\nn\nn\n' | PATH="$SANDBOX/stubs:/usr/bin:/bin" DUCAL_WSL=0 DUCAL_NO_WHIPTAIL=1 \
    bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/groups.sh'; menu_groups" 2>/dev/null)
  assert_eq "$answers" "terminal"
}

# ---------------------------------------------------------------- apps
# Stubs for package tools: sudo runs the command, apt-get/curl only log.
stub_package_tools() {
  local s="$SANDBOX/stubs"
  printf '#!/usr/bin/env bash\n"$@"\n' > "$s/sudo"
  printf '#!/usr/bin/env bash\necho "apt-get $*" >> "$STUB_LOG"\n' > "$s/apt-get"
  printf '#!/usr/bin/env bash\necho "curl $*" >> "$STUB_LOG"\nexit 1\n' > "$s/curl"
  # dpkg-query reports only the packages listed in $SANDBOX/installed as installed
  printf '#!/usr/bin/env bash\npkg="${@: -1}"\ngrep -qx "$pkg" "%s/installed" && echo "install ok installed" || exit 1\n' "$SANDBOX" > "$s/dpkg-query"
  # apt-cache: no candidate for packages in $SANDBOX/no-candidate, nor for those
  # in $SANDBOX/stale-lists until `apt-get update` ran
  cat > "$s/apt-cache" <<EOF
#!/usr/bin/env bash
pkg="\${@: -1}"
if grep -qx "\$pkg" "$SANDBOX/no-candidate" 2>/dev/null ||
  { grep -qx "\$pkg" "$SANDBOX/stale-lists" 2>/dev/null && ! grep -q "apt-get update" "\$STUB_LOG"; }; then
  version="(none)"
else
  version=1.0
fi
# Like the real one: localized unless LC_ALL=C, and a long version table after
# the candidate (a reader that stops early makes it fail with SIGPIPE)
label=Candidate; [[ \${LC_ALL:-} == C ]] || label=Candidato
printf '%s:\\n  Installed: (none)\\n  %s: %s\\n  Version table:\\n' "\$pkg" "\$label" "\$version"
seq 1 50000
EOF
  chmod +x "$s"/*
  : > "$SANDBOX/installed"
}

# Fake an installed command so its installer is skipped.
fake_cmd() { printf '#!/usr/bin/env bash\n' > "$SANDBOX/stubs/$1"; chmod +x "$SANDBOX/stubs/$1"; }

test_apt_install_only_installs_missing_packages() {
  stub_package_tools
  echo "git" > "$SANDBOX/installed"
  bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/apps.sh'; apt_install git btop" >/dev/null 2>&1
  assert_contains "$STUB_LOG" "apt-get install -y btop"
  assert_not_contains "$STUB_LOG" "install -y git"
}

# A newer Ubuntu may drop a package: skip it with a warning, install the rest
test_apt_install_skips_a_package_this_release_does_not_have() {
  stub_package_tools
  echo "gtk2-engines-murrine" > "$SANDBOX/no-candidate"
  # pipefail, as in install.sh
  bash -o pipefail -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/apps.sh'; apt_install btop gtk2-engines-murrine" >/dev/null 2>"$SANDBOX/err"; local rc=$?
  assert_eq "$rc" "0"
  assert_contains "$STUB_LOG" "apt-get install -y btop"
  assert_not_contains "$STUB_LOG" "gtk2-engines-murrine"
  assert_contains "$SANDBOX/err" "gtk2-engines-murrine is not available on this release, skipping it"
  assert_eq "$(grep -c 'apt-get update' "$STUB_LOG")" "1" "lists refreshed once before giving up"
}

# Old package lists are not a missing package: refresh them, then install
test_apt_install_refreshes_stale_lists_before_skipping() {
  stub_package_tools
  printf 'btop\nfish\n' > "$SANDBOX/stale-lists"
  bash -o pipefail -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/apps.sh'; apt_install btop fish" >/dev/null 2>"$SANDBOX/err"; local rc=$?
  assert_eq "$rc" "0"
  assert_eq "$(grep -c 'apt-get update' "$STUB_LOG")" "1"
  assert_contains "$STUB_LOG" "apt-get install -y btop fish"
  assert_not_contains "$SANDBOX/err" "skipping"
}

# Docker publishes a new Ubuntu release months later: use the 24.04 repository meanwhile
test_docker_repo_falls_back_to_noble_for_an_unpublished_release() {
  mkdir -p "$SANDBOX/root/etc"
  printf 'ID=ubuntu\nVERSION_CODENAME=zesty2\n' > "$SANDBOX/root/etc/os-release"
  cat > "$SANDBOX/stubs/curl" <<'EOF'
#!/usr/bin/env bash
echo "curl $*" >> "$STUB_LOG"
[[ ${@: -1} == */dists/questing/Release ]] # only questing is published
EOF
  chmod +x "$SANDBOX/stubs/curl"
  local out
  out=$(DUCAL_SYSROOT="$SANDBOX/root" bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/apps.sh'; docker_repo_codename" 2>"$SANDBOX/err")
  assert_eq "$out" "noble"
  assert_contains "$SANDBOX/err" "Docker has no packages for Ubuntu zesty2 yet, using the 24.04 (noble) ones"
  printf 'ID=ubuntu\nVERSION_CODENAME=questing\n' > "$SANDBOX/root/etc/os-release"
  out=$(DUCAL_SYSROOT="$SANDBOX/root" bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/apps.sh'; docker_repo_codename" 2>/dev/null)
  assert_eq "$out" "questing"
  assert_contains "$STUB_LOG" "https://download.docker.com/linux/ubuntu/dists/questing/Release"
}

test_apt_install_does_nothing_when_all_installed() {
  stub_package_tools
  printf 'git\nbtop\n' > "$SANDBOX/installed"
  bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/apps.sh'; apt_install git btop" >/dev/null 2>&1
  assert_not_contains "$STUB_LOG" "apt-get"
}

test_parse_extras_accepts_known_list_all_and_none() {
  local out
  out=$(bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/apps.sh'; parse_extras 'chrome, code'")
  assert_eq "$out" "chrome code"
  out=$(bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/apps.sh'; parse_extras all")
  assert_eq "$out" "chrome code docker go rust node steam discord"
  out=$(bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/apps.sh'; parse_extras none")
  assert_eq "$out" ""
}

test_parse_extras_rejects_unknown_names() {
  local err
  err=$(bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/apps.sh'; parse_extras 'chrome,nope'" 2>&1); local rc=$?
  assert_eq "$rc" "1"
  [[ $err == *"Unknown extra: nope"* ]] || fail "stderr: $err"
}

stub_lazygit_install() {
  stub_package_tools
  printf '%s\n' git curl unzip build-essential fish btop ripgrep fd-find gh fzf > "$SANDBOX/installed"
  for c in nvim starship yazi ya fd claude opencode engram gentle-ai codegraph; do fake_cmd "$c"; done
  stub_installed_node
  printf '#!/usr/bin/env bash\necho "lazygit fixture"\n' > "$SANDBOX/lazygit"
  chmod +x "$SANDBOX/lazygit"
  tar -czf "$SANDBOX/lazygit.tar.gz" -C "$SANDBOX" lazygit
  export LAZYGIT_FIXTURE="$SANDBOX/lazygit.tar.gz"
  cat > "$SANDBOX/stubs/curl" <<'EOF'
#!/usr/bin/env bash
echo "curl $*" >> "$STUB_LOG"
case "${@: -1}" in
  https://github.com/jesseduffield/lazygit/releases/latest)
    if [[ ${LAZYGIT_RELEASE_BLOCKED:-0} == 1 ]]; then
      echo "curl: (22) The requested URL returned error: 403" >&2
      exit 22
    fi
    printf '%s' https://github.com/jesseduffield/lazygit/releases/tag/v0.66.3 ;;
  https://github.com/jesseduffield/lazygit/releases/download/v0.66.3/lazygit_0.66.3_linux_x86_64.tar.gz)
    cp "$LAZYGIT_FIXTURE" "${@: -2:1}" ;;
  *) echo "curl: (22) The requested URL returned error: 403" >&2; exit 22 ;;
esac
EOF
}

test_apps_installs_lazygit_without_github_api_and_skips_it_on_rerun() {
  stub_lazygit_install
  PATH="$SANDBOX/stubs:/usr/bin:/bin" DUCAL_GROUPS_SELECTED=terminal DUCAL_EXTRAS=none \
    "$ROOT/install.sh" --only apps >"$SANDBOX/out" 2>"$SANDBOX/err"
  assert_eq "$?" "0"
  assert_contains "$SANDBOX/out" "Terminal tools ready"
  assert_eq "$("$HOME/.local/bin/lazygit")" "lazygit fixture"
  assert_contains "$STUB_LOG" "lazygit_0.66.3_linux_x86_64.tar.gz"
  assert_not_contains "$STUB_LOG" "api.github.com"

  : > "$STUB_LOG"
  PATH="$SANDBOX/stubs:/usr/bin:/bin" DUCAL_GROUPS_SELECTED=terminal DUCAL_EXTRAS=none \
    "$ROOT/install.sh" --only apps >"$SANDBOX/out" 2>"$SANDBOX/err"
  assert_eq "$?" "0"
  assert_eq "$("$HOME/.local/bin/lazygit")" "lazygit fixture"
  assert_not_contains "$STUB_LOG" "curl"
}

test_apps_reports_lazygit_release_failure_without_downloading_an_empty_url() {
  stub_lazygit_install
  PATH="$SANDBOX/stubs:/usr/bin:/bin" DUCAL_GROUPS_SELECTED=terminal DUCAL_EXTRAS=none LAZYGIT_RELEASE_BLOCKED=1 \
    "$ROOT/install.sh" --only apps >"$SANDBOX/out" 2>"$SANDBOX/err"
  assert_eq "$?" "1"
  assert_contains "$SANDBOX/err" "403"
  assert_contains "$SANDBOX/err" "Could not resolve the latest Lazygit release"
  assert_eq "$(grep -c '^curl ' "$STUB_LOG")" "1"
  [[ ! -e $HOME/.local/bin/lazygit ]] || fail "Lazygit was installed despite release lookup failure"
}

test_apps_rejects_invalid_lazygit_release_redirects() {
  stub_lazygit_install
  local releases=https://github.com/jesseduffield/lazygit/releases target
  local -x LAZYGIT_REDIRECT
  cat > "$SANDBOX/stubs/curl" <<'EOF'
#!/usr/bin/env bash
printf '<%s>\n' "${@: -1}" >> "$STUB_LOG"
printf '%s' "$LAZYGIT_REDIRECT"
EOF
  for target in '' "$releases/latest" \
    'https://example.invalid/jesseduffield/lazygit/releases/tag/v12.34.56' \
    "$releases/tag/v12.34.56-rc.1"; do
    LAZYGIT_REDIRECT=$target
    : > "$STUB_LOG"
    PATH="$SANDBOX/stubs:/usr/bin:/bin" DUCAL_GROUPS_SELECTED=terminal DUCAL_EXTRAS=none \
      "$ROOT/install.sh" --only apps >"$SANDBOX/out" 2>"$SANDBOX/err"
    assert_eq "$?" "1"
    assert_contains "$SANDBOX/err" "Unexpected Lazygit release URL: $target"
    assert_eq "$(cat "$STUB_LOG")" "<$releases/latest>"
    [[ ! -e $HOME/.local/bin/lazygit ]] || fail "Lazygit was installed despite an invalid redirect"
  done
}

# The .deb needs a newer glibc than Ubuntu 22.04 has: the static musl build runs anywhere
test_yazi_installs_the_static_build_not_the_deb() {
  stub_package_tools
  PATH="$SANDBOX/stubs:/usr/bin:/bin" bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/apps.sh'; install_yazi" >/dev/null 2>&1
  assert_contains "$STUB_LOG" "yazi-x86_64-unknown-linux-musl.zip"
  assert_not_contains "$STUB_LOG" "yazi.deb"
  assert_not_contains "$STUB_LOG" "api.github.com/repos/sxyazi"
}

test_apps_module_skips_tools_already_installed() {
  stub_package_tools
  printf '%s\n' git curl unzip fontconfig build-essential fish btop ripgrep fd-find gh fzf > "$SANDBOX/installed"
  for c in kitty nvim starship lazygit yazi ya fd claude opencode engram gentle-ai codegraph; do fake_cmd "$c"; done
  stub_installed_node
  mkdir -p "$HOME/.local/share/fonts/JetBrainsMonoNerd"
  DUCAL_EXTRAS=none "$ROOT/install.sh" --only apps >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_not_contains "$STUB_LOG" "curl"
  assert_not_contains "$STUB_LOG" "apt-get install"
}

# On a fresh system ~/.local/bin is not on PATH until the next login: what the
# installer puts there must still be found (ya right after yazi, reruns skip tools)
test_installer_finds_tools_in_local_bin() {
  stub_package_tools
  printf '%s\n' git curl unzip build-essential fish btop ripgrep fd-find gh fzf > "$SANDBOX/installed"
  mkdir -p "$HOME/.local/bin"
  stub_installed_node
  for c in nvim starship lazygit yazi ya fd claude opencode engram gentle-ai codegraph; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "$STUB_LOG"\n' "$c" > "$HOME/.local/bin/$c"
    chmod +x "$HOME/.local/bin/$c"
  done
  PATH="$SANDBOX/stubs:/usr/bin:/bin" DUCAL_GROUPS_SELECTED="terminal" DUCAL_EXTRAS=none \
    "$ROOT/install.sh" --only apps >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_not_contains "$STUB_LOG" "curl"
  assert_contains "$STUB_LOG" "ya pkg add BennyOe/tokyo-night"
}

test_apps_module_installs_only_the_chosen_groups() {
  stub_package_tools
  printf '%s\n' git curl unzip build-essential fish btop ripgrep fd-find gh fzf > "$SANDBOX/installed"
  for c in nvim starship lazygit yazi ya fd claude opencode engram gentle-ai codegraph; do fake_cmd "$c"; done
  stub_installed_node
  # terminal only: no kitty, no Nerd Font (and their packages)
  DUCAL_GROUPS_SELECTED="terminal" DUCAL_EXTRAS=none "$ROOT/install.sh" --only apps >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_not_contains "$STUB_LOG" "kovidgoyal"
  assert_not_contains "$STUB_LOG" "nerd-fonts"
  assert_not_contains "$STUB_LOG" "fontconfig"
  # desktop apps only: kitty and the font, no terminal tools
  : > "$STUB_LOG"
  # keep any real kitty on the host PATH out of the sandbox
  PATH="$SANDBOX/stubs:/usr/bin:/bin" DUCAL_GROUPS_SELECTED="desktop-apps" DUCAL_EXTRAS=none "$ROOT/install.sh" --only apps >/dev/null 2>&1
  assert_contains "$STUB_LOG" "kovidgoyal"
  assert_not_contains "$STUB_LOG" "fish"
}

test_opencode_uses_the_official_installer_without_touching_shell_files() {
  stub_package_tools
  printf '#!/usr/bin/env bash\necho "curl $*" >> "%s"\necho "echo \\"opencode-installer \\$*\\" >> %s; mkdir -p \\$HOME/.opencode/bin; touch \\$HOME/.opencode/bin/opencode"\n' "$STUB_LOG" "$STUB_LOG" > "$SANDBOX/stubs/curl"
  chmod +x "$SANDBOX/stubs/curl"
  PATH="$SANDBOX/stubs:/usr/bin:/bin" bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/apps.sh'; install_opencode" >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_contains "$STUB_LOG" "curl -fsSL https://opencode.ai/install"
  assert_contains "$STUB_LOG" "opencode-installer --no-modify-path"
  assert_link "$HOME/.local/bin/opencode" "$HOME/.opencode/bin/opencode"
}

test_opencode_is_skipped_when_already_installed() {
  stub_package_tools
  fake_cmd opencode
  bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/apps.sh'; install_opencode" >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_not_contains "$STUB_LOG" "curl"
}

test_desktop_modules_skip_when_their_group_is_not_chosen() {
  local m rc
  for m in gnome assets system cleanup; do
    : > "$STUB_LOG"
    PATH="$SANDBOX/stubs:/usr/bin:/bin" DUCAL_GROUPS_SELECTED="terminal languages" DUCAL_SYSTEM=yes DUCAL_CLEANUP=all \
      "$ROOT/install.sh" --only "$m" >/dev/null 2>&1; rc=$?
    assert_eq "$rc" "0" "$m"
    [[ ! -s $STUB_LOG ]] || fail "$m ran: $(head -3 "$STUB_LOG")"
  done
}

test_config_module_for_the_terminal_only() {
  DUCAL_GROUPS_SELECTED="terminal languages" "$ROOT/install.sh" --only config >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_link "$HOME/.config/fish/config.fish" "$ROOT/config/fish/config.fish"
  assert_link "$HOME/.config/nvim" "$ROOT/config/nvim"
  [[ ! -e $HOME/.config/kitty/kitty.conf ]] || fail "kitty.conf linked without desktop-apps"
  [[ ! -e $HOME/.config/gtk-4.0/gtk.css ]] || fail "gtk.css seeded without gnome"
  # without the GNOME group nothing else applies the default theme: config does
  assert_link "$HOME/.config/starship.toml" "$ROOT/themes/tokyo-night/starship.toml"
  assert_eq "$(cat "$HOME/.config/ducal/current")" "tokyo-night"
}

test_selection_sets_the_answers_for_every_module() {
  local out
  out=$(DUCAL_WSL=0 DUCAL_GROUPS=terminal,languages,system groups 'select_install && echo "$DUCAL_GROUPS_SELECTED|$DUCAL_EXTRAS|$DUCAL_SYSTEM|$DUCAL_CLEANUP"')
  assert_eq "$out" "terminal languages system|none|yes|none"
  out=$(DUCAL_WSL=0 DUCAL_GROUPS=terminal,cleanup DUCAL_EXTRAS=go groups 'select_install && echo "$DUCAL_GROUPS_SELECTED|$DUCAL_EXTRAS|$DUCAL_SYSTEM|${DUCAL_CLEANUP:-ask}"')
  assert_eq "$out" "terminal cleanup|go|no|ask" "explicit answers win; cleanup still asks which"
}

test_selection_asks_for_the_items_of_the_chosen_groups() {
  stub_whiptail
  printf 'node\n' > "$SANDBOX/picked"
  # stdin is not a terminal here, so force the item menu
  out=$(DUCAL_WSL=0 DUCAL_GROUPS=terminal,languages DUCAL_ASK_ITEMS=1 groups 'select_install && echo "$DUCAL_EXTRAS"')
  assert_eq "$out" "node"
  assert_contains "$STUB_LOG" "docker"
  assert_not_contains "$STUB_LOG" "chrome"
}

test_explicit_system_and_cleanup_answers_still_apply() {
  local out
  out=$(DUCAL_SYSTEM=yes DUCAL_CLEANUP=apps DUCAL_WSL=0 groups 'select_install; echo "$DUCAL_SYSTEM|$DUCAL_CLEANUP|$(group_on system && echo on)|$(group_on cleanup && echo on)"' 2>/dev/null)
  assert_eq "$out" "yes|apps|on|on"
}

test_default_run_without_answers_skips_system_and_cleanup() {
  local out
  out=$(DUCAL_WSL=0 groups 'select_install; echo "$DUCAL_GROUPS_SELECTED|$DUCAL_SYSTEM|$DUCAL_CLEANUP|$DUCAL_EXTRAS"' 2>/dev/null)
  assert_eq "$out" "terminal desktop-apps gnome|no|none|none"
}

test_false_group_does_not_abort_a_sourced_module() {
  local out
  out=$(bash -c "set -euo pipefail; DUCAL_ROOT='$ROOT'; source '$ROOT/lib/common.sh'; source '$ROOT/lib/groups.sh'; DUCAL_GROUPS_SELECTED=''; (source '$ROOT/install/50-system.sh'); echo rc=\$?" 2>/dev/null | tail -1)
  assert_eq "$out" "rc=0"
}

test_wsl_drops_desktop_extras_with_a_warning() {
  local out
  out=$(DUCAL_WSL=1 DUCAL_EXTRAS=chrome,go,steam groups 'select_install; echo "$DUCAL_EXTRAS"' 2>"$SANDBOX/err")
  assert_eq "$out" "go"
  assert_contains "$SANDBOX/err" "chrome is not available on WSL"
  assert_eq "$(DUCAL_WSL=1 DUCAL_EXTRAS=all groups 'select_install; echo "$DUCAL_EXTRAS"' 2>/dev/null)" "node,go,rust,docker"
}

test_config_module_does_not_theme_the_terminal_when_it_is_not_chosen() {
  DUCAL_GROUPS_SELECTED="languages" "$ROOT/install.sh" --only config >/dev/null 2>&1
  [[ ! -e $HOME/.config/starship.toml ]] || fail "terminal themed without the terminal group"
}

test_install_rejects_an_unknown_profile() {
  local err; err=$("$ROOT/install.sh" --profile gaming 2>&1); local rc=$?
  assert_eq "$rc" "1"
  [[ $err == *"Unknown profile: gaming"* ]] || fail "message: $err"
}

test_claude_is_skipped_when_already_installed() {
  stub_package_tools
  fake_cmd claude
  bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/apps.sh'; install_claude" >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_not_contains "$STUB_LOG" "curl"
}

test_claude_uses_the_official_installer_when_missing() {
  stub_package_tools
  # The installer script served by the curl stub only records that it ran
  printf '#!/usr/bin/env bash\necho "curl $*" >> "%s"\necho "echo claude-installer-ran >> %s"\n' "$STUB_LOG" "$STUB_LOG" > "$SANDBOX/stubs/curl"
  chmod +x "$SANDBOX/stubs/curl"
  # Keep any real claude on the host PATH out of the sandbox
  PATH="$SANDBOX/stubs:/usr/bin:/bin" bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/apps.sh'; install_claude" >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_contains "$STUB_LOG" "curl -fsSL https://claude.ai/install.sh"
  assert_contains "$STUB_LOG" "claude-installer-ran"
}

# Stub fnm binary at $1 that logs its calls.
write_fnm_stub() {
  mkdir -p "$(dirname "$1")"
  printf '#!/usr/bin/env bash\necho "fnm $*" >> "%s"\n' "$STUB_LOG" > "$1"
  chmod +x "$1"
}

test_node_extra_skips_existing_fnm_and_exposes_node_to_the_session() {
  stub_package_tools
  local fnm_dir="$HOME/.local/share/fnm"
  write_fnm_stub "$fnm_dir/fnm"
  mkdir -p "$fnm_dir/aliases/default/bin"
  bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/apps.sh'; install_extra_node" >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_not_contains "$STUB_LOG" "curl"
  assert_not_contains "$STUB_LOG" "fnm install"
  # Non-interactive programs (editors, MCP servers, AI agents) get Node from the session environment
  assert_contains "$HOME/.config/environment.d/60-ducal-node.conf" 'PATH=${HOME}/.local/share/fnm/aliases/default/bin:${PATH}'
}

test_node_extra_installs_the_claude_status_line_tool() {
  stub_package_tools
  local bin="$HOME/.local/share/fnm/aliases/default/bin"
  write_fnm_stub "$HOME/.local/share/fnm/fnm"
  mkdir -p "$bin"
  printf '#!/usr/bin/env bash\necho "npm $*" >> "%s"\n' "$STUB_LOG" > "$bin/npm"; chmod +x "$bin/npm"
  bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/apps.sh'; install_extra_node" >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_contains "$STUB_LOG" "npm install -g ccstatusline@2.2.34"
  # already installed: not reinstalled
  : > "$STUB_LOG"; printf '#!/usr/bin/env bash\n' > "$bin/ccstatusline"; chmod +x "$bin/ccstatusline"
  bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/apps.sh'; install_extra_node" >/dev/null 2>&1
  assert_not_contains "$STUB_LOG" "npm install"
}

# An fnm Node with ccstatusline already installed, so install_extra_node does nothing.
stub_installed_node() {
  local bin="$HOME/.local/share/fnm/aliases/default/bin"
  write_fnm_stub "$HOME/.local/share/fnm/fnm"
  mkdir -p "$bin"
  printf '#!/usr/bin/env bash\necho "npm $*" >> "%s"\n' "$STUB_LOG" > "$bin/npm"
  printf '#!/usr/bin/env bash\n' > "$bin/ccstatusline"
  chmod +x "$bin/npm" "$bin/ccstatusline"
}

# claude stub: logs calls; `mcp get NAME` succeeds and `plugin list` shows the
# plugin only when NAME is listed in $SANDBOX/claude-has.
stub_claude_cli() {
  : > "$SANDBOX/claude-has"
  cat > "$SANDBOX/stubs/claude" <<EOF
#!/usr/bin/env bash
echo "claude \$*" >> "\$STUB_LOG"
case "\$1 \$2" in
  "mcp get") grep -qx "\$3" "$SANDBOX/claude-has" ;;
  "plugin list") cat "$SANDBOX/claude-has" ;;
esac
EOF
  chmod +x "$SANDBOX/stubs/claude"
}

# curl stub serving the latest release of the Gentleman-Programming tools
stub_gentleman_releases() {
  local name
  for name in engram gentle-ai; do
    mkdir -p "$SANDBOX/rel-$name"
    printf '#!/usr/bin/env bash\necho "%s fixture"\n' "$name" > "$SANDBOX/rel-$name/$name"
    chmod +x "$SANDBOX/rel-$name/$name"
    tar -czf "$SANDBOX/$name.tar.gz" -C "$SANDBOX/rel-$name" "$name"
  done
  cat > "$SANDBOX/stubs/curl" <<EOF
#!/usr/bin/env bash
echo "curl \$*" >> "\$STUB_LOG"
r=https://github.com/Gentleman-Programming
case "\${@: -1}" in
  \$r/engram/releases/latest) printf '%s' \$r/engram/releases/tag/v3.7.2 ;;
  \$r/gentle-ai/releases/latest) printf '%s' \$r/gentle-ai/releases/tag/v5.0.0 ;;
  \$r/engram/releases/download/v3.7.2/engram_3.7.2_linux_amd64.tar.gz) cp "$SANDBOX/engram.tar.gz" "\${@: -2:1}" ;;
  \$r/gentle-ai/releases/download/v5.0.0/gentle-ai_5.0.0_linux_amd64.tar.gz) cp "$SANDBOX/gentle-ai.tar.gz" "\${@: -2:1}" ;;
  *) exit 22 ;;
esac
EOF
  chmod +x "$SANDBOX/stubs/curl"
}

test_claude_setup_installs_tools_plugins_and_mcp_servers() {
  stub_package_tools
  stub_installed_node
  stub_claude_cli
  stub_gentleman_releases
  PATH="$SANDBOX/stubs:/usr/bin:/bin" bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/apps.sh'; setup_claude_code" >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_eq "$("$HOME/.local/bin/engram")" "engram fixture"
  assert_eq "$("$HOME/.local/bin/gentle-ai")" "gentle-ai fixture"
  assert_contains "$STUB_LOG" "npm install -g @colbymchenry/codegraph@1.6.3"
  assert_contains "$STUB_LOG" "claude plugin marketplace add Gentleman-Programming/engram"
  assert_contains "$STUB_LOG" "claude plugin install -s user engram@engram"
  assert_contains "$STUB_LOG" "claude plugin marketplace add warpdotdev/claude-code-warp"
  assert_contains "$STUB_LOG" "claude plugin install -s user warp@claude-code-warp"
  assert_contains "$STUB_LOG" "claude mcp add -s user codegraph -- codegraph serve --mcp"
  assert_contains "$STUB_LOG" "claude mcp add -s user context7 -- npx -y --package=@upstash/context7-mcp@2.2.5 -- context7-mcp"
  assert_contains "$STUB_LOG" "claude mcp add -s user engram -- $HOME/.local/bin/engram mcp --tools=agent"
  # without STITCH_API_KEY, stitch gets a placeholder key to replace later
  assert_contains "$STUB_LOG" "claude mcp add -s user stitch --transport http https://stitch.googleapis.com/mcp --header X-Goog-Api-Key: YOUR_STITCH_API_KEY"
}

test_claude_setup_adds_stitch_with_an_api_key_and_skips_what_exists() {
  stub_package_tools
  stub_installed_node
  stub_claude_cli
  for c in engram gentle-ai codegraph; do fake_cmd "$c"; done
  printf '%s\n' engram@engram warp@claude-code-warp codegraph context7 engram > "$SANDBOX/claude-has"
  PATH="$SANDBOX/stubs:/usr/bin:/bin" STITCH_API_KEY=k123 bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/apps.sh'; setup_claude_code" >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_not_contains "$STUB_LOG" "curl"
  assert_not_contains "$STUB_LOG" "npm install"
  assert_not_contains "$STUB_LOG" "plugin install"
  assert_not_contains "$STUB_LOG" "mcp add -s user codegraph"
  assert_contains "$STUB_LOG" "claude mcp add -s user stitch --transport http https://stitch.googleapis.com/mcp --header X-Goog-Api-Key: k123"
}

test_claude_setup_keeps_an_existing_stitch_server() {
  stub_package_tools
  stub_installed_node
  stub_claude_cli
  for c in engram gentle-ai codegraph; do fake_cmd "$c"; done
  echo stitch > "$SANDBOX/claude-has"
  PATH="$SANDBOX/stubs:/usr/bin:/bin" STITCH_API_KEY=k123 bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/apps.sh'; setup_claude_code" >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_not_contains "$STUB_LOG" "mcp add -s user stitch"
}

test_claude_setup_warns_and_continues_when_claude_is_missing() {
  stub_package_tools
  local err
  err=$(PATH="$SANDBOX/stubs:/usr/bin:/bin" bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/apps.sh'; setup_claude_code" 2>&1 >/dev/null); local rc=$?
  assert_eq "$rc" "0"
  [[ $err == *"Claude Code CLI not found"* ]] || fail "message: $err"
}

test_node_extra_installs_fnm_and_lts_when_missing() {
  stub_package_tools
  local fnm_dir="$HOME/.local/share/fnm"
  # The fnm installer script (served by the curl stub) drops a stub fnm binary
  {
    echo "$(declare -f write_fnm_stub)"
    echo "STUB_LOG='$STUB_LOG'; write_fnm_stub '$fnm_dir/fnm'"
  } > "$SANDBOX/fnm-install.sh"
  printf '#!/usr/bin/env bash\necho "curl $*" >> "%s"\ncat "%s"\n' "$STUB_LOG" "$SANDBOX/fnm-install.sh" > "$SANDBOX/stubs/curl"
  chmod +x "$SANDBOX/stubs/curl"
  bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/apps.sh'; install_extra_node" >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_contains "$STUB_LOG" "curl -fsSL https://fnm.vercel.app/install"
  assert_contains "$STUB_LOG" "fnm install --lts"
  assert_contains "$STUB_LOG" "fnm default lts-latest"
  assert_contains "$HOME/.config/environment.d/60-ducal-node.conf" 'aliases/default/bin'
}

test_theme_change_leaves_no_backups_of_ducals_own_links() {
  "$ROOT/bin/ducal" theme tokyo-night >/dev/null 2>&1
  rm "$HOME/.config/starship.toml"; ln -s "$HOME/dotfiles/starship.toml" "$HOME/.config/starship.toml"
  "$ROOT/bin/ducal" theme gruvbox >/dev/null 2>&1
  "$ROOT/bin/ducal" theme nord >/dev/null 2>&1; assert_eq "$?" "0"
  assert_link "$HOME/.config/kitty/current-theme.conf" "$ROOT/themes/nord/kitty.conf"
  assert_link "$HOME/.config/starship.toml" "$ROOT/themes/nord/starship.toml"
  # only your own link is kept, even when it points nowhere
  assert_eq "$(find "$HOME" -name '*.ducal-backup-*' | wc -l)" "1"
  assert_link "$(find "$HOME" -name 'starship.toml.ducal-backup-*')" "$HOME/dotfiles/starship.toml"
}

# fake_forge_style — Forge with its own colors
fake_forge_style() {
  local ext="$HOME/.local/share/gnome-shell/extensions/forge@jmmaranan.com"
  FORGE_CSS="$HOME/.config/forge/stylesheet/forge/stylesheet.css"
  mkdir -p "$ext/lib/shared"
  echo '    this.cssTag = 41;' > "$ext/lib/shared/theme.js"
  cat > "$ext/stylesheet.css" <<'EOF'
.tiled {
  color: rgba(236, 94, 94, 1);
  border-width: 3px;
}
.window-tiled-border {
  border-color: rgba(236, 94, 94, 1);
}
.window-stacked-border {
  border-color: rgba(247, 162, 43, 1);
}
.window-floated-border {
  border-color: rgba(180, 167, 214, 1);
}
.window-tilepreview-tiled {
  background-color: rgba(236, 94, 94, 0.3);
}
EOF
}

test_theme_colors_the_border_of_the_active_window() {
  fake_forge_style
  local p=/org/gnome/shell/extensions/forge
  "$ROOT/bin/ducal" theme tokyo-night >/dev/null 2>&1; assert_eq "$?" "0"
  assert_eq "$(grep -c 'rgba(122, 162, 247, 1)' "$FORGE_CSS")" "3" "tiled and floating"
  assert_contains "$FORGE_CSS" "rgba(122, 162, 247, 0.3)"
  # Forge's other layouts keep the color that tells them apart
  assert_contains "$FORGE_CSS" "rgba(247, 162, 43, 1)"
  # Forge reads it now, and does not go back to its own at its first start
  assert_contains "$STUB_LOG" "dconf write $p/css-updated '"
  assert_contains "$STUB_LOG" "dconf write $p/css-last-update uint32 41"
  "$ROOT/bin/ducal" theme gruvbox >/dev/null 2>&1
  assert_eq "$(grep -c 'rgba(125, 174, 163, ' "$FORGE_CSS")" "4" "the next theme replaces it"
  assert_eq "$(ls "$(dirname "$FORGE_CSS")")" "stylesheet.css"
}

test_theme_keeps_the_border_color_you_chose() {
  fake_forge_style
  mkdir -p "$(dirname "$FORGE_CSS")" "$HOME/dotfiles"
  printf '.window-tiled-border {\n  border-color: rgba(1, 2, 3, 1);\n  border-width: 7px;\n}\n' > "$HOME/dotfiles/forge.css"
  cp "$HOME/dotfiles/forge.css" "$SANDBOX/before"
  ln -s "$HOME/dotfiles/forge.css" "$FORGE_CSS"
  "$ROOT/bin/ducal" theme gruvbox >/dev/null 2>&1; assert_eq "$?" "0"
  cmp -s "$HOME/dotfiles/forge.css" "$SANDBOX/before" || fail "your colors changed"
  assert_link "$FORGE_CSS" "$HOME/dotfiles/forge.css"
}

test_theme_without_forge_writes_no_forge_style() {
  "$ROOT/bin/ducal" theme gruvbox >/dev/null 2>&1; assert_eq "$?" "0"
  [[ ! -e $HOME/.config/forge ]] || fail "forge folder created"
  assert_not_contains "$STUB_LOG" "css-updated"
}

test_theme_apply_colors_the_workspace_bar() {
  "$ROOT/bin/ducal" theme gruvbox >/dev/null 2>&1
  local p=/org/gnome/shell/extensions/space-bar/appearance
  assert_contains "$STUB_LOG" "dconf write $p/active-workspace-background-color '#7daea3'"
  assert_contains "$STUB_LOG" "dconf write $p/active-workspace-text-color '#282828'"
  assert_contains "$STUB_LOG" "dconf write $p/inactive-workspace-text-color '#d4be98'"
  assert_contains "$STUB_LOG" "dconf write $p/empty-workspace-text-color '#7c6f64'"
  # Workspaces with windows get a filled chip so they stand out from empty ones
  assert_contains "$STUB_LOG" "dconf write $p/inactive-workspace-background-color '#665c54'"
  assert_contains "$STUB_LOG" "dconf write $p/empty-workspace-background-color 'rgba(0,0,0,0)'"
}

test_keys_shows_the_shortcut_guide() {
  local out
  out=$("$ROOT/bin/ducal" keys); local rc=$?
  assert_eq "$rc" "0"
  local k
  for k in "Super+Q" "Super+Space" "Super+Shift+1" "Ctrl+Alt+L" "Ctrl+Alt+T" "Super+C" "Ctrl+Shift+Enter"; do
    [[ $out == *"$k"* ]] || fail "guide misses $k"
  done
}

test_theme_apply_sets_yazi_flavor() {
  "$ROOT/bin/ducal" theme gruvbox >/dev/null 2>&1
  assert_contains "$HOME/.config/yazi/theme.toml" 'dark = "gruvbox-dark"'
}

# ---------------------------------------------------------------- gnome
# Stateful stubs: installed extensions in $SANDBOX/ext-installed, gsettings
# extension lists in $SANDBOX/enabled and $SANDBOX/disabled.
stub_gnome_tools() {
  local s="$SANDBOX/stubs"
  : > "$SANDBOX/ext-installed"
  echo "['ding@rastersoft.com', 'other@example.com']" > "$SANDBOX/enabled"
  echo "['forge@jmmaranan.com']" > "$SANDBOX/disabled"
  printf '#!/usr/bin/env bash\necho "GNOME Shell 46.0"\n' > "$s/gnome-shell"
  cat > "$s/gnome-extensions" <<EOF
#!/usr/bin/env bash
echo "gnome-extensions \$*" >> "\$STUB_LOG"
[[ \$1 == list ]] && cat "$SANDBOX/ext-installed"
exit 0
EOF
  cat > "$s/gsettings" <<EOF
#!/usr/bin/env bash
echo "gsettings \$*" >> "\$STUB_LOG"
key=\${3:-}
f="$SANDBOX/\${key%-extensions}"
if [[ \$2 == org.gnome.shell && \$key == *-extensions ]]; then
  [[ \$1 == get ]] && cat "\$f"
  [[ \$1 == set ]] && echo "\$4" > "\$f"
fi
if [[ \$1 == get && \$key == toggle-application-view ]]; then
  cat "$SANDBOX/app-view" 2>/dev/null || echo "['<Super>a']"
fi
exit 0
EOF
  cat > "$s/curl" <<'EOF'
#!/usr/bin/env bash
echo "curl $*" >> "$STUB_LOG"
# uuids listed in $SANDBOX/unavailable have no build at all; those in
# $SANDBOX/outdated only have builds for older GNOME Shells (the site still
# answers with one, like extensions.gnome.org does)
for a in "$@"; do [[ $a == *extension-info* ]] && grep -qF "$(sed 's/.*uuid=//; s/&.*//' <<<"$a")" "$(dirname "$STUB_LOG")/unavailable" 2>/dev/null && exit 22; done
for a in "$@"; do
  [[ $a == *extension-info* ]] || continue
  shells='"45": {"pk": 1}, "46": {"pk": 1}'
  grep -qF "$(sed 's/.*uuid=//; s/&.*//' <<<"$a")" "$(dirname "$STUB_LOG")/outdated" 2>/dev/null && shells='"44": {"pk": 1}, "45": {"pk": 1}'
  echo "{\"shell_version_map\": {$shells}, \"download_url\": \"/download-extension/x.shell-extension.zip?version_tag=1\"}"
  exit 0
done
out=""; while [[ $# -gt 0 ]]; do [[ $1 == -o ]] && out=$2; shift; done
[[ -n $out ]] && echo zip > "$out"
exit 0
EOF
  cat > "$s/dconf" <<EOF
#!/usr/bin/env bash
echo "dconf \$*" >> "\$STUB_LOG"
[[ \$1 == load ]] && cat > "$SANDBOX/dconf-loaded"
mkdir -p "$SANDBOX/dconf-db"
[[ \$1 == write ]] && echo "\$3" > "$SANDBOX/dconf-db/\${2//\//_}"
[[ \$1 == read ]] && cat "$SANDBOX/dconf-db/\${2//\//_}" 2>/dev/null
exit 0
EOF
  # Package tools for Ulauncher: sudo only logs, except that installing ulauncher
  # marks ulauncher as installed; apt has no ulauncher when
  # $SANDBOX/no-ulauncher exists
  cat > "$s/sudo" <<EOF
#!/usr/bin/env bash
echo "sudo \$*" >> "\$STUB_LOG"
for p in ulauncher copyq; do
  if [[ \$* == *"install"*\$p* && ! -f "$SANDBOX/no-\$p" ]]; then
    touch "$SANDBOX/\$p-installed"
  fi
done
exit 0
EOF
  # dpkg-query: only ulauncher and copyq, once the stub apt installed them (never
  # the host's packages)
  printf '#!/usr/bin/env bash\n[[ -f "%s/${@: -1}-installed" ]] && echo "install ok installed" || exit 1\n' "$SANDBOX" > "$s/dpkg-query"
  cat > "$s/apt-cache" <<EOF
#!/usr/bin/env bash
[[ -f "$SANDBOX/no-\${@: -1}" ]] && echo "  Candidate: (none)" || echo "  Candidate: 1.0"
EOF
  printf '#!/usr/bin/env bash\necho "systemctl $*" >> "$STUB_LOG"\n' > "$s/systemctl"
  chmod +x "$s"/*
}

test_gnome_module_installs_only_missing_extensions() {
  stub_gnome_tools
  printf 'dash-to-dock@micxgx.gmail.com\nforge@jmmaranan.com\n' > "$SANDBOX/ext-installed"
  "$ROOT/install.sh" --only gnome >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_contains "$STUB_LOG" "uuid=space-bar@luchrioh&shell_version=46"
  assert_contains "$STUB_LOG" "uuid=blur-my-shell@aunetx&shell_version=46"
  assert_not_contains "$STUB_LOG" "uuid=forge@jmmaranan.com"
  assert_not_contains "$STUB_LOG" "uuid=dash-to-dock@micxgx.gmail.com"
  assert_eq "$(grep -c 'gnome-extensions install --force' "$STUB_LOG")" "4" "4 missing extensions"
}

test_gnome_module_enables_ours_and_keeps_user_extensions() {
  stub_gnome_tools
  "$ROOT/install.sh" --only gnome >/dev/null 2>&1
  "$ROOT/install.sh" --only gnome >/dev/null 2>&1
  local enabled disabled
  enabled=$(cat "$SANDBOX/enabled"); disabled=$(cat "$SANDBOX/disabled")
  [[ $enabled == *"'other@example.com'"* ]] || fail "user extension dropped: $enabled"
  [[ $enabled == *"'forge@jmmaranan.com'"* && $enabled == *"'space-bar@luchrioh'"* ]] || fail "missing ours: $enabled"
  [[ $enabled != *ding@rastersoft.com* ]] || fail "ding should be disabled: $enabled"
  assert_eq "$(grep -o 'forge@jmmaranan.com' <<<"$enabled" | wc -l)" "1" "no duplicates after two runs"
  [[ $disabled == *"'ubuntu-dock@ubuntu.com'"* && $disabled == *"'ding@rastersoft.com'"* ]] || fail "disabled: $disabled"
  [[ $disabled != *forge@jmmaranan.com* ]] || fail "forge must leave the disabled list: $disabled"
}

# A new GNOME often comes before every extension supports it: skip, do not stop
test_gnome_module_skips_an_extension_without_a_build() {
  stub_gnome_tools
  echo "space-bar@luchrioh" > "$SANDBOX/unavailable"
  "$ROOT/install.sh" --only gnome >"$SANDBOX/out" 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_contains "$SANDBOX/out" "space-bar@luchrioh is not available for GNOME Shell 46, skipping it"
  assert_contains "$SANDBOX/out" "Desktop settings applied"
  assert_eq "$(grep -c 'gnome-extensions install --force' "$STUB_LOG")" "5" "the other 5 extensions"
  [[ $(cat "$SANDBOX/enabled") != *search-light* ]] || fail "enabled: $(cat "$SANDBOX/enabled")"
}

# extensions.gnome.org answers with the newest build even when it does not support
# this GNOME Shell: GNOME then never loads it (Search Light on GNOME 50 and 51)
test_gnome_module_skips_an_extension_built_for_an_older_gnome() {
  stub_gnome_tools
  echo "space-bar@luchrioh" > "$SANDBOX/outdated"
  "$ROOT/install.sh" --only gnome >"$SANDBOX/out" 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_contains "$SANDBOX/out" "space-bar@luchrioh does not support GNOME Shell 46 yet, skipping it"
  assert_eq "$(grep -c 'gnome-extensions install --force' "$STUB_LOG")" "5" "the other 5 extensions"
  [[ $(cat "$SANDBOX/enabled") != *search-light* ]] || fail "enabled: $(cat "$SANDBOX/enabled")"
}

# An extension installed before a GNOME upgrade: replaced when a newer build
# supports this GNOME Shell, skipped otherwise
test_gnome_module_replaces_an_installed_extension_that_does_not_support_this_gnome() {
  stub_gnome_tools
  echo "space-bar@luchrioh" > "$SANDBOX/ext-installed"
  local dir="$HOME/.local/share/gnome-shell/extensions/space-bar@luchrioh"
  mkdir -p "$dir"
  echo '{"uuid": "space-bar@luchrioh", "shell-version": ["44", "45"]}' > "$dir/metadata.json"
  "$ROOT/install.sh" --only gnome >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_contains "$STUB_LOG" "uuid=space-bar@luchrioh&shell_version=46"
  assert_eq "$(grep -c 'gnome-extensions install --force' "$STUB_LOG")" "6" "space-bar replaced"

  : > "$STUB_LOG"
  echo "space-bar@luchrioh" > "$SANDBOX/outdated"
  "$ROOT/install.sh" --only gnome >"$SANDBOX/out" 2>&1
  assert_contains "$SANDBOX/out" "space-bar@luchrioh does not support GNOME Shell 46 yet, skipping it"
}

# An installed extension that supports this GNOME Shell is not downloaded again
test_gnome_module_keeps_an_installed_extension_that_supports_this_gnome() {
  stub_gnome_tools
  echo "space-bar@luchrioh" > "$SANDBOX/ext-installed"
  local dir="$HOME/.local/share/gnome-shell/extensions/space-bar@luchrioh"
  mkdir -p "$dir"
  echo '{"uuid": "space-bar@luchrioh", "shell-version": ["45", "46"]}' > "$dir/metadata.json"
  "$ROOT/install.sh" --only gnome >/dev/null 2>&1
  assert_not_contains "$STUB_LOG" "uuid=space-bar@luchrioh"
}

# Super+Space opens Ulauncher everywhere: a search box that lists apps as you
# type and searches the web. It replaces Search Light and the Super+B search box.
test_gnome_module_puts_ulauncher_on_super_space() {
  stub_gnome_tools
  "$ROOT/install.sh" --only gnome >"$SANDBOX/out" 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_contains "$STUB_LOG" "ppa.launchpadcontent.net/agornostal/ulauncher/ubuntu"
  assert_contains "$STUB_LOG" "apt-get install -y ulauncher"
  local key=/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/ducal-launcher/
  assert_contains "$STUB_LOG" "dconf write ${key}command 'ulauncher-toggle'"
  assert_contains "$STUB_LOG" "dconf write ${key}binding '<Super>space'"
  assert_contains "$STUB_LOG" "systemctl --user enable ulauncher.service"
  assert_contains "$HOME/.config/ulauncher/settings.json" '"show-indicator-icon": false'
  assert_contains "$SANDBOX/out" "Super+Space opens Ulauncher"
  assert_not_contains "$STUB_LOG" "toggle-application-view ['<Super>a', '<Super>space']"
  assert_not_contains "$STUB_LOG" "uuid=search-light@icedman.github.com"
}

# Ulauncher takes the colors of the current ducal theme
test_gnome_module_themes_ulauncher_with_the_current_theme() {
  stub_gnome_tools
  mkdir -p "$HOME/.config/ducal"; echo gruvbox > "$HOME/.config/ducal/current"
  "$ROOT/install.sh" --only gnome >/dev/null 2>&1
  local ul="$HOME/.config/ulauncher/user-themes/ducal"
  assert_contains "$ul/theme.css" '@define-color bg_color #282828;'
  assert_contains "$ul/theme-gtk-3.20.css" '@import url("theme.css");'
  assert_contains "$HOME/.config/ulauncher/settings.json" '"theme-name": "ducal"'
}

# Search Light is turned off on desktops that had it
test_gnome_module_turns_search_light_off() {
  stub_gnome_tools
  echo "['search-light@icedman.github.com', 'other@example.com']" > "$SANDBOX/enabled"
  "$ROOT/install.sh" --only gnome >/dev/null 2>&1
  [[ $(cat "$SANDBOX/enabled") != *search-light* ]] || fail "enabled: $(cat "$SANDBOX/enabled")"
  [[ $(cat "$SANDBOX/disabled") == *"'search-light@icedman.github.com'"* ]] || fail "disabled: $(cat "$SANDBOX/disabled")"
  assert_not_contains "$SANDBOX/dconf-loaded" "search-light"
}

# A ulauncher settings file the user already has keeps every setting
test_gnome_module_keeps_the_users_ulauncher_settings() {
  stub_gnome_tools
  mkdir -p "$HOME/.config/ulauncher"
  echo '{"render-on-screen": "default-monitor"}' > "$HOME/.config/ulauncher/settings.json"
  "$ROOT/install.sh" --only gnome >/dev/null 2>&1
  assert_contains "$HOME/.config/ulauncher/settings.json" '"render-on-screen": "default-monitor"'
  assert_not_contains "$HOME/.config/ulauncher/settings.json" 'show-indicator-icon'
}

# Ulauncher web search shortcuts: g (Google, Ulauncher's own), yt and gh
test_gnome_module_adds_youtube_and_github_shortcuts_to_ulauncher() {
  stub_gnome_tools
  "$ROOT/install.sh" --only gnome >/dev/null 2>&1
  "$ROOT/install.sh" --only gnome >/dev/null 2>&1
  local f="$HOME/.config/ulauncher/shortcuts.json" keywords
  keywords=$(python3 -c 'import json,sys; print(" ".join(sorted(r["keyword"] for r in json.load(open(sys.argv[1])).values())))' "$f")
  assert_eq "$keywords" "g gh so wiki yt" "no duplicates after two runs"
  assert_contains "$f" "https://www.youtube.com/results?search_query=%s"
  assert_contains "$f" "https://github.com/search?q=%s"
  assert_contains "$f" "https://google.com/search?q=%s"
}

# yt and gh show the YouTube and GitHub icons; shortcuts made before the icons
# get them too, the user's own shortcuts on the same keyword do not
test_gnome_module_gives_the_youtube_and_github_shortcuts_their_icons() {
  stub_gnome_tools
  mkdir -p "$HOME/.config/ulauncher"
  echo '{"a1": {"id": "a1", "name": "GitHub", "keyword": "gh", "cmd": "https://github.com/search?q=%s", "icon": null, "is_default_search": false, "run_without_argument": false, "added": 1}}' > "$HOME/.config/ulauncher/shortcuts.json"
  "$ROOT/install.sh" --only gnome >/dev/null 2>&1
  local f="$HOME/.config/ulauncher/shortcuts.json" icons="$HOME/.config/ulauncher/icons"
  [[ -s $icons/youtube.svg && -s $icons/github.svg ]] || fail "icons not copied"
  assert_eq "$(python3 -c 'import json,sys; r={x["keyword"]: x for x in json.load(open(sys.argv[1])).values()}; print(r["yt"]["icon"], r["gh"]["icon"])' "$f")" "$icons/youtube.svg $icons/github.svg"
}

# Shortcuts the user already has stay as they are; only missing keywords are added
test_gnome_module_keeps_the_users_ulauncher_shortcuts() {
  stub_gnome_tools
  mkdir -p "$HOME/.config/ulauncher"
  echo '{"a1": {"id": "a1", "name": "Mine", "keyword": "yt", "cmd": "https://example.com/%s", "icon": null, "is_default_search": false, "run_without_argument": false, "added": 1}}' > "$HOME/.config/ulauncher/shortcuts.json"
  "$ROOT/install.sh" --only gnome >/dev/null 2>&1
  local f="$HOME/.config/ulauncher/shortcuts.json"
  assert_contains "$f" "https://example.com/%s"
  assert_not_contains "$f" "youtube.com"
  assert_not_contains "$f" "icons/youtube.svg"
  assert_contains "$f" "https://github.com/search?q=%s"
  assert_not_contains "$f" "google.com"
}

# Without Ulauncher, Super+Space opens GNOME's own app grid
test_gnome_module_puts_the_app_grid_on_super_space_without_ulauncher() {
  stub_gnome_tools
  touch "$SANDBOX/no-ulauncher"
  "$ROOT/install.sh" --only gnome >"$SANDBOX/out" 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_contains "$STUB_LOG" "gsettings set org.gnome.shell.keybindings toggle-application-view ['<Super>a', '<Super>space']"
  assert_contains "$SANDBOX/out" "Super+Space opens the app grid"
  assert_contains "$STUB_LOG" "dconf reset -f /org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/ducal-launcher/"
  # a repository without ulauncher is not left behind for apt
  assert_contains "$STUB_LOG" "sudo rm -f /etc/apt/sources.list.d/ulauncher.list"
}

# Once Ulauncher installs, the app grid gives Super+Space up
test_gnome_module_takes_super_space_from_the_app_grid() {
  stub_gnome_tools
  echo "['<Super>a', '<Super>space']" > "$SANDBOX/app-view"
  "$ROOT/install.sh" --only gnome >/dev/null 2>&1
  assert_contains "$STUB_LOG" "gsettings reset org.gnome.shell.keybindings toggle-application-view"
}

# Without dash-to-dock, Ubuntu's own dock stays on (it reads the same dock settings)
test_gnome_module_keeps_ubuntu_dock_without_dash_to_dock() {
  stub_gnome_tools
  echo "dash-to-dock@micxgx.gmail.com" > "$SANDBOX/unavailable"
  "$ROOT/install.sh" --only gnome >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  [[ $(cat "$SANDBOX/disabled") != *ubuntu-dock* ]] || fail "disabled: $(cat "$SANDBOX/disabled")"
  assert_not_contains "$STUB_LOG" "gnome-extensions disable ubuntu-dock@ubuntu.com"
  # no empty entry left behind: never `gnome-extensions disable` without a uuid
  ! grep -qxE 'gnome-extensions disable ?' "$STUB_LOG" || fail "disable ran without a uuid"
  assert_contains "$SANDBOX/dconf-loaded" "dock-position='BOTTOM'"
}

# Ubuntu 25.04+ picks the Ctrl+Alt+T terminal from ubuntu-xdg-terminals.list
test_gnome_module_makes_kitty_the_xdg_terminal_and_keeps_other_entries() {
  stub_gnome_tools
  mkdir -p "$HOME/.config"
  printf 'org.gnome.Ptyxis.desktop:new-window\nkitty.desktop\n' > "$HOME/.config/ubuntu-xdg-terminals.list"
  "$ROOT/install.sh" --only gnome >/dev/null 2>&1; local rc=$?
  "$ROOT/install.sh" --only gnome >/dev/null 2>&1
  assert_eq "$rc" "0"
  assert_eq "$(cat "$HOME/.config/ubuntu-xdg-terminals.list")" "$(printf 'kitty.desktop\norg.gnome.Ptyxis.desktop:new-window')"
  assert_contains "$STUB_LOG" "gsettings set org.gnome.desktop.default-applications.terminal exec $HOME/.local/bin/kitty"
}

# Clipboard history: CopyQ on Super+Shift+V, next to the mouse pointer; Enter
# pastes into the window it came from, and it starts at every login (Super+V
# stays Forge's vertical split). It replaces Clipboard Indicator.
test_gnome_module_sets_up_copyq_for_the_clipboard_history() {
  stub_gnome_tools
  echo "['clipboard-indicator@tudmotu.com', 'other@example.com']" > "$SANDBOX/enabled"
  "$ROOT/install.sh" --only gnome >"$SANDBOX/out" 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_contains "$STUB_LOG" "apt-get install -y copyq"
  local key=/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/ducal-clipboard/
  assert_contains "$STUB_LOG" "dconf write ${key}command 'copyq showAt'"
  assert_contains "$STUB_LOG" "dconf write ${key}binding '<Shift><Super>v'"
  local conf="$HOME/.config/copyq/copyq.conf"
  assert_contains "$conf" "activate_pastes=true"
  assert_contains "$conf" "activate_focuses=true"
  assert_contains "$conf" "activate_closes=true"
  assert_contains "$conf" "autostart=true"
  assert_contains "$HOME/.config/autostart/copyq.desktop" "Exec=copyq"
  assert_contains "$SANDBOX/out" "Super+Shift+V opens the clipboard history (CopyQ)"
  [[ $(cat "$SANDBOX/enabled") != *clipboard-indicator* ]] || fail "enabled: $(cat "$SANDBOX/enabled")"
  [[ $(cat "$SANDBOX/disabled") == *"'clipboard-indicator@tudmotu.com'"* ]] || fail "disabled: $(cat "$SANDBOX/disabled")"
  assert_not_contains "$STUB_LOG" "uuid=clipboard-indicator@tudmotu.com"
  assert_not_contains "$SANDBOX/dconf-loaded" "clipboard-indicator"
}

# CopyQ takes the colors of the current ducal theme
test_gnome_module_themes_copyq_with_the_current_theme() {
  stub_gnome_tools
  mkdir -p "$HOME/.config/ducal"; echo gruvbox > "$HOME/.config/ducal/current"
  "$ROOT/install.sh" --only gnome >/dev/null 2>&1
  local conf="$HOME/.config/copyq/copyq.conf"
  assert_contains "$conf" "[Theme]"
  assert_contains "$conf" "bg=#282828"
  assert_contains "$conf" "style_main_window=true"
}

# The user's CopyQ settings and history stay; ours are set once, also on a
# second run
test_gnome_module_keeps_the_users_copyq_settings() {
  stub_gnome_tools
  mkdir -p "$HOME/.config/copyq"
  printf '[General]\nplugin_priority=itemimage, itemtext\n\n[Options]\nactivate_pastes=false\nmaxitems=500\n\n[Shortcuts]\nexit=ctrl+q\n' > "$HOME/.config/copyq/copyq.conf"
  echo history > "$HOME/.config/copyq/copyq_tab_x.dat"
  "$ROOT/install.sh" --only gnome >/dev/null 2>&1
  "$ROOT/install.sh" --only gnome >/dev/null 2>&1
  local conf="$HOME/.config/copyq/copyq.conf"
  assert_contains "$conf" "maxitems=500"
  assert_contains "$conf" "plugin_priority=itemimage, itemtext"
  assert_contains "$conf" "exit=ctrl+q"
  assert_eq "$(grep -c '^activate_pastes=' "$conf")" "1" "one activate_pastes after two runs"
  assert_contains "$conf" "activate_pastes=true"
  assert_eq "$(grep -c '^\[Theme\]' "$conf")" "1" "one Theme section after two runs"
  # our keys stay in their section, before the next one
  assert_eq "$(sed -n '/^\[Options\]/,/^\[Shortcuts\]/p' "$conf" | grep -c 'close_on_unfocus=true')" "1"
  assert_eq "$(cat "$HOME/.config/copyq/copyq_tab_x.dat")" "history"
}

# A running CopyQ writes its settings from memory: it is stopped while ducal
# changes them, then started again
test_gnome_module_restarts_a_running_copyq() {
  stub_gnome_tools
  touch "$SANDBOX/copyq-installed" "$SANDBOX/copyq-running"
  "$ROOT/install.sh" --only gnome >/dev/null 2>&1
  assert_contains "$STUB_LOG" "copyq exit"
  assert_contains "$STUB_LOG" "copyq --start-server"
  assert_not_contains "$STUB_LOG" "apt-get install -y copyq"
}

# Without CopyQ there is no clipboard history shortcut, and the install goes on
test_gnome_module_goes_on_without_copyq() {
  stub_gnome_tools
  touch "$SANDBOX/no-copyq"
  "$ROOT/install.sh" --only gnome >"$SANDBOX/out" 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_contains "$SANDBOX/out" "No clipboard history: CopyQ could not be installed"
  assert_contains "$STUB_LOG" "dconf reset -f /org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/ducal-clipboard/"
  assert_contains "$SANDBOX/out" "Ctrl+Alt+T opens kitty"
}

# Keyboards with a screenshot key (Logitech K950) send Super+Shift+S, which Forge
# took for its stacked layout: the screenshot UI never opened
test_gnome_module_keeps_super_shift_s_for_screenshots() {
  stub_gnome_tools
  "$ROOT/install.sh" --only gnome >/dev/null 2>&1
  assert_contains "$SANDBOX/dconf-loaded" "show-screenshot-ui=['Print', '<Shift><Super>s']"
  assert_contains "$SANDBOX/dconf-loaded" "con-stacked-layout-toggle=['<Control><Super>s']"
}

test_gnome_module_loads_desktop_settings() {
  stub_gnome_tools
  "$ROOT/install.sh" --only gnome >/dev/null 2>&1
  assert_contains "$STUB_LOG" "dconf load /"
  assert_contains "$SANDBOX/dconf-loaded" "screensaver=['<Control><Alt>l']"
  assert_contains "$SANDBOX/dconf-loaded" "[org/gnome/shell/extensions/dash-to-dock]"
  assert_not_contains "$SANDBOX/dconf-loaded" "DP-4"
  # Numbered workspaces: Super+N goes there, Super+Shift+N sends the window
  assert_contains "$SANDBOX/dconf-loaded" "dynamic-workspaces=false"
  assert_contains "$SANDBOX/dconf-loaded" "switch-to-workspace-2=['<Super>2']"
  assert_contains "$SANDBOX/dconf-loaded" "move-to-workspace-4=['<Super><Shift>4']"
  assert_contains "$SANDBOX/dconf-loaded" "switch-to-application-1=@as []"
  # Super+number never opens apps, even beyond the four workspaces
  assert_contains "$SANDBOX/dconf-loaded" "switch-to-application-9=@as []"
  assert_contains "$SANDBOX/dconf-loaded" "app-hotkey-10=@as []"
  assert_contains "$SANDBOX/dconf-loaded" "app-hotkey-5=@as []"
  # Super+Q closes windows (Alt+F4 still works); the dock no longer reserves it
  assert_contains "$SANDBOX/dconf-loaded" "close=['<Super>q', '<Alt>F4']"
  assert_contains "$SANDBOX/dconf-loaded" "shortcut=@as []"
  # GNOME vs Forge clashes resolved: Super+V and Ctrl+Alt+D go to Forge,
  # Ctrl+Alt+T opens the terminal and Forge's right two-thirds moves to Ctrl+Alt+R
  assert_contains "$SANDBOX/dconf-loaded" "toggle-message-tray=['<Super>m']"
  assert_contains "$SANDBOX/dconf-loaded" "show-desktop=['<Primary><Super>d', '<Super>d']"
  assert_contains "$SANDBOX/dconf-loaded" "window-snap-two-third-right=['<Ctrl><Alt>r']"
  assert_contains "$STUB_LOG" "gsettings set org.gnome.desktop.default-applications.terminal exec $HOME/.local/bin/kitty"
  assert_contains "$SANDBOX/dconf-loaded" "hot-keys=false"
  assert_contains "$SANDBOX/dconf-loaded" "enable-activate-workspace-shortcuts=false"
  assert_contains "$STUB_LOG" "uuid=space-bar@luchrioh"
}

# ---------------------------------------------------------------- assets
# git clone creates a repo whose install.sh only logs; curl writes the -o file.
stub_asset_tools() {
  stub_package_tools
  local s="$SANDBOX/stubs"
  cat > "$s/git" <<'EOF'
#!/usr/bin/env bash
echo "git $*" >> "$STUB_LOG"
dest="${@: -1}"
mkdir -p "$dest/themes" "$dest/dist-white"
printf '#!/usr/bin/env bash\necho "upstream-install %s $*" >> "$STUB_LOG"\n' "$(basename "$dest")" > "$dest/themes/install.sh"
cp "$dest/themes/install.sh" "$dest/install.sh"
chmod +x "$dest/themes/install.sh" "$dest/install.sh"
echo cursor > "$dest/dist-white/index.theme"
EOF
  cat > "$s/curl" <<'EOF'
#!/usr/bin/env bash
echo "curl $*" >> "$STUB_LOG"
out=""; while [[ $# -gt 0 ]]; do [[ $1 == -o ]] && out=$2; shift; done
[[ -n $out ]] && echo image > "$out"
exit 0
EOF
  chmod +x "$s/git" "$s/curl"
}

test_assets_module_installs_themes_icons_and_cursors() {
  stub_asset_tools
  "$ROOT/install.sh" --only assets >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_contains "$STUB_LOG" "Fausto-Korpsvart/Tokyonight-GTK-Theme"
  assert_contains "$STUB_LOG" "Fausto-Korpsvart/Gruvbox-GTK-Theme"
  assert_contains "$STUB_LOG" "upstream-install Tela-circle-icon-theme"
  assert_contains "$HOME/.icons/Vimix-white-cursors/index.theme" "cursor"
  assert_contains "$HOME/.icons/default/index.theme" "Inherits=Vimix-white-cursors"
  assert_eq "$(cat "$HOME/.config/ducal/current" 2>/dev/null)" "tokyo-night" "default theme applied"
}

test_assets_module_skips_what_is_already_installed() {
  stub_asset_tools
  mkdir -p "$HOME/.themes/Tokyonight-Dark" "$HOME/.themes/Gruvbox-Dark" "$HOME/.local/share/icons/Tela-circle-dark" \
    "$HOME/.icons/Vimix-white-cursors" "$HOME/.config/ducal"
  echo gruvbox > "$HOME/.config/ducal/current"
  "$ROOT/install.sh" --only assets >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_not_contains "$STUB_LOG" "git clone"
  assert_not_contains "$STUB_LOG" "curl"
  assert_eq "$(cat "$HOME/.config/ducal/current")" "gruvbox" "user's theme kept"
}

# ---------------------------------------------------------------- system
# A fake system root with the files the system module reads; sudo runs the
# command as is and every system-changing command only logs.
setup_sysroot() {
  stub_package_tools
  export DUCAL_SYSROOT="$SANDBOX/root"
  local r=$DUCAL_SYSROOT s="$SANDBOX/stubs" c
  mkdir -p "$r/usr/share/gnome-shell/theme/Yaru" "$r/usr/share/plymouth/themes/spinner" "$r/etc/gdm3"
  cp /usr/share/gnome-shell/theme/Yaru/gnome-shell-theme.gresource "$r/usr/share/gnome-shell/theme/Yaru/"
  for f in animation-0001 throbber-0001 bullet entry lock capslock keyboard keymap-render; do
    echo png > "$r/usr/share/plymouth/themes/spinner/$f.png"
  done
  printf '[org/gnome/login-screen]\n#logo=%s\n\n[org/gnome/desktop/interface]\n' "'/x.png'" > "$r/etc/gdm3/greeter.dconf-defaults"
  printf 'NAME="Ubuntu"\nVERSION="24.04.5 LTS (Noble Numbat)"\nID=ubuntu\n' > "$r/etc/os-release"
  for c in update-alternatives update-initramfs dpkg-reconfigure; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "$STUB_LOG"\n' "$c" > "$s/$c"
  done
  chmod +x "$s"/*
  # GTK theme the login screen builds on
  mkdir -p "$HOME/.themes/Tokyonight-Dark/gnome-shell/assets"
  printf '.a { background: url("assets/x.svg"); }\n.b { background: url("resource:///org/gnome/shell/theme/gnome-shell-start.svg"); }\n' \
    > "$HOME/.themes/Tokyonight-Dark/gnome-shell/gnome-shell.css"
  echo '<svg/>' > "$HOME/.themes/Tokyonight-Dark/gnome-shell/assets/x.svg"
  printf '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 25"><rect width="100" height="25"/></svg>\n' > "$SANDBOX/logo.svg"
}

gdm_css() { gresource extract "$DUCAL_SYSROOT/usr/share/gnome-shell/theme/ducal/gnome-shell-theme.gresource" /org/gnome/shell/theme/gdm.css; }

test_system_install_with_logo_themes_login_and_boot() {
  setup_sysroot
  DUCAL_SYSTEM=yes DUCAL_LOGO="$SANDBOX/logo.svg" "$ROOT/install.sh" --only system >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  local r=$DUCAL_SYSROOT
  gdm_css > "$SANDBOX/gdm.css" 2>/dev/null || fail "gresource missing or unreadable"
  assert_contains "$SANDBOX/gdm.css" "#lockDialogGroup { background-color: #1a1b26; }"
  assert_contains "$SANDBOX/gdm.css" ".login-dialog StEntry:focus {"
  assert_not_contains "$SANDBOX/gdm.css" ".login-dialog StEntry, .unlock-dialog StEntry:focus"
  assert_not_contains "$SANDBOX/gdm.css" "{{"
  gresource list "$r/usr/share/gnome-shell/theme/ducal/gnome-shell-theme.gresource" > "$SANDBOX/res"
  assert_contains "$SANDBOX/res" "/org/gnome/shell/theme/assets/x.svg"
  assert_contains "$SANDBOX/res" "/org/gnome/shell/theme/gnome-shell-start.svg"
  assert_contains "$STUB_LOG" "update-alternatives --set gdm-theme.gresource $r/usr/share/gnome-shell/theme/ducal/gnome-shell-theme.gresource"
  assert_contains "$r/etc/gdm3/greeter.dconf-defaults" "logo='$r/usr/share/pixmaps/ducal-logo.svg'"
  assert_contains "$r/usr/share/pixmaps/ducal-logo.svg" "24.04.5 LTS"
  assert_not_contains "$r/usr/share/pixmaps/ducal-logo.svg" 'id="ducal-mark"' "DUCAL_LOGO replaces the ducal mark"
  assert_contains "$r/etc/gdm3/greeter.dconf-defaults.ducal-logo-line" "#logo='/x.png'"
  assert_contains "$STUB_LOG" "dpkg-reconfigure gdm3"
  local p="$r/usr/share/plymouth/themes/ducal"
  assert_contains "$p/ducal.plymouth" "BackgroundStartColor=0x1a1b26"
  assert_contains "$p/ducal.plymouth" "ImageDir=/usr/share/plymouth/themes/ducal"
  [[ -s $p/watermark.png && -f $p/throbber-0001.png ]] || fail "plymouth images missing"
  assert_contains "$STUB_LOG" "update-alternatives --set default.plymouth $p/ducal.plymouth"
  assert_contains "$STUB_LOG" "update-initramfs -u"
  # Build tools a fresh Ubuntu (26.04) does not ship, installed first
  assert_contains "$STUB_LOG" "apt-get install -y libglib2.0-bin libglib2.0-dev-bin python3-gi gir1.2-gdkpixbuf-2.0 librsvg2-common plymouth-theme-spinner"
}

test_system_install_skips_build_tools_already_installed() {
  setup_sysroot
  printf '%s\n' libglib2.0-bin libglib2.0-dev-bin python3-gi gir1.2-gdkpixbuf-2.0 librsvg2-common plymouth-theme-spinner > "$SANDBOX/installed"
  DUCAL_SYSTEM=yes "$ROOT/install.sh" --only system >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_not_contains "$STUB_LOG" "apt-get install"
}

test_system_install_without_logo_uses_the_ducal_mark() {
  setup_sysroot
  DUCAL_SYSTEM=yes "$ROOT/install.sh" --only system >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  local r=$DUCAL_SYSROOT
  assert_contains "$r/etc/gdm3/greeter.dconf-defaults" "logo='$r/usr/share/pixmaps/ducal-logo.svg'"
  # The mark is painted with the active theme's accent, next to the distribution name
  assert_contains "$r/usr/share/pixmaps/ducal-logo.svg" 'id="ducal-mark"'
  assert_contains "$r/usr/share/pixmaps/ducal-logo.svg" 'fill="#7aa2f7"'
  assert_contains "$r/usr/share/pixmaps/ducal-logo.svg" "24.04.5 LTS"
  assert_not_contains "$r/usr/share/pixmaps/ducal-logo.svg" "{{"
  [[ -s $r/usr/share/plymouth/themes/ducal/watermark.png ]] || fail "boot splash watermark missing"
}

test_system_install_twice_keeps_the_original_logo_line() {
  setup_sysroot
  DUCAL_SYSTEM=yes DUCAL_LOGO="$SANDBOX/logo.svg" "$ROOT/install.sh" --only system >/dev/null 2>&1
  DUCAL_SYSTEM=yes DUCAL_LOGO="$SANDBOX/logo.svg" "$ROOT/install.sh" --only system >/dev/null 2>&1
  assert_eq "$(grep -c 'logo=' "$DUCAL_SYSROOT/etc/gdm3/greeter.dconf-defaults")" "1"
  "$ROOT/bin/ducal" system restore >/dev/null 2>&1
  assert_contains "$DUCAL_SYSROOT/etc/gdm3/greeter.dconf-defaults" "#logo='/x.png'"
}

test_system_logo_with_namespaced_svg_is_composed() {
  setup_sysroot
  printf '<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 10 10"><defs><rect id="r" width="5" height="5"/></defs><use xlink:href="#r"/></svg>\n' > "$SANDBOX/inkscape.svg"
  DUCAL_SYSTEM=yes DUCAL_LOGO="$SANDBOX/inkscape.svg" "$ROOT/install.sh" --only system >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  python3 -c "import sys,xml.dom.minidom as m; m.parse(sys.argv[1])" "$DUCAL_SYSROOT/usr/share/pixmaps/ducal-logo.svg" 2>/dev/null ||
    fail "composed logo is not valid XML"
}

test_system_reinstall_without_logo_goes_back_to_the_ducal_mark() {
  setup_sysroot
  DUCAL_SYSTEM=yes DUCAL_LOGO="$SANDBOX/logo.svg" "$ROOT/install.sh" --only system >/dev/null 2>&1
  DUCAL_SYSTEM=yes "$ROOT/install.sh" --only system >/dev/null 2>&1
  local r=$DUCAL_SYSROOT
  assert_contains "$r/usr/share/pixmaps/ducal-logo.svg" 'id="ducal-mark"'
  assert_eq "$(grep -c 'logo=' "$r/etc/gdm3/greeter.dconf-defaults")" "1"
  # The distribution's original line is still the one restore puts back
  assert_contains "$r/etc/gdm3/greeter.dconf-defaults.ducal-logo-line" "#logo='/x.png'"
  "$ROOT/bin/ducal" system restore >/dev/null 2>&1
  assert_contains "$r/etc/gdm3/greeter.dconf-defaults" "#logo='/x.png'"
  [[ ! -e $r/usr/share/pixmaps/ducal-logo.svg ]] || fail "logo file left behind after restore"
}

test_system_restore_puts_back_an_active_distro_logo_line() {
  setup_sysroot
  local r=$DUCAL_SYSROOT g="$DUCAL_SYSROOT/etc/gdm3/greeter.dconf-defaults"
  printf '[org/gnome/login-screen]\nlogo=%s\n' "'/usr/share/pixmaps/distro.png'" > "$g"
  DUCAL_SYSTEM=yes "$ROOT/install.sh" --only system >/dev/null 2>&1
  DUCAL_SYSTEM=yes DUCAL_LOGO="$SANDBOX/logo.svg" "$ROOT/install.sh" --only system >/dev/null 2>&1
  DUCAL_SYSTEM=yes "$ROOT/install.sh" --only system >/dev/null 2>&1
  "$ROOT/bin/ducal" system restore >/dev/null 2>&1
  assert_eq "$(grep 'logo=' "$g")" "logo='/usr/share/pixmaps/distro.png'"
  [[ ! -e $r/usr/share/pixmaps/ducal-logo.svg && ! -e $g.ducal-logo-line ]] || fail "ducal files left behind"
}

test_system_install_with_a_missing_logo_changes_nothing() {
  setup_sysroot
  cp "$DUCAL_SYSROOT/etc/gdm3/greeter.dconf-defaults" "$SANDBOX/greeter.before"
  DUCAL_SYSTEM=yes DUCAL_LOGO="$SANDBOX/nope.svg" "$ROOT/install.sh" --only system >/dev/null 2>&1; local rc=$?
  [[ $rc -ne 0 ]] || fail "expected a failure"
  cmp -s "$SANDBOX/greeter.before" "$DUCAL_SYSROOT/etc/gdm3/greeter.dconf-defaults" || fail "greeter changed"
  assert_not_contains "$STUB_LOG" "update-alternatives"
  assert_not_contains "$STUB_LOG" "update-initramfs"
}

test_system_restore_cleans_up_after_an_interrupted_install() {
  setup_sysroot
  local r=$DUCAL_SYSROOT
  # The install stopped after saving the original line and the logo, before editing the greeter
  mkdir -p "$r/usr/share/pixmaps"
  echo '<svg/>' > "$r/usr/share/pixmaps/ducal-logo.svg"
  echo "#logo='/x.png'" > "$r/etc/gdm3/greeter.dconf-defaults.ducal-logo-line"
  "$ROOT/bin/ducal" system restore >/dev/null 2>&1
  [[ ! -e $r/usr/share/pixmaps/ducal-logo.svg && ! -e $r/etc/gdm3/greeter.dconf-defaults.ducal-logo-line ]] || fail "ducal files left behind"
  assert_contains "$r/etc/gdm3/greeter.dconf-defaults" "#logo='/x.png'"
}

test_system_boot_watermark_is_640px_wide() {
  setup_sysroot
  DUCAL_SYSTEM=yes "$ROOT/install.sh" --only system >/dev/null 2>&1
  local w
  w=$(python3 -c "import struct,sys; d=open(sys.argv[1],'rb').read(24); print(struct.unpack('>I', d[16:20])[0])" \
    "$DUCAL_SYSROOT/usr/share/plymouth/themes/ducal/watermark.png" 2>/dev/null)
  assert_eq "$w" "640"
}

test_system_logo_line_is_added_when_missing() {
  setup_sysroot
  printf '[org/gnome/login-screen]\ndisable-user-list=false\n' > "$DUCAL_SYSROOT/etc/gdm3/greeter.dconf-defaults"
  DUCAL_SYSTEM=yes DUCAL_LOGO="$SANDBOX/logo.svg" "$ROOT/install.sh" --only system >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_contains "$DUCAL_SYSROOT/etc/gdm3/greeter.dconf-defaults" "logo='$DUCAL_SYSROOT/usr/share/pixmaps/ducal-logo.svg'"
  "$ROOT/bin/ducal" system restore >/dev/null 2>&1
  assert_not_contains "$DUCAL_SYSROOT/etc/gdm3/greeter.dconf-defaults" "logo="
}

test_system_bad_logo_fails_before_changing_the_system() {
  setup_sysroot
  echo "not an svg" > "$SANDBOX/bad.svg"
  DUCAL_SYSTEM=yes DUCAL_LOGO="$SANDBOX/bad.svg" "$ROOT/install.sh" --only system >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "1"
  assert_not_contains "$STUB_LOG" "update-alternatives"
}

test_system_restore_reports_failure() {
  setup_sysroot
  printf '#!/usr/bin/env bash\nexit 1\n' > "$SANDBOX/stubs/update-alternatives"
  "$ROOT/bin/ducal" system restore >/dev/null 2>&1; local rc=$?
  [[ $rc -ne 0 ]] || fail "restore must fail when a step fails"
}

test_system_module_does_nothing_unless_accepted() {
  setup_sysroot
  DUCAL_SYSTEM=no "$ROOT/install.sh" --only system >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_not_contains "$STUB_LOG" "update-alternatives"
  "$ROOT/install.sh" --only system </dev/null >/dev/null 2>&1
  assert_not_contains "$STUB_LOG" "update-alternatives"
}

test_system_restore_returns_to_ubuntu_defaults() {
  setup_sysroot
  DUCAL_SYSTEM=yes DUCAL_LOGO="$SANDBOX/logo.svg" "$ROOT/install.sh" --only system >/dev/null 2>&1
  : > "$STUB_LOG"
  "$ROOT/bin/ducal" system restore >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  local r=$DUCAL_SYSROOT
  assert_contains "$STUB_LOG" "update-alternatives --set gdm-theme.gresource $r/usr/share/gnome-shell/theme/Yaru/gnome-shell-theme.gresource"
  assert_contains "$STUB_LOG" "update-alternatives --set default.plymouth $r/usr/share/plymouth/themes/bgrt/bgrt.plymouth"
  assert_not_contains "$r/etc/gdm3/greeter.dconf-defaults" "ducal-logo"
  assert_contains "$STUB_LOG" "update-initramfs -u"
}

# ---------------------------------------------------------------- cleanup
stub_cleanup_tools() {
  stub_package_tools
  local s="$SANDBOX/stubs" c
  for c in snap systemctl; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "$STUB_LOG"\n[[ $1 == list ]] && echo "thunderbird"\n[[ $1 == is-enabled ]] && echo enabled\nexit 0\n' "$c" > "$s/$c"
  done
  chmod +x "$s"/*
}

test_cleanup_apps_removes_only_installed_packages() {
  stub_cleanup_tools
  printf 'rhythmbox\ngedit\nshowtime\n' > "$SANDBOX/installed"
  DUCAL_CLEANUP=apps "$ROOT/install.sh" --only cleanup >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  # showtime: the video player of Ubuntu 25.10 and newer
  assert_contains "$STUB_LOG" "apt-get remove -y rhythmbox showtime gedit"
  assert_not_contains "$STUB_LOG" "totem"
  assert_not_contains "$STUB_LOG" "autoremove"
}

test_cleanup_protects_desktop_packages_from_autoremove() {
  stub_cleanup_tools
  printf 'rhythmbox\ngnome-shell\nnautilus\n' > "$SANDBOX/installed"
    # Like the real apt-cache, answers in the system language unless LC_ALL=C
  cat > "$SANDBOX/stubs/apt-cache" <<'EOS'
#!/usr/bin/env bash
echo "apt-cache $*" >> "$STUB_LOG"
d=Depends r=Recommends; [[ ${LC_ALL:-} == C ]] || { d=Depende r=Recomienda; }
printf "ubuntu-desktop\n  $d: gnome-shell\n    gnome-shell:i386\n |$r: nautilus\n  $r: rhythmbox\n  $r: <virtual-thing>\n"
EOS
  printf '#!/usr/bin/env bash\necho "apt-mark $*" >> "$STUB_LOG"\n' > "$SANDBOX/stubs/apt-mark"
  chmod +x "$SANDBOX/stubs/apt-cache" "$SANDBOX/stubs/apt-mark"
  DUCAL_CLEANUP=apps "$ROOT/install.sh" --only cleanup >/dev/null 2>&1
  assert_contains "$STUB_LOG" "apt-mark manual gnome-shell nautilus"
  assert_not_contains "$STUB_LOG" "manual gnome-shell nautilus rhythmbox"
  local mark remove
  mark=$(grep -n 'apt-mark manual' "$STUB_LOG" | cut -d: -f1); remove=$(grep -n 'apt-get remove' "$STUB_LOG" | cut -d: -f1)
  [[ -n $mark && -n $remove && $mark -lt $remove ]] || fail "apt-mark must run before apt-get remove"
}

test_cleanup_office_removes_libreoffice_and_both_thunderbirds() {
  stub_cleanup_tools
  printf 'libreoffice-common\nlibreoffice-core\nthunderbird\n' > "$SANDBOX/installed"
  DUCAL_CLEANUP=office "$ROOT/install.sh" --only cleanup >/dev/null 2>&1
  assert_contains "$STUB_LOG" "apt-get remove -y libreoffice-common libreoffice-core thunderbird"
  assert_contains "$STUB_LOG" "snap remove thunderbird"
}

test_cleanup_telemetry_removes_reporting_tools() {
  stub_cleanup_tools
  printf 'ubuntu-report\nubuntu-insights\napport\nwhoopsie\nkerneloops\n' > "$SANDBOX/installed"
  DUCAL_CLEANUP=telemetry "$ROOT/install.sh" --only cleanup >/dev/null 2>&1
  # ubuntu-insights replaces ubuntu-report on Ubuntu 25.10 and newer
  assert_contains "$STUB_LOG" "apt-get remove -y ubuntu-report ubuntu-insights apport whoopsie kerneloops"
}

test_cleanup_services_are_disabled_not_removed() {
  stub_cleanup_tools
  printf 'cups\n' > "$SANDBOX/installed"
  DUCAL_CLEANUP=services "$ROOT/install.sh" --only cleanup >/dev/null 2>&1
  local u
  for u in cups.service cups.socket cups.path cups-browsed.service ModemManager.service avahi-daemon.service avahi-daemon.socket; do
    assert_contains "$STUB_LOG" "systemctl disable --now $u"
  done
  assert_contains "$STUB_LOG" "systemctl --user mask --now tracker-miner-fs-3.service"
  assert_not_contains "$STUB_LOG" "apt-get remove"
}

# GNOME 47+ renamed the file indexer to localsearch: mask the one this system has
test_cleanup_services_mask_only_the_indexer_this_release_has() {
  stub_cleanup_tools
  cat > "$SANDBOX/stubs/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "systemctl $*" >> "$STUB_LOG"
[[ $* == "--user list-unit-files tracker-miner-fs-3.service" ]] && exit 1
exit 0
EOF
  DUCAL_CLEANUP=services "$ROOT/install.sh" --only cleanup >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_contains "$STUB_LOG" "systemctl --user mask --now localsearch-3.service"
  assert_not_contains "$STUB_LOG" "mask --now tracker-miner-fs-3.service"
}

test_cleanup_does_nothing_by_default_without_a_terminal() {
  stub_cleanup_tools
  printf 'rhythmbox\n' > "$SANDBOX/installed"
  "$ROOT/install.sh" --only cleanup </dev/null >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_not_contains "$STUB_LOG" "apt-get remove"
  assert_not_contains "$STUB_LOG" "systemctl disable"
}

test_cleanup_rejects_unknown_group() {
  stub_cleanup_tools
  DUCAL_CLEANUP=apps,nope "$ROOT/install.sh" --only cleanup >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "1"
  assert_not_contains "$STUB_LOG" "apt-get remove"
}

test_cleanup_services_continue_when_one_unit_is_missing() {
  stub_cleanup_tools
  # cups-browsed is not installed: systemctl fails for it only
  printf '#!/usr/bin/env bash\necho "systemctl $*" >> "$STUB_LOG"\n[[ $* == *cups-browsed* ]] && exit 1\nexit 0\n' > "$SANDBOX/stubs/systemctl"
  DUCAL_CLEANUP=services "$ROOT/install.sh" --only cleanup >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_contains "$STUB_LOG" "systemctl disable --now cups.service"
  assert_contains "$STUB_LOG" "systemctl disable --now ModemManager.service"
}

test_cleanup_restore_services_reports_failure() {
  stub_cleanup_tools
  printf '#!/usr/bin/env bash\n[[ $1 == --user ]] && exit 1\nexit 0\n' > "$SANDBOX/stubs/systemctl"
  local out
  out=$("$ROOT/bin/ducal" cleanup restore-services 2>&1); local rc=$?
  [[ $rc -ne 0 ]] || fail "must fail when a unit cannot be restored"
  [[ $out != *"Services enabled again"* ]] || fail "must not report success: $out"
}

test_cleanup_restore_services_reenables_them() {
  stub_cleanup_tools
  "$ROOT/bin/ducal" cleanup restore-services >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_contains "$STUB_LOG" "systemctl enable --now cups.service"
  assert_contains "$STUB_LOG" "systemctl enable --now cups-browsed.service"
  assert_contains "$STUB_LOG" "systemctl --user unmask tracker-miner-fs-3.service"
  assert_contains "$STUB_LOG" "systemctl --user unmask localsearch-3.service"
}

# ---------------------------------------------------------------- wallpaper
make_png() {
  python3 -c "import zlib,struct,sys
def chunk(t,d): return struct.pack('>I',len(d))+t+d+struct.pack('>I',zlib.crc32(t+d)&0xffffffff)
open(sys.argv[1],'wb').write(b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',1,1,8,2,0,0,0))+chunk(b'IDAT',zlib.compress(b'\x00\x00\x00\x00'))+chunk(b'IEND',b''))" "$1"
}

test_wallpaper_sets_a_copy_of_the_image() {
  make_png "$SANDBOX/mine.png"
  "$ROOT/bin/ducal" wallpaper "$SANDBOX/mine.png" >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  local copy="$HOME/.config/ducal/wallpaper.png"
  cmp -s "$copy" "$SANDBOX/mine.png" || fail "copy missing or different"
  assert_contains "$STUB_LOG" "gsettings set org.gnome.desktop.background picture-uri-dark file://$copy"
  rm "$SANDBOX/mine.png"
  [[ $("$ROOT/bin/ducal" wallpaper 2>&1) == *"$copy"* ]] || fail "status should show the custom wallpaper"
}

test_theme_switch_keeps_the_custom_wallpaper() {
  make_png "$SANDBOX/mine.png"
  "$ROOT/bin/ducal" wallpaper "$SANDBOX/mine.png" >/dev/null 2>&1
  : > "$STUB_LOG"
  "$ROOT/bin/ducal" theme gruvbox >/dev/null 2>&1
  assert_contains "$STUB_LOG" "picture-uri-dark file://$HOME/.config/ducal/wallpaper.png"
  assert_not_contains "$STUB_LOG" "ducal-gruvbox.svg"
}

test_theme_uses_a_wallpaper_generated_from_its_palette() {
  "$ROOT/bin/ducal" theme gruvbox >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  local w="$HOME/.local/share/ducal/wallpapers/ducal-gruvbox.svg"
  assert_contains "$w" 'fill="#282828"'
  assert_contains "$w" 'id="ducal-mark"'
  assert_contains "$w" 'fill="#7daea3"'
  assert_not_contains "$w" "{{"
  python3 -c "import sys; from xml.dom import minidom; minidom.parse(sys.argv[1])" "$w" 2>/dev/null || fail "wallpaper is not valid SVG"
  assert_contains "$STUB_LOG" "gsettings set org.gnome.desktop.background picture-uri-dark file://$w"
}

test_wallpaper_reset_returns_to_the_theme_wallpaper() {
  make_png "$SANDBOX/mine.png"
  "$ROOT/bin/ducal" theme gruvbox >/dev/null 2>&1
  "$ROOT/bin/ducal" wallpaper "$SANDBOX/mine.png" >/dev/null 2>&1
  : > "$STUB_LOG"
  "$ROOT/bin/ducal" wallpaper reset >/dev/null 2>&1; local rc=$?
  assert_eq "$rc" "0"
  [[ ! -e $HOME/.config/ducal/wallpaper.png ]] || fail "custom wallpaper should be removed"
  assert_contains "$STUB_LOG" "picture-uri-dark file://$HOME/.local/share/ducal/wallpapers/ducal-gruvbox.svg"
}

test_wallpaper_rejects_missing_and_non_image_files() {
  local err
  err=$("$ROOT/bin/ducal" wallpaper "$SANDBOX/nope.png" 2>&1); local rc=$?
  assert_eq "$rc" "1"
  [[ $err == *"not found"* ]] || fail "stderr: $err"
  echo "text" > "$SANDBOX/notes.png"
  err=$("$ROOT/bin/ducal" wallpaper "$SANDBOX/notes.png" 2>&1); rc=$?
  assert_eq "$rc" "1"
  [[ $err == *"not an image"* ]] || fail "stderr: $err"
  assert_not_contains "$STUB_LOG" "picture-uri"
}

# ---------------------------------------------------------------- launcher
# Super+B (the old web search box) goes away: Ulauncher's g, yt and gh replace it.
# The user's own custom shortcuts stay, and the launcher shortcut is added once.
test_gnome_module_replaces_the_search_shortcut_with_the_launcher() {
  stub_gnome_tools
  local base=/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings
  cat > "$SANDBOX/stubs/gsettings" <<EOF
#!/usr/bin/env bash
echo "gsettings \$*" >> "\$STUB_LOG"
case "\$2 \$3" in
  "org.gnome.shell enabled-extensions") f="$SANDBOX/enabled" ;;
  "org.gnome.shell disabled-extensions") f="$SANDBOX/disabled" ;;
  "org.gnome.settings-daemon.plugins.media-keys custom-keybindings") f="$SANDBOX/custom" ;;
  *) exit 0 ;;
esac
[[ \$1 == get ]] && cat "\$f"
[[ \$1 == set ]] && echo "\$4" > "\$f"
exit 0
EOF
  chmod +x "$SANDBOX/stubs/gsettings"
  echo "['$base/custom0/', '$base/ducal-search/']" > "$SANDBOX/custom"
  fake_cmd fzf; fake_cmd kitty # the menu's, whatever this computer has
  "$ROOT/install.sh" --only gnome >/dev/null 2>&1
  "$ROOT/install.sh" --only gnome >/dev/null 2>&1
  assert_eq "$(cat "$SANDBOX/custom")" "['$base/custom0/', '$base/ducal-launcher/', '$base/ducal-clipboard/', '$base/ducal-menu/']" "no duplicates after two runs"
  assert_contains "$STUB_LOG" "dconf reset -f $base/ducal-search/"
  assert_not_contains "$STUB_LOG" "dconf write $base/ducal-search/"
  assert_contains "$STUB_LOG" "dconf write $base/ducal-launcher/binding '<Super>space'"
}

test_ducal_search_is_gone() {
  "$ROOT/bin/ducal" search pizza >/dev/null 2>&1; local rc=$?
  [[ $rc -ne 0 ]] || fail "ducal search still runs"
  "$ROOT/bin/ducal" help > "$SANDBOX/out" 2>&1
  assert_not_contains "$SANDBOX/out" "search"
  assert_contains "$SANDBOX/out" "ducal help"
}

# ---------------------------------------------------------------- update
# published_ducal — a published copy of this ducal in $SANDBOX/repo, without the
# migrations it ships, cloned into ~/.local/share/ducal like boot.sh does
published_ducal() {
  mkdir -p "$SANDBOX/repo"
  cp -R "$ROOT"/{bin,lib,themes,templates,config,docs,install,install.sh} "$SANDBOX/repo/"
  git -C "$SANDBOX/repo" init -q
  publish "first version"
  DUCAL_COPY="$HOME/.local/share/ducal"
  git clone -q "$SANDBOX/repo" "$DUCAL_COPY"
}

# publish MESSAGE — commits everything in $SANDBOX/repo
publish() { git -C "$SANDBOX/repo" add -A && git -C "$SANDBOX/repo" -c user.name=t -c user.email=t@t commit -qm "$1"; }

# add_migration ROOT NAME CODE
add_migration() { mkdir -p "$1/migrations" && printf '%s\n' "$3" > "$1/migrations/$2.sh"; }

test_update_pulls_shows_the_changes_and_runs_new_migrations_once() {
  published_ducal
  add_migration "$SANDBOX/repo" 20270101-first 'echo "migration first" >> "$STUB_LOG"'
  publish "feat: something new"
  "$DUCAL_COPY/bin/ducal" update >"$SANDBOX/out" 2>&1; local rc=$?
  assert_eq "$rc" "0" "$(cat "$SANDBOX/out")"
  assert_contains "$SANDBOX/out" "feat: something new"
  assert_not_contains "$SANDBOX/out" "first version"
  "$DUCAL_COPY/bin/ducal" update >"$SANDBOX/out" 2>&1; rc=$?
  assert_eq "$rc" "0"
  assert_contains "$SANDBOX/out" "already up to date"
  assert_eq "$(grep -c '^migration first' "$STUB_LOG")" "1" "migration runs"
}

# Generated files (GTK, launcher, shell) only change when the theme is applied
test_update_reapplies_the_current_theme_only_after_a_change() {
  published_ducal
  mkdir -p "$HOME/.config/ducal" && echo gruvbox > "$HOME/.config/ducal/current"
  DUCAL_NO_GNOME=1 "$DUCAL_COPY/bin/ducal" update >"$SANDBOX/out" 2>&1
  assert_not_contains "$SANDBOX/out" "Applying"
  echo x > "$SANDBOX/repo/NEW"; publish "new"
  DUCAL_NO_GNOME=1 "$DUCAL_COPY/bin/ducal" update >"$SANDBOX/out" 2>&1; local rc=$?
  assert_eq "$rc" "0"
  assert_contains "$SANDBOX/out" "Applying Gruvbox"
  assert_link "$HOME/.config/starship.toml" "$DUCAL_COPY/themes/gruvbox/starship.toml"
}

test_update_keeps_local_edits_and_stops_when_they_clash() {
  published_ducal
  echo mine >> "$DUCAL_COPY/config/nvim/lazy-lock.json"
  add_migration "$SANDBOX/repo" 20270101-first 'echo "migration first" >> "$STUB_LOG"'
  publish "unrelated"
  "$DUCAL_COPY/bin/ducal" update >"$SANDBOX/out" 2>&1; assert_eq "$?" "0" "unrelated edit"
  add_migration "$SANDBOX/repo" 20270102-second 'echo "migration second" >> "$STUB_LOG"'
  echo theirs >> "$SANDBOX/repo/config/nvim/lazy-lock.json"; publish "clash"
  "$DUCAL_COPY/bin/ducal" update >"$SANDBOX/out" 2>&1; assert_eq "$?" "1" "clashing edit"
  assert_contains "$SANDBOX/out" "lazy-lock.json"
  assert_contains "$SANDBOX/out" "git -C $DUCAL_COPY stash"
  assert_eq "$(tail -1 "$DUCAL_COPY/config/nvim/lazy-lock.json")" "mine"
  assert_not_contains "$STUB_LOG" "migration second"
}

# Autostash would leave conflict markers in a live config file, and a rebase
# refuses to run with any local edit
test_update_ignores_the_users_git_pull_settings() {
  published_ducal
  git config --global pull.rebase true
  echo mine >> "$DUCAL_COPY/config/nvim/lazy-lock.json"
  echo x > "$SANDBOX/repo/NEW"; publish "unrelated"
  "$DUCAL_COPY/bin/ducal" update >"$SANDBOX/out" 2>&1; assert_eq "$?" "0" "unrelated edit"
  git config --global merge.autoStash true
  git config --global rebase.autoStash true
  echo theirs >> "$SANDBOX/repo/config/nvim/lazy-lock.json"; publish "clash"
  "$DUCAL_COPY/bin/ducal" update >"$SANDBOX/out" 2>&1; assert_eq "$?" "1" "clashing edit"
  assert_eq "$(tail -1 "$DUCAL_COPY/config/nvim/lazy-lock.json")" "mine"
  assert_not_contains "$DUCAL_COPY/config/nvim/lazy-lock.json" "<<<<<<<"
}

test_update_needs_a_git_copy() {
  published_ducal
  rm -rf "$DUCAL_COPY/.git"
  "$DUCAL_COPY/bin/ducal" update >"$SANDBOX/out" 2>&1; assert_eq "$?" "1"
  assert_contains "$SANDBOX/out" "boot.sh"
}

test_migrate_stops_at_a_failure_and_retries_it() {
  published_ducal
  add_migration "$DUCAL_COPY" 20270101-one 'echo "migration one" >> "$STUB_LOG"'
  # a failed command halfway stops the migration
  add_migration "$DUCAL_COPY" 20270102-two $'[[ -f "$HOME/ready" ]]\necho "migration two" >> "$STUB_LOG"'
  add_migration "$DUCAL_COPY" 20270103-three 'echo "migration three" >> "$STUB_LOG"'
  "$DUCAL_COPY/bin/ducal" update >"$SANDBOX/out" 2>&1; assert_eq "$?" "1"
  assert_contains "$SANDBOX/out" "20270102-two"
  assert_eq "$(grep '^migration' "$STUB_LOG" | xargs)" "migration one"
  touch "$HOME/ready"
  "$DUCAL_COPY/bin/ducal" update >/dev/null 2>&1; assert_eq "$?" "0"
  assert_eq "$(grep '^migration' "$STUB_LOG" | xargs)" "migration one migration two migration three"
}

test_a_new_install_skips_old_migrations_and_a_reinstall_runs_them() {
  stub_preflight
  published_ducal
  add_migration "$DUCAL_COPY" 20270101-one 'echo "migration one" >> "$STUB_LOG"'
  DUCAL_GROUPS=none "$DUCAL_COPY/install.sh" >"$SANDBOX/out" 2>&1; assert_eq "$?" "0" "$(tail -5 "$SANDBOX/out")"
  assert_not_contains "$STUB_LOG" "migration one"
  add_migration "$DUCAL_COPY" 20270102-two 'echo "migration two" >> "$STUB_LOG"'
  DUCAL_GROUPS=none "$DUCAL_COPY/install.sh" >/dev/null 2>&1; assert_eq "$?" "0"
  assert_eq "$(grep '^migration' "$STUB_LOG" | xargs)" "migration two"
}

test_a_first_install_that_failed_halfway_is_still_new() {
  stub_preflight
  published_ducal
  add_migration "$DUCAL_COPY" 20270101-one 'echo "migration one" >> "$STUB_LOG"'
  echo false > "$DUCAL_COPY/install/45-boom.sh"
  DUCAL_GROUPS=none "$DUCAL_COPY/install.sh" >/dev/null 2>&1; assert_eq "$?" "1"
  rm "$DUCAL_COPY/install/45-boom.sh"
  DUCAL_GROUPS=none "$DUCAL_COPY/install.sh" >/dev/null 2>&1; assert_eq "$?" "0"
  assert_not_contains "$STUB_LOG" "migration one"
}

test_help_lists_update_and_every_command() {
  "$ROOT/bin/ducal" help > "$SANDBOX/out"
  assert_contains "$SANDBOX/out" "ducal update"
  assert_contains "$SANDBOX/out" "ducal help"
}

# ---------------------------------------------------------------- menu
# stub_menu ANSWER... — an fzf that picks these entries, one per menu (their id,
# the first field), then presses Esc. What each menu offered goes to $SANDBOX/menus.
stub_menu() {
  printf '%s\n' "$@" > "$SANDBOX/answers"
  cat > "$SANDBOX/stubs/fzf" <<EOF
#!/usr/bin/env bash
input=\$(cat)
printf '%s\n' "fzf \$*" "\$input" >> "$SANDBOX/menus"
answer=\$(head -1 "$SANDBOX/answers"); sed -i 1d "$SANDBOX/answers"
[[ -n \$answer && \$answer != ESC ]] || exit 130
grep -m1 -F -- "\$answer"\$'\t' <<<"\$input" || { echo "no entry: \$answer" >> "$SANDBOX/menus"; exit 130; }
EOF
  local cmd
  for cmd in loginctl gnome-session-quit; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "$STUB_LOG"\n' "$cmd" > "$SANDBOX/stubs/$cmd"
  done
  chmod +x "$SANDBOX/stubs"/*
}

test_menu_changes_the_theme() {
  stub_menu theme gruvbox
  "$ROOT/bin/ducal" menu </dev/null >"$SANDBOX/out" 2>&1; assert_eq "$?" "0" "$(cat "$SANDBOX/out")"
  assert_eq "$(cat "$HOME/.config/ducal/current")" "gruvbox"
  assert_eq "$(grep -c '^fzf' "$SANDBOX/menus")" "2" "closes after choosing"
}

test_menu_esc_goes_back_then_closes() {
  stub_menu theme ESC ESC
  "$ROOT/bin/ducal" menu </dev/null >/dev/null 2>&1; assert_eq "$?" "0"
  assert_eq "$(grep -c '^fzf' "$SANDBOX/menus")" "3"
  [[ ! -e $HOME/.config/ducal/current ]] || fail "theme changed"
}

test_menu_sets_a_wallpaper_from_the_pictures_folder() {
  local pics="$HOME/My Pictures"
  mkdir -p "$pics/sub" "$HOME/.config"
  printf '#!/usr/bin/env bash\necho "%s"\n' "$pics" > "$SANDBOX/stubs/xdg-user-dir"
  printf '\x89PNG\r\n\x1a\n\0\0\0\rIHDR\0\0\0\1\0\0\0\1\x08\2\0\0\0' > "$pics/sub/a b.png"
  echo text > "$pics/notes.txt"
  stub_menu wallpaper "$pics/sub/a b.png"
  "$ROOT/bin/ducal" menu </dev/null >"$SANDBOX/out" 2>&1; assert_eq "$?" "0" "$(cat "$SANDBOX/out")"
  [[ -f $HOME/.config/ducal/wallpaper.png ]] || fail "wallpaper not set: $(cat "$SANDBOX/menus")"
  assert_not_contains "$SANDBOX/menus" "notes.txt"
  stub_menu wallpaper reset
  "$ROOT/bin/ducal" menu </dev/null >/dev/null 2>&1
  [[ ! -e $HOME/.config/ducal/wallpaper.png ]] || fail "wallpaper not reset"
}

test_menu_shows_the_shortcuts_and_comes_back() {
  stub_menu keys
  "$ROOT/bin/ducal" menu </dev/null >/dev/null 2>&1
  assert_contains "$SANDBOX/menus" "Super+Q  →  Close the focused window"
  assert_eq "$(grep -c '^fzf' "$SANDBOX/menus")" "3"
}

test_menu_installs_one_app_and_nothing_else() {
  stub_package_tools
  fake_cmd rustup; fake_cmd cargo; fake_cmd rustc
  stub_menu install rust
  "$ROOT/bin/ducal" menu </dev/null >"$SANDBOX/out" 2>&1; assert_eq "$?" "0" "$(cat "$SANDBOX/out")"
  assert_contains "$SANDBOX/out" "Extra ready: rust"
  assert_not_contains "$SANDBOX/out" "Terminal tools ready"
  assert_not_contains "$SANDBOX/out" "Desktop apps ready"
}

test_menu_system_entries_run_the_session_commands() {
  local entry expected
  for entry in "lock|loginctl lock-session" "suspend|systemctl suspend" "logout|gnome-session-quit --logout" \
    "restart|gnome-session-quit --reboot" "shutdown|gnome-session-quit --power-off"; do
    stub_menu system "${entry%%|*}"
    : > "$STUB_LOG"
    "$ROOT/bin/ducal" menu </dev/null >/dev/null 2>&1; assert_eq "$?" "0" "$entry"
    expected=${entry#*|}
    # it runs on its own, so closing the menu window does not stop it
    for _ in {1..30}; do grep -qxF -- "$expected" "$STUB_LOG" && break; sleep 0.1; done
    assert_eq "$(cat "$STUB_LOG")" "$expected"
  done
}

test_menu_without_gnome_only_offers_what_works_there() {
  stub_menu ESC
  DUCAL_NO_GNOME=1 "$ROOT/bin/ducal" menu </dev/null >/dev/null 2>&1; assert_eq "$?" "0"
  assert_contains "$SANDBOX/menus" "theme"
  assert_contains "$SANDBOX/menus" "update"
  local id
  for id in wallpaper keys webapps system; do assert_not_contains "$SANDBOX/menus" "$id"$'\t'; done
}

test_menu_window_opens_kitty_with_its_own_class() {
  stub_menu
  printf '#!/usr/bin/env bash\necho "kitty $*" >> "$STUB_LOG"\n' > "$SANDBOX/stubs/kitty"; chmod +x "$SANDBOX/stubs/kitty"
  "$ROOT/bin/ducal" menu --window >/dev/null 2>&1; assert_eq "$?" "0"
  sleep 0.3 # kitty runs on its own
  assert_contains "$STUB_LOG" "--class ducal-menu"
  assert_contains "$STUB_LOG" "$ROOT/bin/ducal menu"
}

# GNOME runs shortcuts with the session's PATH, which may lack ~/.local/bin
test_menu_window_finds_kitty_in_local_bin() {
  mkdir -p "$HOME/.local/bin"
  printf '#!/usr/bin/env bash\necho "kitty $*" >> "$STUB_LOG"\n' > "$HOME/.local/bin/kitty"; chmod +x "$HOME/.local/bin/kitty"
  PATH="$SANDBOX/stubs:/usr/bin:/bin" "$ROOT/bin/ducal" menu --window >"$SANDBOX/out" 2>&1; assert_eq "$?" "0" "$(cat "$SANDBOX/out")"
  sleep 0.3
  assert_contains "$STUB_LOG" "--class ducal-menu"
}

test_menu_needs_fzf() {
  PATH="$SANDBOX/stubs:$(no_fzf_path)" "$ROOT/bin/ducal" menu </dev/null >"$SANDBOX/out" 2>&1; assert_eq "$?" "1"
  assert_contains "$SANDBOX/out" "sudo apt install fzf"
}

# The host's commands without its fzf
no_fzf_path() {
  mkdir -p "$SANDBOX/bin"
  ln -sf /usr/bin/* "$SANDBOX/bin/" 2>/dev/null; rm -f "$SANDBOX/bin/fzf"
  echo "$SANDBOX/bin"
}

# fake_forge — Forge installed, with one rule of its own
fake_forge() {
  FORGE_RULES="$HOME/.config/forge/config/windows.json"
  local ext="$HOME/.local/share/gnome-shell/extensions/forge@jmmaranan.com/config"
  mkdir -p "$ext" "$(dirname "$FORGE_RULES")"
  echo '{"overrides":[{"wmClass":"Guake","mode":"float"}]}' > "$ext/windows.json"
}
rules() { python3 -c 'import json,sys; print(" ".join(r["wmClass"] + ":" + r["mode"] for r in json.load(open(sys.argv[1]))["overrides"]))' "$FORGE_RULES"; }
float_menu() { bash -c "set -e; source '$ROOT/lib/common.sh'; source '$ROOT/lib/gnome.sh'; forge_float ducal-menu" >"$SANDBOX/out" 2>&1; }

test_forge_float_keeps_the_users_rules_and_adds_ours_once() {
  fake_forge
  echo '{"overrides":[{"wmClass":"mine","mode":"tile"}],"other":1}' > "$FORGE_RULES"
  float_menu; assert_eq "$?" "0"; float_menu
  assert_eq "$(rules)" "mine:tile ducal-menu:float"
  assert_contains "$FORGE_RULES" '"other": 1'
  assert_eq "$(ls "$(dirname "$FORGE_RULES")")" "windows.json" "no backup of a good file"
}

# Forge does not start at all with an empty or broken rules file
test_forge_float_repairs_an_empty_or_broken_rules_file() {
  fake_forge
  : > "$FORGE_RULES"
  float_menu; assert_eq "$?" "0" "$(cat "$SANDBOX/out")"
  assert_eq "$(rules)" "Guake:float ducal-menu:float"
  assert_contains "$SANDBOX/out" "Log out and back in"
  echo '{"overrides": [' > "$FORGE_RULES"
  float_menu; assert_eq "$?" "0"
  assert_eq "$(rules)" "Guake:float ducal-menu:float"
  assert_eq "$(cat "$FORGE_RULES".ducal-backup-*)" '{"overrides": ['
  rm "$FORGE_RULES"
  float_menu; assert_eq "$(rules)" "Guake:float ducal-menu:float" "missing file"
}

test_forge_float_does_nothing_without_forge() {
  float_menu; assert_eq "$?" "0"
  [[ ! -e $HOME/.config/forge ]] || fail "created Forge settings"
}

test_gnome_module_puts_the_menu_on_super_alt_space() {
  stub_gnome_tools
  fake_forge
  fake_cmd kitty; fake_cmd fzf
  "$ROOT/install.sh" --only gnome >"$SANDBOX/out" 2>&1; assert_eq "$?" "0" "$(tail -5 "$SANDBOX/out")"
  local key=/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/ducal-menu/
  assert_contains "$STUB_LOG" "dconf write ${key}command '$HOME/.local/bin/ducal menu --window'"
  assert_contains "$STUB_LOG" "dconf write ${key}binding '<Super><Alt>space'"
  assert_contains "$SANDBOX/dconf-loaded" "center-new-windows=true"
  assert_eq "$(rules)" "Guake:float ducal-menu:float"
}

# A desktop from before the menu gets it with `ducal update`; a terminal-only one
# gets fzf and no shortcuts
test_menu_migration_brings_the_menu_to_an_existing_desktop() {
  stub_gnome_tools
  fake_forge
  : > "$FORGE_RULES"
  fake_cmd kitty; fake_cmd fzf
  dconf write /org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/ducal-launcher/binding "'<Super>space'"
  "$ROOT/bin/ducal" migrate >"$SANDBOX/out" 2>&1; assert_eq "$?" "0" "$(cat "$SANDBOX/out")"
  assert_contains "$STUB_LOG" "custom-keybindings/ducal-menu/binding '<Super><Alt>space'"
  assert_contains "$STUB_LOG" "gsettings set org.gnome.mutter center-new-windows true"
  assert_eq "$(rules)" "Guake:float ducal-menu:float"
}

test_menu_migration_leaves_a_terminal_only_install_without_shortcuts() {
  stub_gnome_tools
  fake_cmd fzf
  DUCAL_NO_GNOME=1 "$ROOT/bin/ducal" migrate >"$SANDBOX/out" 2>&1; assert_eq "$?" "0" "$(cat "$SANDBOX/out")"
  assert_not_contains "$STUB_LOG" "ducal-menu"
}

test_menu_wallpapers_follow_a_linked_pictures_folder() {
  mkdir -p "$SANDBOX/disk"; echo x > "$SANDBOX/disk/a.png"; ln -s "$SANDBOX/disk" "$HOME/Pictures"
  printf '#!/usr/bin/env bash\necho "$HOME/Pictures"\n' > "$SANDBOX/stubs/xdg-user-dir"
  stub_menu wallpaper ESC ESC
  "$ROOT/bin/ducal" menu </dev/null >/dev/null 2>&1
  assert_contains "$SANDBOX/menus" "$HOME/Pictures/a.png"
}

test_forge_float_keeps_a_linked_rules_file_linked() {
  fake_forge
  mkdir "$HOME/dotfiles"; ln -s "$HOME/dotfiles/w.json" "$FORGE_RULES"
  echo '{"overrides":[]}' > "$HOME/dotfiles/w.json"
  float_menu
  assert_link "$FORGE_RULES" "$HOME/dotfiles/w.json"
  assert_eq "$(rules)" "ducal-menu:float"
  echo broken > "$HOME/dotfiles/w.json"
  float_menu
  assert_link "$FORGE_RULES" "$HOME/dotfiles/w.json"
  assert_eq "$(rules)" "Guake:float ducal-menu:float"
  assert_eq "$(cat "$HOME"/dotfiles/w.json.ducal-backup-*)" "broken"
}

test_gnome_module_repairs_forge_even_without_the_menu() {
  stub_gnome_tools
  fake_forge; : > "$FORGE_RULES"
  PATH="$SANDBOX/stubs:$(no_fzf_path)" "$ROOT/install.sh" --only gnome >"$SANDBOX/out" 2>&1; assert_eq "$?" "0"
  assert_contains "$SANDBOX/out" "No menu on Super+Alt+Space"
  assert_eq "$(rules)" "Guake:float ducal-menu:float"
}

# A release without fzf must not block the migrations that come after
test_menu_migration_goes_on_when_the_release_has_no_fzf() {
  stub_gnome_tools
  fake_forge; fake_cmd kitty; touch "$SANDBOX/no-fzf"
  dconf write /org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/ducal-launcher/binding "'<Super>space'"
  PATH="$SANDBOX/stubs:$(no_fzf_path)" "$ROOT/bin/ducal" migrate >"$SANDBOX/out" 2>&1; assert_eq "$?" "0" "$(cat "$SANDBOX/out")"
  assert_contains "$SANDBOX/out" "needs fzf and kitty"
  assert_not_contains "$STUB_LOG" "ducal-menu/binding"
}

# ---------------------------------------------------------------- themes
test_every_theme_is_complete() {
  local dir name f v lua="$ROOT/config/nvim/lua/plugins/colorscheme.lua"
  for dir in "$ROOT"/themes/*/; do
    name=$(basename "$dir")
    for f in palette.env kitty.conf fish.fish starship.toml lazygit.yml; do
      [[ -s $dir/$f ]] || fail "$name has no $f"
    done
    (
      set -u
      source "$dir/palette.env"
      for v in BG BG_ALT BG_HOVER FG FG_DIM MUTED BORDER ACCENT; do
        [[ ${!v} =~ ^#[0-9a-f]{6}$ ]] || echo "$v is not a color: ${!v}"
      done
      [[ $BG_RGB == "$((16#${BG:1:2})), $((16#${BG:3:2})), $((16#${BG:5:2}))" ]] || echo "BG_RGB is not BG"
      : "$NAME" "$GTK_THEME" "$ICON_THEME" "$VSCODE_THEME" "$YAZI_FLAVOR"
      grep -qF "[\"$name\"] = \"$NVIM_COLORSCHEME\"" "$lua" || echo "Neovim does not know it"
      # btop has it, or the theme brings its own
      [[ $BTOP_THEME != ducal-* || -s $dir/btop.theme ]] || echo "no btop.theme"
      python3 -c 'import sys,tomllib; tomllib.load(open(sys.argv[1], "rb"))' "$dir/starship.toml" || echo "bad starship.toml"
    ) > "$SANDBOX/problems" 2>&1
    [[ ! -s $SANDBOX/problems ]] || fail "$name: $(cat "$SANDBOX/problems")"
  done
}

# stub_theme_downloads — git, whose clones hold a GTK theme or an installer that
# makes one, plus sassc, ya and code. Nothing leaves the sandbox.
stub_theme_downloads() {
  local s="$SANDBOX/stubs"
  cat > "$s/git" <<'EOF'
#!/usr/bin/env bash
echo "git $*" >> "$STUB_LOG"
[[ $1 == clone ]] || exit 0
[[ ! -f $(dirname "$STUB_LOG")/offline ]] || exit 128
dest="${@: -1}"
mkdir -p "$dest/themes" "$dest/gtk-4.0" "$dest/.git" "$dest/kde"
touch "$dest/gtk-4.0/gtk.css"
cat > "$dest/themes/install.sh" <<'EOS'
#!/usr/bin/env bash
echo "gtk-install $*" >> "$STUB_LOG"
gsettings set org.gnome.desktop.interface gtk-theme Wrong-Light # Catppuccin's does
dconf write /org/gnome/shell/extensions/user-theme/name Wrong-Light
while [[ $# -gt 0 ]]; do [[ $1 == -d ]] && out=$2; shift; done
mkdir -p "$out/$(cat "$(dirname "$STUB_LOG")/gtk-name")/gtk-4.0"
read -rsn1 _ || exit 1 # like Catppuccin's, waits for a key at the end
EOS
chmod +x "$dest/themes/install.sh"
EOF
  printf '#!/usr/bin/env bash\necho "ya $*" >> "$STUB_LOG"\n' > "$s/ya"
  printf '#!/usr/bin/env bash\necho "code $*" >> "$STUB_LOG"\n' > "$s/code"
  printf '#!/usr/bin/env bash\n' > "$s/sassc"
  chmod +x "$s"/*
}

test_theme_downloads_what_it_needs_the_first_time_only() {
  stub_theme_downloads
  echo Catppuccin-Mauve-Dark > "$SANDBOX/gtk-name"
  mkdir -p "$HOME/.config/Code/User"; echo '{"workbench.colorTheme": "Tokyo Night"}' > "$HOME/.config/Code/User/settings.json"
  export TMPDIR="$SANDBOX/tmp"; mkdir "$TMPDIR"
  "$ROOT/bin/ducal" theme catppuccin >"$SANDBOX/out" 2>&1; assert_eq "$?" "0" "$(cat "$SANDBOX/out")"
  assert_contains "$STUB_LOG" "https://github.com/Fausto-Korpsvart/Catppuccin-GTK-Theme"
  assert_contains "$STUB_LOG" "gtk-install -a mauve -m dark"
  assert_not_contains "$STUB_LOG" "Wrong-Light"
  [[ -d $HOME/.themes/Catppuccin-Mauve-Dark/gtk-4.0 ]] || fail "GTK theme not installed"
  assert_contains "$STUB_LOG" "gsettings set org.gnome.desktop.interface gtk-theme Catppuccin-Mauve-Dark"
  assert_contains "$STUB_LOG" "ya pkg add yazi-rs/flavors:catppuccin-mocha"
  assert_contains "$STUB_LOG" "code --install-extension Catppuccin.catppuccin-vsc"
  assert_eq "$(ls -A "$TMPDIR")" "" "downloads left behind"
  mkdir -p "$HOME/.config/yazi/flavors/catppuccin-mocha.yazi" "$HOME/.vscode/extensions/catppuccin.catppuccin-vsc-3.0.0"
  : > "$STUB_LOG"
  "$ROOT/bin/ducal" theme catppuccin >/dev/null 2>&1
  assert_eq "$(grep -cE '^(git|ya|code|gtk-install) ' "$STUB_LOG")" "0" "nothing again"
  unset TMPDIR
}

test_theme_nord_uses_the_repository_as_the_gtk_theme() {
  stub_theme_downloads
  "$ROOT/bin/ducal" theme nord >"$SANDBOX/out" 2>&1; assert_eq "$?" "0" "$(cat "$SANDBOX/out")"
  [[ -f $HOME/.themes/Nordic/gtk-4.0/gtk.css ]] || fail "Nordic not installed"
  [[ ! -e $HOME/.themes/Nordic/.git ]] || fail "kept the repository"
  [[ ! -e $HOME/.themes/Nordic/kde ]] || fail "kept the KDE theme"
  assert_not_contains "$STUB_LOG" "gtk-install"
}

test_theme_offline_still_applies_with_a_note() {
  stub_theme_downloads; touch "$SANDBOX/offline"
  "$ROOT/bin/ducal" theme nord >"$SANDBOX/out" 2>&1; assert_eq "$?" "0"
  assert_contains "$SANDBOX/out" "GTK theme Nordic is not installed"
  assert_eq "$(cat "$HOME/.config/ducal/current")" "nord"
  [[ ! -e $HOME/.themes/Nordic ]] || fail "half-made theme left behind"
}

test_theme_without_gnome_downloads_no_desktop_theme() {
  stub_theme_downloads
  DUCAL_NO_GNOME=1 "$ROOT/bin/ducal" theme nord >/dev/null 2>&1; assert_eq "$?" "0"
  assert_not_contains "$STUB_LOG" "git clone"
  assert_contains "$STUB_LOG" "ya pkg add AdithyanA2005/nord"
}

test_theme_brings_its_own_btop_colors() {
  stub_theme_downloads
  mkdir -p "$HOME/.config/btop"; echo 'color_theme = "x"' > "$HOME/.config/btop/btop.conf"
  DUCAL_NO_GNOME=1 "$ROOT/bin/ducal" theme kanagawa >/dev/null 2>&1
  local link="$HOME/.config/btop/themes/ducal-kanagawa.theme"
  assert_link "$link" "$ROOT/themes/kanagawa/btop.theme"
  assert_eq "$(cat "$HOME/.config/btop/btop.conf")" "color_theme = \"$link\""
}

# ---------------------------------------------------------------- web apps
# stub_web — a Chrome that only logs, and an icon finder that writes a PNG without
# touching the network, or finds nothing when $SANDBOX/no-icon exists.
stub_web() {
  APPS="$HOME/.local/share/applications"
  fake_cmd gio
  printf '#!/usr/bin/env bash\necho "chrome $*" >> "$STUB_LOG"\n' > "$SANDBOX/stubs/google-chrome"
  cat > "$SANDBOX/stubs/python3" <<EOF
#!/usr/bin/env bash
if [[ \$* == *webapp-icon.py* ]]; then
  echo "icon \${*: -2}" >> "\$STUB_LOG"
  [[ ! -f "$SANDBOX/no-icon" ]] || exit 1
  echo png > "\${@: -1}.png"; echo "\${@: -1}.png"; exit 0
fi
exec /usr/bin/python3 "\$@"
EOF
  printf '#!/usr/bin/env bash\nexit 1\n' > "$SANDBOX/stubs/xdg-settings"
  chmod +x "$SANDBOX/stubs"/*
}
webapp() { "$ROOT/bin/ducal" webapp "$@" >"$SANDBOX/out" 2>&1; }

test_webapp_add_creates_an_app_with_its_own_window_and_icon() {
  stub_web
  webapp add "WhatsApp" https://web.whatsapp.com; assert_eq "$?" "0" "$(cat "$SANDBOX/out")"
  local f="$APPS/ducal-webapp-whatsapp.desktop"
  assert_contains "$f" "Name=WhatsApp"
  assert_contains "$f" 'Exec=google-chrome "--app=https://web.whatsapp.com"'
  assert_contains "$f" "Icon=$HOME/.local/share/icons/ducal-webapps/whatsapp.png"
  assert_contains "$f" "StartupWMClass=web.whatsapp.com"
  if command -v desktop-file-validate >/dev/null; then
    desktop-file-validate "$f" >"$SANDBOX/v" 2>&1 || fail "$(cat "$SANDBOX/v")"
  fi
  assert_contains "$SANDBOX/out" "Super+Space"
}

test_webapp_known_sites_get_their_icon_by_address() {
  stub_web
  webapp add Agenda calendar.google.com
  assert_contains "$STUB_LOG" "icon https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/google-calendar.png"
  : > "$STUB_LOG"
  webapp add Evil https://calendar.google.com.example.org
  assert_not_contains "$STUB_LOG" "google-calendar.png"
}

test_webapp_window_class_follows_the_address() {
  stub_web
  webapp add Lib "https://music.youtube.com/library/x?a=50%25"
  assert_contains "$APPS/ducal-webapp-lib.desktop" "StartupWMClass=music.youtube.com__library_x"
  # % is special in desktop files
  assert_contains "$APPS/ducal-webapp-lib.desktop" '"--app=https://music.youtube.com/library/x?a=50%%25"'
  webapp add Local "http://localhost:3000/"
  assert_contains "$APPS/ducal-webapp-local.desktop" "StartupWMClass=localhost"
  webapp add Plain example.com
  assert_contains "$APPS/ducal-webapp-plain.desktop" '"--app=https://example.com"'
  webapp add Port localhost:8080
  assert_contains "$APPS/ducal-webapp-port.desktop" '"--app=https://localhost:8080"'
}

test_webapp_rejects_bad_names_and_addresses() {
  stub_web
  local url
  for url in 'javascript:alert(1)' 'file:///etc/passwd' 'https://a.b/"; x' 'https://a.b/$(id)' 'https://a.b/`id`' 'https://' 'not a url' '--flag' $'https://a.b\nExec=x'; do
    webapp add X "$url"; assert_eq "$?" "1" "$url"
  done
  webapp add $'Evil\nExec=x' https://a.b; assert_eq "$?" "1" "newline"
  webapp add '***' https://a.b; assert_eq "$?" "1" "no letters"
  webapp add OnlyName; assert_eq "$?" "1" "no address"
  assert_eq "$(ls "$APPS" 2>/dev/null)" ""
}

test_webapp_without_an_icon_gets_its_initial() {
  stub_web; touch "$SANDBOX/no-icon"
  webapp add "<Ñandú> & co" https://a.b; assert_eq "$?" "0" "$(cat "$SANDBOX/out")"
  local icon; icon=$(sed -n 's/^Icon=//p' "$APPS"/ducal-webapp-*.desktop)
  /usr/bin/python3 -c 'import sys,xml.dom.minidom as m; assert m.parse(sys.argv[1]).getElementsByTagName("text")[0].firstChild.data == sys.argv[2]' "$icon" "Ñ" || fail "icon: $(cat "$icon")"
}

test_webapp_uses_your_own_icon_file() {
  stub_web
  printf '\x89PNG\r\n\x1a\n\0\0\0\rIHDR\0\0\0\1\0\0\0\1\x08\2\0\0\0' > "$SANDBOX/my.png"
  webapp add Mine https://a.b "$SANDBOX/my.png"; assert_eq "$?" "0"
  cmp -s "$SANDBOX/my.png" "$HOME/.local/share/icons/ducal-webapps/mine.png" || fail "icon not copied"
  echo text > "$SANDBOX/my.txt"
  webapp add Other https://a.b "$SANDBOX/my.txt"; assert_eq "$?" "1"
  [[ ! -e $APPS/ducal-webapp-other.desktop ]] || fail "created without its icon"
}

test_webapp_lists_and_removes_only_its_own() {
  stub_web
  webapp add "My App" https://a.b
  echo mine > "$APPS/other.desktop"
  webapp; assert_contains "$SANDBOX/out" "My App"; assert_contains "$SANDBOX/out" "https://a.b"
  webapp remove "my app"; assert_eq "$?" "0"
  assert_eq "$(ls "$APPS")" "other.desktop"
  assert_eq "$(ls "$HOME/.local/share/icons/ducal-webapps")" ""
  webapp remove "../other"; assert_eq "$?" "1"
  webapp remove "***"; assert_eq "$?" "1"
  [[ -f $APPS/other.desktop ]] || fail "removed another app"
}

# only_browsers NAME... — a PATH with the host's commands and just these browsers
only_browsers() {
  local dir="$SANDBOX/some" c
  mkdir "$dir"
  for c in python3 bash env cat sed cut file mkdir cp column basename dirname readlink grep date rm; do
    ln -s "$(type -P "$c")" "$dir/$c"
  done
  for c in "$@"; do printf '#!/usr/bin/env bash\n' > "$dir/$c"; chmod +x "$dir/$c"; done
  cp "$SANDBOX/stubs/python3" "$SANDBOX/stubs/xdg-settings" "$dir/" --remove-destination
  echo "$dir"
}

test_webapp_prefers_your_default_browser() {
  stub_web
  printf '#!/usr/bin/env bash\necho brave-browser.desktop\n' > "$SANDBOX/stubs/xdg-settings"
  local path; path=$(only_browsers google-chrome brave-browser firefox)
  PATH=$path webapp add A https://a.b; assert_eq "$?" "0" "$(cat "$SANDBOX/out")"
  assert_contains "$APPS/ducal-webapp-a.desktop" "Exec=brave-browser "
}

test_webapp_needs_a_chromium_browser() {
  stub_web
  local path; path=$(only_browsers firefox)
  PATH=$path webapp add B https://a.b; assert_eq "$?" "1"
  assert_contains "$SANDBOX/out" "Web apps need Chrome"
}

test_menu_adds_and_removes_web_apps() {
  stub_web
  stub_menu webapps WhatsApp
  "$ROOT/bin/ducal" menu </dev/null >"$SANDBOX/out" 2>&1; assert_eq "$?" "0" "$(cat "$SANDBOX/out")"
  assert_contains "$APPS/ducal-webapp-whatsapp.desktop" "https://web.whatsapp.com"
  stub_menu webapps other
  printf 'My Site\nexample.com\n' | "$ROOT/bin/ducal" menu >"$SANDBOX/out" 2>&1; assert_eq "$?" "0" "$(cat "$SANDBOX/out")"
  assert_contains "$APPS/ducal-webapp-my-site.desktop" "https://example.com"
  stub_menu webapps "remove:My Site"
  "$ROOT/bin/ducal" menu </dev/null >/dev/null 2>&1
  assert_eq "$(ls "$APPS")" "ducal-webapp-whatsapp.desktop"
}

test_menu_opens_a_web_app_right_after_adding_it() {
  stub_web
  printf '#!/usr/bin/env bash\necho "gio $*" >> "$STUB_LOG"\n' > "$SANDBOX/stubs/gio"; chmod +x "$SANDBOX/stubs/gio"
  stub_menu webapps other
  printf 'My Site\nexample.com\n' | "$ROOT/bin/ducal" menu >/dev/null 2>&1
  sleep 0.3
  assert_contains "$STUB_LOG" "gio launch $APPS/ducal-webapp-my-site.desktop"
  # not when it could not be added, nor when removing, nor from the command line
  : > "$STUB_LOG"
  stub_menu webapps other
  printf 'Bad\njavascript:x\n' | "$ROOT/bin/ducal" menu >/dev/null 2>&1; assert_eq "$?" "1"
  webapp add Other https://a.b
  stub_menu webapps "remove:My Site"
  "$ROOT/bin/ducal" menu </dev/null >/dev/null 2>&1
  sleep 0.3
  assert_not_contains "$STUB_LOG" "gio launch"
}

# The real icon finder, against a small web server in the sandbox
test_webapp_icon_finder_picks_the_biggest_icon_of_the_site() {
  local site="$SANDBOX/site" port pid
  mkdir -p "$site/small"
  /usr/bin/python3 - "$site" <<'EOF'
import struct, sys, zlib
def png(path, size):
    chunk = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
    rows = (b"\0" + b"\x20\x40\x80" * size) * size
    open(path, "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))
for size in (16, 64, 192):
    png("%s/i%d.png" % (sys.argv[1], size), size)
EOF
  echo '<html><link rel="icon" href="i16.png" sizes="16x16"><link rel="icon" sizes="512x512" href="missing.png"><link rel=manifest href="/m.json"><link rel="apple-touch-icon" href="/i64.png" sizes="64x64">' > "$site/index.html"
  echo '{"icons":[{"src":"i192.png","sizes":"192x192"}]}' > "$site/m.json"
  echo '<link rel="icon" href="/i16.png">' > "$site/small/index.html"
  (cd "$site" && exec /usr/bin/python3 -u -m http.server 0 --bind 127.0.0.1) >"$SANDBOX/server" 2>&1 &
  pid=$!
  for _ in {1..50}; do
    port=$(sed -n 's/.* port \([0-9]*\).*/\1/p' "$SANDBOX/server")
    [[ -n $port ]] && break
    sleep 0.1
  done
  assert_eq "$(/usr/bin/python3 -I "$ROOT/lib/webapp-icon.py" "http://127.0.0.1:$port/" "$SANDBOX/found")" "$SANDBOX/found.png"
  cmp -s "$SANDBOX/found.png" "$site/i192.png" || fail "not the biggest icon"
  # a tiny icon would look blurry: none is better
  /usr/bin/python3 -I "$ROOT/lib/webapp-icon.py" "http://127.0.0.1:$port/small/" "$SANDBOX/tiny" >/dev/null
  assert_eq "$?" "1" "tiny icon"
  kill "$pid"; wait "$pid" 2>/dev/null
}

# ---------------------------------------------------------------- doctor
# healthy_desktop — a full ducal desktop where everything works. Each value can be
# changed afterwards: $SANDBOX/states (UUID STATE), $SANDBOX/gs (gsettings, KEY VALUE)
# and $SANDBOX/dc (dconf, PATH VALUE). $SANDBOX/no-session, no-ulauncher: broken parts.
healthy_desktop() {
  local s="$SANDBOX/stubs" c id keys=/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings
  local ext="$HOME/.local/share/gnome-shell/extensions" uuids
  uuids=$(bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/gnome.sh'; printf '%s\n' \"\${DUCAL_EXTENSIONS[@]}\"")
  for c in git fish nvim starship btop rg fd gh lazygit yazi claude opencode fzf kitty ulauncher ulauncher-toggle; do fake_cmd "$c"; done
  printf '#!/usr/bin/env bash\necho "Avail"; cat "%s" 2>/dev/null || echo 99999999\n' "$SANDBOX/free" > "$s/df"
  printf '#!/usr/bin/env bash\necho "/f/JetBrainsMonoNerdFont-Regular.ttf: JetBrainsMono Nerd Font"\n' > "$s/fc-list"
  printf '#!/usr/bin/env bash\n[[ ! -f "%s" ]]\n' "$SANDBOX/no-ulauncher" > "$s/systemctl"
  touch "$SANDBOX/copyq-running"
  for id in $uuids; do mkdir -p "$ext/$id"; echo "$id ACTIVE"; done > "$SANDBOX/states"
  cat > "$s/gnome-extensions" <<EOF
#!/usr/bin/env bash
[[ ! -f "$SANDBOX/no-session" ]] || exit 1
[[ \$1 == info ]] && echo "  State: \$(sed -n "s/^\$2 //p" "$SANDBOX/states")"
exit 0
EOF
  printf '#!/usr/bin/env bash\necho "gsettings $*" >> "$STUB_LOG"\nsed -n "s|^$3 ||p" "%s"\n' "$SANDBOX/gs" > "$s/gsettings"
  printf '#!/usr/bin/env bash\necho "dconf $*" >> "$STUB_LOG"\nsed -n "s|^$2 ||p" "%s"\n' "$SANDBOX/dc" > "$s/dconf"
  printf '#!/usr/bin/env bash\n[[ -f "%s" ]] && echo "(true,)" || echo "(false,)"\n' "$SANDBOX/locked" > "$s/gdbus"
  chmod +x "$s"/*
  cat > "$SANDBOX/gs" <<EOF
disable-user-extensions false
enabled-extensions [$(sed "s/.*/'&'/" <<<"$uuids" | paste -sd,)]
custom-keybindings ['$keys/mine/', '$keys/ducal-launcher/', '$keys/ducal-clipboard/', '$keys/ducal-menu/']
gtk-theme 'Tokyonight-Dark'
icon-theme 'Tela-circle-dark'
picture-uri-dark 'file://$HOME/my%20wall.png'
EOF
  cat > "$SANDBOX/dc" <<EOF
$keys/ducal-launcher/command 'ulauncher-toggle'
$keys/ducal-launcher/binding '<Super>space'
$keys/ducal-clipboard/command 'copyq showAt'
$keys/ducal-clipboard/binding '<Shift><Super>v'
$keys/ducal-menu/command '$HOME/.local/bin/ducal menu --window'
$keys/ducal-menu/binding '<Super><Alt>space'
EOF
  mkdir -p "$HOME/.themes/Tokyonight-Dark" "$HOME/.themes/Ducal/gnome-shell" "$HOME/.icons/Tela-circle-dark" \
    "$HOME/.config"/{ducal,fish/conf.d,kitty,lazygit,forge/config} "$HOME/.local/bin"
  touch "$HOME/my wall.png" "$HOME/.themes/Ducal/gnome-shell/gnome-shell.css"
  echo '{"overrides":[]}' > "$HOME/.config/forge/config/windows.json"
  local t="$ROOT/themes/tokyo-night"
  ln -sfn "$ROOT/bin/ducal" "$HOME/.local/bin/ducal"
  ln -sfn "$ROOT/config/fish/config.fish" "$HOME/.config/fish/config.fish"
  ln -sfn "$ROOT/config/nvim" "$HOME/.config/nvim"
  ln -sfn "$ROOT/config/kitty/kitty.conf" "$HOME/.config/kitty/kitty.conf"
  ln -sfn "$t/kitty.conf" "$HOME/.config/kitty/current-theme.conf"
  ln -sfn "$t/fish.fish" "$HOME/.config/fish/conf.d/ducal-theme.fish"
  ln -sfn "$t/starship.toml" "$HOME/.config/starship.toml"
  ln -sfn "$t/lazygit.yml" "$HOME/.config/lazygit/config.yml"
  echo tokyo-night > "$HOME/.config/ducal/current"
  "$ROOT/bin/ducal" migrate --mark-done
  : > "$STUB_LOG"
}
doctor() { DUCAL_WSL=0 "$ROOT/bin/ducal" doctor >"$SANDBOX/out" 2>"$SANDBOX/err"; }
# doctor_finds RC TEXT... — the exit code, and each text in the report
doctor_finds() {
  local rc text
  doctor; rc=$?
  assert_eq "$rc" "$1" "$(cat "$SANDBOX/out" "$SANDBOX/err")"; shift
  for text in "$@"; do assert_contains "$SANDBOX/out" "$text"; done
  assert_eq "$(cat "$SANDBOX/err")" "" "stderr"
}
set_state() { sed -i "s/^$1 .*/$1 $2/" "$SANDBOX/states"; }
FORGE=forge@jmmaranan.com

test_doctor_is_happy_with_a_healthy_desktop_and_changes_nothing() {
  healthy_desktop
  local before after
  before=$(cd "$HOME" && find . -printf '%p %s %T@ %l\n' | sort)
  doctor_finds 0 "Everything looks fine" "Tiling windows" "Web apps"
  assert_not_contains "$SANDBOX/out" "→"
  after=$(cd "$HOME" && find . -printf '%p %s %T@ %l\n' | sort)
  assert_eq "$after" "$before" "doctor only reads"
  ! grep -E 'gsettings (set|reset)|dconf (write|reset|load)' "$STUB_LOG" || fail "changed the settings"
}

test_doctor_only_checks_what_ducal_installed() {
  # nothing but the ducal command: a missing fish or Forge is no problem
  mkdir -p "$HOME/.config/ducal"; echo tokyo-night > "$HOME/.config/ducal/current"
  printf '#!/usr/bin/env bash\necho Avail; echo 99999999\n' > "$SANDBOX/stubs/df"; chmod +x "$SANDBOX/stubs/df"
  "$ROOT/bin/ducal" migrate --mark-done
  doctor_finds 0 "Everything looks fine"
  assert_not_contains "$SANDBOX/out" "GNOME desktop"
  assert_not_contains "$SANDBOX/out" "Terminal"
}

test_doctor_finds_the_empty_forge_rules_file() {
  healthy_desktop
  : > "$HOME/.config/forge/config/windows.json"
  set_state $FORGE ERROR
  doctor_finds 1 "Forge's rules file is empty or broken" "install.sh --only gnome" "$FORGE failed to start" "2 to fix, 0 to look at"
}

test_doctor_says_when_tiling_is_switched_off() {
  healthy_desktop
  echo "/org/gnome/shell/extensions/forge/tiling-mode-enabled false" >> "$SANDBOX/dc"
  # it may be on purpose: a notice, not a failure
  doctor_finds 0 "Tiling is switched off" "Super+W" "0 to fix, 1 to look at"
}

test_doctor_tells_extension_states_apart() {
  healthy_desktop
  set_state $FORGE "OUT OF DATE"
  set_state space-bar@luchrioh INITIALIZED
  set_state blur-my-shell@aunetx INACTIVE; sed -i "s/'blur-my-shell@aunetx',//" "$SANDBOX/gs"
  sed -i '/^just-perfection/d' "$SANDBOX/states"; rmdir "$HOME/.local/share/gnome-shell/extensions/just-perfection-desktop@just-perfection"
  sed -i "s/^enabled-extensions \[/&'ding@rastersoft.com',/" "$SANDBOX/gs"
  doctor_finds 1 "$FORGE does not support this GNOME version" "space-bar@luchrioh is turned on but has not started" \
    "blur-my-shell@aunetx is turned off" "just-perfection-desktop@just-perfection is not installed" \
    "ding@rastersoft.com is on and clashes" "2 to fix, 3 to look at"
  # older GNOME versions say ENABLED
  healthy_desktop; sed -i 's/ACTIVE/ENABLED/' "$SANDBOX/states"
  doctor_finds 0 "Everything looks fine"
}

test_doctor_does_not_blame_extensions_that_the_lock_screen_turned_off() {
  healthy_desktop
  touch "$SANDBOX/locked"
  # every extension still running: nothing to say
  doctor_finds 0 "Everything looks fine"
  set_state space-bar@luchrioh INACTIVE; set_state dash-to-dock@micxgx.gmail.com INACTIVE
  doctor_finds 0 "The screen is locked, so 2 extensions could not be checked" "unlock it and run ducal doctor again" \
    "0 to fix, 1 to look at"
  assert_not_contains "$SANDBOX/out" "has not started"
  # what is broken with or without the lock is still a problem
  set_state $FORGE ERROR
  doctor_finds 1 "$FORGE failed to start" "1 to fix, 1 to look at"
  rm "$SANDBOX/locked"
  doctor_finds 1 "space-bar@luchrioh is turned on but has not started" "3 to fix, 0 to look at"
}

test_doctor_with_every_extension_off_or_no_session() {
  healthy_desktop
  sed -i 's/^disable-user-extensions .*/disable-user-extensions true/' "$SANDBOX/gs"
  doctor_finds 1 "every extension turned off" "1 to fix, 0 to look at"
  sed -i 's/^disable-user-extensions .*/disable-user-extensions false/' "$SANDBOX/gs"; touch "$SANDBOX/no-session"
  doctor_finds 0 "GNOME Shell does not answer" "0 to fix, 1 to look at"
}

test_doctor_finds_missing_tools_and_broken_links() {
  healthy_desktop
  rm "$SANDBOX/stubs/starship" "$SANDBOX/stubs/lazygit" "$HOME/.config/starship.toml"
  ln -sfn "$HOME/gone/ducal/kitty.conf" "$HOME/.config/kitty/kitty.conf"
  # your own file in place of ducal's is fine
  rm "$HOME/.config/lazygit/config.yml"; echo mine > "$HOME/.config/lazygit/config.yml"
  local bin; bin=$(no_fzf_path); rm -f "$bin/starship" "$bin/lazygit"
  PATH="$SANDBOX/stubs:$bin" doctor_finds 1 "Not installed: starship lazygit" "install.sh --only apps" \
    "Missing: ~/.config/starship.toml" "ducal theme tokyo-night" \
    "Broken link: ~/.config/kitty/kitty.conf points to $HOME/gone/ducal/kitty.conf" "3 to fix"
}

test_doctor_finds_a_bad_theme_pending_migrations_and_a_full_disk() {
  healthy_desktop
  echo nope > "$HOME/.config/ducal/current"; rm "$HOME/.config/ducal/migrations"; echo 2048 > "$SANDBOX/free"
  doctor_finds 1 "nope does not exist" "20261230-ducal-menu has not run" "ducal update" "2 MB left"
}

test_doctor_finds_broken_shortcuts_and_stopped_services() {
  healthy_desktop
  sed -i "s|, '[^']*ducal-clipboard/'||" "$SANDBOX/gs"
  sed -i "s|'ulauncher-toggle'|'gone-launcher'|" "$SANDBOX/dc"
  touch "$SANDBOX/no-ulauncher"; rm "$SANDBOX/copyq-running"
  doctor_finds 1 "No shortcut for the clipboard history (Super+Shift+V)" \
    "Super+Space (the launcher) runs gone-launcher, which is not installed" \
    "The launcher is not running" "The clipboard history is not running" "3 to fix, 1 to look at"
}

test_doctor_finds_a_missing_look_and_broken_web_apps() {
  healthy_desktop
  rm "$HOME/my wall.png"; rmdir "$HOME/.themes/Tokyonight-Dark" "$HOME/.icons/Tela-circle-dark"
  sed -i "s/Tokyonight-Dark/Gone-Theme/; s/Tela-circle-dark/Gone-Icons/" "$SANDBOX/gs"
  mkdir -p "$HOME/.local/share/applications"
  printf 'Name=My App\nExec=gone-browser "--app=https://a.b"\nIcon=/gone.png\nX-Ducal-URL=https://a.b\n' > "$HOME/.local/share/applications/ducal-webapp-my-app.desktop"
  printf 'Name=Two\nExec=kitty "--app=https://c.d"\nIcon=/gone.png\nX-Ducal-URL=https://c.d\n' > "$HOME/.local/share/applications/ducal-webapp-two.desktop"
  doctor_finds 1 "The app theme Gone-Theme is not installed" "The icon theme Gone-Icons is not installed" \
    "The wallpaper does not exist: $HOME/my wall.png" "The web app My App needs gone-browser" \
    'The web app Two lost its icon' 'ducal webapp add "Two" https://c.d' "5 to fix"
}

test_menu_runs_the_doctor() {
  healthy_desktop
  : > "$HOME/.config/forge/config/windows.json"
  stub_menu doctor
  DUCAL_WSL=0 "$ROOT/bin/ducal" menu </dev/null >"$SANDBOX/out" 2>&1; assert_eq "$?" "0"
  assert_contains "$SANDBOX/out" "Forge's rules file"
}

# ---------------------------------------------------------------- landing page
test_landing_page_shows_every_theme_with_its_real_colors() {
  local page="$ROOT/docs/index.html" dir name rule file
  for dir in "$ROOT"/themes/*/; do
    name=$(basename "$dir")
    # shellcheck source=/dev/null
    source "$dir/palette.env"
    rule="{ --bg: $BG; --bg-alt: $BG_ALT; --line: $BG_HOVER; --fg: $FG; --dim: $FG_DIM; --muted: $MUTED; --accent: $ACCENT; }"
    if [[ $name == tokyo-night ]]; then assert_contains "$page" ":root $rule"
    else assert_contains "$page" ":root:has(#$name:checked) $rule"; fi
    assert_contains "$page" "style=\"--b: $BG; --a: $ACCENT\""
    assert_contains "$page" "id=\"$name\" value=\"$name\""
    assert_contains "$page" "<img data-for=\"$name\""
  done
  # every local file it uses is there, and it asks nothing of other sites
  for file in $(grep -oE '(screenshots|fonts)/[a-z0-9-]+\.[a-z0-9]+' "$page" | sort -u); do
    [[ -f $ROOT/docs/$file ]] || fail "missing docs/$file"
  done
  ! grep -qE '(src=|url\()"?https?:' "$page" || fail "the page loads something from another site"
  assert_eq "$(grep -c 'ducal/main/boot.sh | bash</code>' "$page")" "2"
}

# ---------------------------------------------------------------- run
ORIG_PATH=$PATH
ORIG_HOME=$HOME
echo "ducal tests"
for t in $(declare -F | awk '{print $3}' | grep '^test_' | grep -E -- "${1:-}"); do run_test "$t"; done
export HOME=$ORIG_HOME
echo
echo "$PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
