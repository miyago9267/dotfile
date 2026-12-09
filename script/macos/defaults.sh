#!/bin/sh
# macOS defaults: Dock/Finder/animation/key-repeat tweaks (idempotent, safe to replay).
# Not done here (no CLI): Accessibility > Display > Reduce motion (set manually).
# KeyRepeat / InitialKeyRepeat only take effect after logout/login.

defaults write com.apple.dock autohide -bool true
defaults write com.apple.dock autohide-time-modifier -float 0.15
defaults write com.apple.dock orientation -string left
defaults write com.apple.dock launchanim -bool false
defaults write com.apple.dock expose-animation-duration -float 0.1
defaults write NSGlobalDomain NSAutomaticWindowAnimationsEnabled -bool false
defaults write NSGlobalDomain NSWindowResizeTime -float 0.001
defaults write NSGlobalDomain KeyRepeat -int 2
defaults write NSGlobalDomain InitialKeyRepeat -int 15
defaults write NSGlobalDomain _HIHideMenuBar -bool false
defaults write com.apple.finder CreateDesktop -bool false
defaults write com.MrKai77.Loop enablePadding -bool true
killall Dock Finder 2>/dev/null || true
