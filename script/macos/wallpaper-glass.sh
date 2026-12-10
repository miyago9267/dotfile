#!/usr/bin/env bash
# 把目前桌布轉成四個 App 共用的假透明背景（唯一來源）。可重複執行。
#   Spotify：Spicetify extension／Discord：BetterDiscord 主題／herdr：背景圖＋terminal_opacity／Ghostty：背景圖
# 強度標準：桌布透出約 15%（暗色遮罩 0.85，色調 Catppuccin base #1e1e2e）。
# Ghostty config 是版控檔無法由此產生，其 background-image-opacity 要手動寫成 1 - GLASS_MASK（目前 0.15）。
set -euo pipefail

GLASS_MASK=0.85        # 暗色遮罩；改這裡會連動 Spotify、Discord、herdr
SPOTIFY_PANEL=0.30     # Spotify 面板（約與 Discord 面板 0.25 的整體亮度接近）
DISCORD_PANEL=0.25
HERDR_LAYOUT="$HOME/.config/herdr-app/layouts/main-glass.json"
HERDR_BG="$HOME/.config/herdr-app/backgrounds/monika.jpg"
GHOSTTY_BG="$HOME/.config/ghostty/wallpaper.jpg"

EXT_DIR="$HOME/dotfile/config/spicetify/Extensions"
DEST="/Applications/Spotify.app/Contents/Resources/Apps/xpui/extensions"
OUT="$EXT_DIR/wallpaper.js"
BD_THEMES="$HOME/Library/Application Support/BetterDiscord/themes"
BD_SRC="$HOME/dotfile/config/betterdiscord/themes"
BD_OUT="$BD_SRC/wallpaper-glass.theme.css"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

src="$(osascript -e 'tell application "System Events" to get picture of current desktop' | head -n1)"
if [ ! -f "$src" ]; then
  # osascript 回報的路徑有時已不存在，改用檔名在本機找
  src="$(mdfind -name "$(basename "$src")" 2>/dev/null | head -n1 || true)"
fi
[ -f "$src" ] || { echo "找不到桌布檔（可能是 heic 動態桌布或 Plash）" >&2; exit 1; }
echo "wallpaper: $src"

sips -Z 1600 -s format jpeg -s formatOptions 70 "$src" --out "$TMP/w.jpg" >/dev/null
b64="$(base64 < "$TMP/w.jpg" | tr -d '\n')"

cat > "$OUT" <<JS
(function wallpaper() {
  if (!document.head) return setTimeout(wallpaper, 300);
  const s = document.createElement("style");
  s.id = "wallpaper";
  s.textContent = \`
html, body, .Root, #Desktop_LeftSidebar_Id, #Desktop_LeftSidebar_Id > nav > div, div:has(> #Desktop_LeftSidebar_Id), .Root__top-container, .Root__nav-bar, .main-yourLibraryX-libraryContainer,
.Root__globalNav, .Root__main-view, .Root__right-sidebar, .main-view-container,
:is(.main-nowPlayingBar-container, [data-testid="now-playing-bar"]) { background: transparent !important; }
body {
  background: linear-gradient(rgba(30,30,46,$GLASS_MASK), rgba(30,30,46,$GLASS_MASK)),
    url(data:image/jpeg;base64,$b64) center/cover fixed !important;
}
.Root__globalNav, .Root__main-view, .Root__right-sidebar:has(aside:not(:empty)),
.main-yourLibraryX-entryPoints,
:is(.main-nowPlayingBar-container, [data-testid="now-playing-bar"]) {
  background-color: rgba(30,30,46,$SPOTIFY_PANEL) !important;
  backdrop-filter: blur(18px);
}
div:has(> aside[data-testid="now-playing-bar"]),
.Root__main-view div[style*="background-color"]:not(:has(*)) { background: transparent !important; }
.Root__globalNav :is(button, input, .main-topBar-searchBar) { background-color: rgba(30,30,46,.45) !important; }
.Root__main-view { backdrop-filter: none !important; }
.Root__globalNav::before, .Root__main-view::before, .Root__right-sidebar::before,
.Root__nav-bar .main-yourLibraryX-entryPoints::before,
:is(.main-nowPlayingBar-container, [data-testid="now-playing-bar"])::before {
  background: rgba(30,30,46,.92) !important;
  border-radius: 3px;
}
\`;
  document.head.appendChild(s);
})();
JS
echo "generated: $OUT"

if [ -d "$DEST" ]; then
  cp "$OUT" "$DEST/wallpaper.js"
  echo "copied to $DEST"
fi

# BetterDiscord：疊在 Catppuccin Mocha 上，覆寫背景變數成半透明並加 blur
cat > "$BD_OUT" <<CSS
/**
 * @name Wallpaper Glass
 * @author miyago
 * @version 1.0.0
 * @description 桌布假透明（由 script/macos/wallpaper-glass.sh 產生，勿手改）
 */
.visual-refresh.theme-dark, .visual-refresh .theme-dark, .theme-dark {
  --background-base-lowest: rgba(30,30,46,$DISCORD_PANEL) !important;
  --background-base-lower: rgba(30,30,46,$DISCORD_PANEL) !important;
  --background-base-low: rgba(30,30,46,$DISCORD_PANEL) !important;
  --background-surface-high: rgba(30,30,46,$DISCORD_PANEL) !important;
  --background-secondary-alt: rgba(30,30,46,$DISCORD_PANEL) !important;
  --background-gradient-highest: rgba(30,30,46,$DISCORD_PANEL) !important;
  --chat-background-default: rgba(30,30,46,$DISCORD_PANEL) !important;
  --bg-surface-raised: rgba(30,30,46,$DISCORD_PANEL) !important;
  --bg-base-primary: transparent !important;
  --bg-base-secondary: transparent !important;
  --bg-base-tertiary: transparent !important;
  --background-primary: transparent !important;
  --background-secondary: transparent !important;
  --background-tertiary: transparent !important;
}
html, body, #app-mount, [class*="appMount_"], [class*="app_"], [class*="bg_"], [class*="layers_"], [class*="layer_"]:not([class*="layerContainer"]) { background: transparent !important; }
body {
  background: linear-gradient(rgba(30,30,46,$GLASS_MASK), rgba(30,30,46,$GLASS_MASK)),
    url(data:image/jpeg;base64,$b64) center/cover fixed !important;
}
[class*="sidebar_"], [class*="chat_"], [class*="membersWrap_"], [class*="guilds_"], nav[class*="wrapper_"], [class*="panels_"], [class*="content_"][class*="page"], [class*="title_"][class*="theme-"] {
  background-color: rgba(30,30,46,$DISCORD_PANEL) !important;
  backdrop-filter: blur(2px);
}
CSS
echo "generated: $BD_OUT"
mkdir -p "$BD_THEMES"
# 已有 symlink 就不要重建：BD 的 watcher 看到檔案被移除會把主題停用
[ -L "$BD_THEMES/wallpaper-glass.theme.css" ] || ln -s "$BD_OUT" "$BD_THEMES/wallpaper-glass.theme.css"
# BD 的 watcher 只看 themes 資料夾裡 symlink 本身的 mtime，目標檔改寫它不會知道；這裡只更新 symlink 的 mtime（-h），不重建以免主題被停用
touch -h "$BD_THEMES/wallpaper-glass.theme.css"

# herdr、Ghostty：同一張桌布的 jpg
mkdir -p "$(dirname "$HERDR_BG")" "$(dirname "$GHOSTTY_BG")"
cp "$TMP/w.jpg" "$HERDR_BG"
cp "$TMP/w.jpg" "$GHOSTTY_BG"
echo "wallpaper jpg: $HERDR_BG, $GHOSTTY_BG"

# herdr：只改 terminal_opacity（= GLASS_MASK），先備份
if [ -f "$HERDR_LAYOUT" ]; then
  [ -e "$HERDR_LAYOUT.bak-glass" ] || cp "$HERDR_LAYOUT" "$HERDR_LAYOUT.bak-glass"
  python3 - "$HERDR_LAYOUT" "$GLASS_MASK" <<'PY'
import json, sys
p, v = sys.argv[1], float(sys.argv[2])
raw = open(p).read()
d = json.loads(raw)
d["terminal_opacity"] = v
open(p, "w").write(json.dumps(d, indent=2, ensure_ascii=False) + "\n")
PY
  echo "herdr terminal_opacity=$GLASS_MASK"
fi
