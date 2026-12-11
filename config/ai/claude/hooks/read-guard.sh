#!/bin/bash
# PreToolUse(Read)：
# - 大文字檔沒帶 offset/limit/pages 時擋下，要求先定位再讀區段，省 context。
# - 大圖（png/jpg/jpeg/webp/bmp，長邊 > READ_IMAGE_MAX，預設 1568）改讀縮圖快取，省 token。
#   依賴 macOS sips，沒有就安靜跳過；READ_IMAGE_CACHE 指定快取目錄，絕不改原檔。
# 不擋 gif/svg/pdf/notebook；READ_GUARD_MAX_LINES 可調文字門檻，READ_IMAGE_MAX=0 關閉圖片縮圖。
set -uo pipefail
command -v jq >/dev/null 2>&1 || exit 0

image_guard() {
  local max=${READ_IMAGE_MAX:-1568} dims w h long cache key ext out
  [ "$max" -gt 0 ] 2>/dev/null || return 0
  command -v sips >/dev/null 2>&1 || return 0
  dims=$(sips -g pixelWidth -g pixelHeight "$file" 2>/dev/null) || return 0
  w=$(printf '%s\n' "$dims" | awk '/pixelWidth/{print $2}')
  h=$(printf '%s\n' "$dims" | awk '/pixelHeight/{print $2}')
  [[ $w =~ ^[0-9]+$ && $h =~ ^[0-9]+$ ]] || return 0
  long=$(( w > h ? w : h ))
  [ "$long" -gt "$max" ] || return 0
  cache=${READ_IMAGE_CACHE:-$HOME/.claude/state/img-cache}
  case "$file" in "$cache"/*) return 0 ;; esac
  key=$(printf '%s|%s' "$file" "$(stat -f '%m %z' "$file" 2>/dev/null)" | shasum -a 1 2>/dev/null | cut -d' ' -f1)
  [ -n "$key" ] || return 0
  case "${file##*.}" in
    jpg|jpeg) ext=jpg ;;
    *) ext=png ;;
  esac
  out="$cache/$key.$ext"
  if [ ! -s "$out" ]; then
    mkdir -p "$cache" || return 0
    case "${file##*.}" in
      webp|bmp) sips -s format png -Z "$max" "$file" --out "$out" >/dev/null 2>&1 ;;
      *) sips -Z "$max" "$file" --out "$out" >/dev/null 2>&1 ;;
    esac || { rm -f "$out"; return 0; }
  fi
  printf '%s' "$input" | jq --arg r "read-guard: 圖片長邊 ${long} px，已縮到 ${max} 讀取；要看細節就先用 sips 裁切需要的區域再讀。" --arg p "$out" \
    '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"allow",permissionDecisionReason:$r,updatedInput:(.tool_input + {file_path:$p})}}'
}

input=$(cat)
file=$(printf '%s' "$input" | jq -r '.tool_input.file_path // empty')
has_range=$(printf '%s' "$input" | jq -r '(.tool_input.offset != null) or (.tool_input.limit != null) or (.tool_input.pages != null)')
[ -z "$file" ] || [ ! -f "$file" ] || [ "$has_range" = "true" ] && exit 0

case "${file##*.}" in
  png|jpg|jpeg|webp|bmp) image_guard; exit 0 ;;
  gif|svg|pdf|ipynb) exit 0 ;;
esac

max=${READ_GUARD_MAX_LINES:-400}
lines=$(wc -l <"$file" 2>/dev/null | tr -d ' ')
[ -z "$lines" ] || [ "$lines" -le "$max" ] && exit 0

jq -n --arg r "read-guard: ${file} 有 ${lines} 行（門檻 ${max}）。先用 rg -n 或 grep -n 找到相關行號，再用 offset/limit 只讀那一段；真的需要全文就分段讀。" \
  '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
