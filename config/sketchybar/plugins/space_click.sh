#!/bin/bash
# Needs System Settings > Keyboard > Shortcuts > Mission Control > "Switch to Desktop N" (ctrl+N) enabled.
keys=(0 18 19 20 21 23 22 26 28 25 29)
osascript -e "tell application \"System Events\" to key code ${keys[$1]} using control down"
