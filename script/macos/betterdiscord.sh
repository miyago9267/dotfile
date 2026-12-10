#!/usr/bin/env bash
# 手動把 BetterDiscord 注入新版 Discord（app-* 結構）。可重跑：已注入就直接退出。
set -euo pipefail

REPO="BetterDiscord/BetterDiscord"
DISCORD_ROOT="$HOME/Library/Application Support/discord"
BD_DATA="$HOME/Library/Application Support/BetterDiscord/data"
BD_ASAR="$BD_DATA/betterdiscord.asar"
BASE_URL="https://github.com/$REPO/releases/latest/download"

if pgrep -x Discord >/dev/null; then
  echo "Discord 還在執行，請先用 cmd+Q 關掉後再跑一次。" >&2
  exit 1
fi

BD_THEMES="$HOME/Library/Application Support/BetterDiscord/themes"
mkdir -p "$BD_THEMES"
ln -sfn "$HOME/dotfile/config/betterdiscord/themes/catppuccin-mocha.theme.css" "$BD_THEMES/catppuccin-mocha.theme.css"
echo "主題 symlink 已建立：$BD_THEMES/catppuccin-mocha.theme.css"
# glass 主題為生成檔（script/macos/wallpaper-glass.sh 產生），先連好，產生後即生效
ln -sfn "$HOME/dotfile/config/betterdiscord/themes/wallpaper-glass.theme.css" "$BD_THEMES/wallpaper-glass.theme.css"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

curl -fsSL -o "$tmp/betterdiscord.asar" "$BASE_URL/betterdiscord.asar"

expected="$(gh api "repos/$REPO/releases/latest" --jq '.assets[] | select(.name=="betterdiscord.asar") | .digest' | sed 's/^sha256://')"
actual="$(shasum -a 256 "$tmp/betterdiscord.asar" | awk '{ print $1 }')"
if [ -z "$expected" ] || [ "$expected" != "$actual" ]; then
  echo "digest 不符或 release 找不到 betterdiscord.asar 的 digest，中止。" >&2
  exit 1
fi
echo "checksum 通過：betterdiscord.asar"

mkdir -p "$BD_DATA"
if [ -f "$BD_ASAR" ]; then
  cp "$BD_ASAR" "$BD_ASAR.bak"
fi
cp "$tmp/betterdiscord.asar" "$BD_ASAR"

latest_app="$(ls -d "$DISCORD_ROOT"/app-* | sort -V | tail -1)"
core_dir="$(ls -d "$latest_app"/modules/discord_desktop_core-*/discord_desktop_core | head -1)"
index="$core_dir/index.js"

if grep -q "betterdiscord.asar" "$index"; then
  echo "已注入，不重複處理：$index"
  exit 0
fi

cp "$index" "$index.orig"
printf 'require("%s");\nmodule.exports = require("./core.asar");\n' "$BD_ASAR" > "$index"
echo "已注入：$index"
