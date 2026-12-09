#!/bin/bash
source "$CONFIG_DIR/colors.sh"
if [ "$SELECTED" = "true" ]; then
  sketchybar --set "$NAME" background.drawing=on background.color=$MAUVE icon.color=$BASE
else
  sketchybar --set "$NAME" background.drawing=off icon.color=$SUBTEXT
fi
