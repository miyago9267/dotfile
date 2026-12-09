#!/bin/bash
source "$CONFIG_DIR/colors.sh"
if ipconfig getifaddr en0 >/dev/null 2>&1; then
  sketchybar --set "$NAME" icon=󰖩 icon.color=$BLUE
else
  sketchybar --set "$NAME" icon=󰖪 icon.color=$RED
fi
