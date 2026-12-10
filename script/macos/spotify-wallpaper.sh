#!/usr/bin/env bash
# 把目前桌布轉成 Spicetify extension（wallpaper.js），讓 Spotify 假透明。可重複執行。
set -euo pipefail

EXT_DIR="$HOME/dotfile/config/spicetify/Extensions"
DEST="/Applications/Spotify.app/Contents/Resources/Apps/xpui/extensions"
OUT="$EXT_DIR/wallpaper.js"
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
  background: linear-gradient(rgba(30,30,46,.76), rgba(30,30,46,.76)),
    url(data:image/jpeg;base64,$b64) center/cover fixed !important;
}
.Root__globalNav, .Root__main-view, .Root__right-sidebar:has(aside:not(:empty)),
.main-yourLibraryX-entryPoints,
:is(.main-nowPlayingBar-container, [data-testid="now-playing-bar"]) {
  background-color: rgba(30,30,46,.35) !important;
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
