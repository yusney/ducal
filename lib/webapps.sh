#!/usr/bin/env bash
# Web apps: a site in its own window, with its icon, in the launcher and the dock.
# Each one is a desktop file that opens a Chromium browser in app mode, with your
# normal profile, so you stay signed in. Source after lib/common.sh; the drawn icons
# also need current_theme and THEMES_DIR from bin/ducal.

WEBAPP_DIR="$HOME/.local/share/applications"
WEBAPP_ICONS="$HOME/.local/share/icons/ducal-webapps"
WEBAPP_BROWSERS=(google-chrome google-chrome-stable chromium chromium-browser brave-browser microsoft-edge vivaldi-stable)

# Sites the menu offers: NAME|ADDRESS|ICON (from the Dashboard Icons project)
WEBAPP_ICON_URL=https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png
WEBAPP_SITES=(
  "WhatsApp|https://web.whatsapp.com|whatsapp"
  "Telegram|https://web.telegram.org|telegram"
  "Gmail|https://mail.google.com|gmail"
  "Google Calendar|https://calendar.google.com|google-calendar"
  "Google Drive|https://drive.google.com|google-drive"
  "Notion|https://www.notion.so|notion"
  "Claude|https://claude.ai|claude-ai"
  "ChatGPT|https://chatgpt.com|chatgpt"
  "GitHub|https://github.com|github-light"
  "YouTube|https://www.youtube.com|youtube"
  "YouTube Music|https://music.youtube.com|youtube-music"
  "Spotify|https://open.spotify.com|spotify"
  "Netflix|https://www.netflix.com|netflix"
  "X|https://x.com|x-light"
)

# webapp_browser — your default browser when it has app mode, else the first that does
webapp_browser() {
  local browser default
  default=$(xdg-settings get default-web-browser 2>/dev/null) || default=""
  for browser in "${WEBAPP_BROWSERS[@]}"; do
    if [[ ${default%.desktop} == "$browser" ]] && has_cmd "$browser"; then echo "$browser"; return 0; fi
  done
  for browser in "${WEBAPP_BROWSERS[@]}"; do
    if has_cmd "$browser"; then echo "$browser"; return 0; fi
  done
  return 1
}

# webapp_slug NAME — the name in file names: "My App" -> my-app
webapp_slug() {
  python3 -c '
import re, sys, unicodedata
name = unicodedata.normalize("NFKD", sys.argv[1]).encode("ascii", "ignore").decode().lower()
print(re.sub(r"[^a-z0-9]+", "-", name).strip("-"))' "$1"
}

# webapp_file NAME — its desktop file
webapp_file() { echo "$WEBAPP_DIR/ducal-webapp-$(webapp_slug "$1").desktop"; }

# webapp_window_class URL — the class Chromium gives the window on X11 (the host, two
# underscores and the path), so the dock shows the app's icon instead of the browser's
webapp_window_class() {
  python3 -c '
import sys, urllib.parse
url = urllib.parse.urlsplit(sys.argv[1])
print((url.hostname + "_" + url.path).replace("/", "_").rstrip("_"))' "$1"
}

# webapp_forget_icon SLUG — deletes the saved icon of one web app
webapp_forget_icon() { rm -f "${WEBAPP_ICONS:?}/${1:?}.png" "${WEBAPP_ICONS:?}/${1:?}.svg"; }

# webapp_tile NAME FILE — an icon with the initial of NAME, in the theme's colors
webapp_tile() {
  local theme
  theme=$(current_theme)
  [[ -f $THEMES_DIR/$theme/palette.env ]] || theme=tokyo-night
  (
    # shellcheck source=/dev/null
    source "$THEMES_DIR/$theme/palette.env"
    python3 - "$1" "$2" "$BG_ALT" "$ACCENT" <<'EOF'
import sys
name, path, background, color = sys.argv[1:]
letter = next(c for c in name if c.isalnum()).upper()
with open(path, "w", encoding="utf-8") as f:
    f.write(f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256">
<rect width="256" height="256" rx="56" fill="{background}"/>
<text x="128" y="178" text-anchor="middle" font-family="sans-serif" font-weight="bold" font-size="144" fill="{color}">{letter}</text>
</svg>
""")
EOF
  )
}

# webapp_known_icon URL — the address of the icon of one of WEBAPP_SITES, or nothing
webapp_known_icon() {
  local site url icon
  for site in "${WEBAPP_SITES[@]}"; do
    IFS='|' read -r _ url icon <<<"$site"
    if [[ $1 == "$url" || $1 == "$url"/* ]]; then echo "$WEBAPP_ICON_URL/$icon.png"; return 0; fi
  done
}

# webapp_save_icon NAME SLUG URL [ICON] — saves the icon and prints its path. ICON is a
# PNG or SVG file, or an address; without a usable one the site's own icon is used, and
# without that, the initial. Fails only when ICON is a file that is not an icon.
webapp_save_icon() {
  local name=$1 slug=$2 url=$3 icon=${4:-} saved=""
  local finder="$DUCAL_ROOT/lib/webapp-icon.py" dest="$WEBAPP_ICONS/$slug"
  if [[ -n $icon && $icon != http*://* ]]; then
    case $(file --mime-type -b "$icon" 2>/dev/null) in
      image/png) saved="$dest.png" ;;
      image/svg+xml) saved="$dest.svg" ;;
      *) log_error "The icon must be a PNG or SVG file: $icon"; return 1 ;;
    esac
    webapp_forget_icon "$slug"
    cp "$icon" "$saved" || return 1
  else
    webapp_forget_icon "$slug"
    [[ -z $icon ]] || saved=$(python3 -I "$finder" --image "$icon" "$dest") || saved=""
    [[ -n $saved ]] || saved=$(python3 -I "$finder" "$url" "$dest") || saved=""
    if [[ -z $saved ]]; then
      saved="$dest.svg"
      webapp_tile "$name" "$saved"
    fi
  fi
  echo "$saved"
}

# webapp_add NAME URL [ICON]
webapp_add() {
  local name=$1 url=$2 icon=${3:-} slug browser saved
  # The address goes into a command: only characters that mean nothing special there
  local address='^https?://([A-Za-z0-9-]+\.)*[A-Za-z0-9-]+(:[0-9]+)?([/?#][A-Za-z0-9._~:/?#@!&()*+,;=%-]*)?$'
  [[ $url =~ ^[A-Za-z][A-Za-z0-9+.-]*:[^0-9] ]] || url="https://$url"
  if [[ ! $url =~ $address || $url =~ ^https?://- ]]; then
    log_error "Not a web address: $url"
    return 1
  fi
  slug=$(webapp_slug "$name")
  if [[ -z $slug || $name == *[[:cntrl:]]* || $name == *\\* ]]; then
    log_error "The name needs at least one letter or number, and no special characters"
    return 1
  fi
  if ! browser=$(webapp_browser); then
    log_error "Web apps need Chrome or another Chromium browser: install Google Chrome from ducal menu"
    return 1
  fi

  mkdir -p "$WEBAPP_DIR" "$WEBAPP_ICONS"
  log_step "Getting the icon of $name"
  saved=$(webapp_save_icon "$name" "$slug" "$url" "${icon:-$(webapp_known_icon "$url")}") || return 1
  cat >"$WEBAPP_DIR/ducal-webapp-$slug.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=$name
Comment=$name (web app added by ducal)
Exec=$browser "--app=${url//%/%%}"
Icon=$saved
StartupWMClass=$(webapp_window_class "$url")
Terminal=false
Categories=Network;
X-Ducal-URL=$url
EOF
  log_ok "$name is in the launcher (Super+Space)"
}

# webapp_list — one "NAME<tab>ADDRESS" line per web app
webapp_list() {
  local file
  for file in "$WEBAPP_DIR"/ducal-webapp-*.desktop; do
    [[ -e $file ]] || continue
    printf '%s\t%s\n' "$(sed -n 's/^Name=//p' "$file")" "$(sed -n 's/^X-Ducal-URL=//p' "$file")"
  done
}

webapp_remove() {
  local slug
  slug=$(webapp_slug "$1")
  if [[ -z $slug || ! -f $WEBAPP_DIR/ducal-webapp-$slug.desktop ]]; then
    log_error "No web app called $1 (see ducal webapp)"
    return 1
  fi
  rm -f "${WEBAPP_DIR:?}/ducal-webapp-${slug:?}.desktop"
  webapp_forget_icon "$slug"
  log_ok "Removed $1. Your account and data on the site are untouched."
}
