#!/bin/bash
source "$CONFIG_DIR/colors.sh"
info=$(pmset -g batt)
pct=$(echo "$info" | grep -Eo '[0-9]+%' | tr -d '%')
[ -z "$pct" ] && exit 0
case $pct in
  9[0-9]|100) icon= ; color=$GREEN ;;
  [6-8][0-9]) icon= ; color=$GREEN ;;
  [3-5][0-9]) icon= ; color=$YELLOW ;;
  [1-2][0-9]) icon= ; color=$YELLOW ;;
  *)          icon= ; color=$RED ;;
esac
echo "$info" | grep -q 'AC Power' && icon=
sketchybar --set "$NAME" icon="$icon" icon.color=$color label="${pct}%"
