#!/bin/bash

set -e

SCRIPT_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
DOTFILE_DIR="$(dirname "$(dirname "$SCRIPT_DIR")")"

echo "Tmux setup starting..."

detect_os() {
    if [[ "$OSTYPE" == "darwin"* ]]; then
        echo "macOS"
    elif [[ -f /etc/arch-release ]]; then
        echo "arch"
    elif [[ -f /etc/debian_version ]] || [[ -f /etc/ubuntu-release ]]; then
        echo "ubuntu"
    else
        echo "unknown"
    fi
}

install_package() {
    local package=$1
    
    case $OS in
        "macOS")
            if command -v brew &> /dev/null; then
                brew install "$package" 2>/dev/null || true
            else
                echo "Error: Homebrew not found. Install from https://brew.sh"
                exit 1
            fi
            ;;
        "ubuntu")
            sudo apt update -qq
            sudo apt install -y "$package" || true
            ;;
        "arch")
            sudo pacman -S --noconfirm "$package" || true
            ;;
        *)
            echo "[WARN] Tmux 設定不支援當前 OS ($(uname))，跳過"
            exit 0
            ;;
    esac
}

OS=$(detect_os)
echo "Detected OS: $OS"

echo "Checking tmux..."
if ! command -v tmux &> /dev/null; then
    echo "Installing tmux..."
    install_package tmux
else
    TMUX_VERSION=$(tmux -V | sed -En "s/^tmux ([0-9]+(.[0-9]+)?).*/\1/p")
    echo "tmux $TMUX_VERSION installed"
    
    if [ "$(echo "$TMUX_VERSION < 3.2" | bc 2>/dev/null)" = "1" ]; then
        echo "Warning: tmux $TMUX_VERSION is old. Recommend 3.2+ for popup support"
        read -p "Upgrade tmux? (y/N) " -n 1 -r
        echo
        if [[ $REPLY =~ ^[Yy]$ ]]; then
            install_package tmux
        fi
    fi
fi

echo "Checking clipboard tool..."
if [[ "$OS" == "macOS" ]]; then
    echo "macOS has built-in pbcopy"
else
    if ! command -v xclip &> /dev/null; then
        echo "Installing xclip..."
        install_package xclip
    else
        echo "xclip installed"
    fi
fi

if [ ! -d "$HOME/.tmux_gpakosz" ]; then
    echo "Installing gpakosz/.tmux (base framework)..."
    git clone https://github.com/gpakosz/.tmux.git "$HOME/.tmux_gpakosz" 2>/dev/null
else
    echo "gpakosz/.tmux already exists, pulling latest..."
    (cd "$HOME/.tmux_gpakosz" && git pull --quiet)
fi

CATPPUCCIN_DIR="$HOME/.config/tmux/plugins/catppuccin/tmux"
if [ ! -d "$CATPPUCCIN_DIR" ]; then
    echo "Installing catppuccin/tmux theme..."
    mkdir -p "$(dirname "$CATPPUCCIN_DIR")"
    git clone --depth 1 https://github.com/catppuccin/tmux.git "$CATPPUCCIN_DIR"
else
    echo "catppuccin/tmux already installed"
fi

echo "Creating symlinks..."
if [ -f "$DOTFILE_DIR/config/tmux/base.conf" ] && [ -f "$DOTFILE_DIR/config/tmux/nvim-extension.conf" ]; then
    ln -sf "$DOTFILE_DIR/config/tmux/base.conf" "$HOME/.tmux.conf"
    ln -sf "$DOTFILE_DIR/config/tmux/nvim-extension.conf" "$HOME/.tmux.conf.local"
    ln -sf "$DOTFILE_DIR/config/tmux/catppuccin.conf" "$HOME/.tmux.conf.catppuccin"
    echo "  ~/.tmux.conf -> ~/dotfile/config/tmux/base.conf"
    echo "  ~/.tmux.conf.local -> ~/dotfile/config/tmux/nvim-extension.conf"
else
    echo "Error: Config files not found"
    exit 1
fi

echo "Reloading tmux config..."
if [ -n "$TMUX" ]; then
    tmux source-file ~/.tmux.conf
    echo "Config reloaded"
else
    echo "Not in tmux session. Run: tmux source-file ~/.tmux.conf"
fi

echo ""
echo "Setup complete!"
echo ""
echo "Next steps:"
echo "  1. Start Neovim to install vim-tmux-navigator: nvim"
echo "  2. Start tmux: tmux"
echo ""
echo "Key bindings:"
echo "  Ctrl-h/j/k/l: Navigate between Neovim and tmux panes"
echo "  <prefix> |: Vertical split"
echo "  <prefix> _: Horizontal split"
echo "  <prefix> t: Popup terminal"
echo "  <prefix> r: Reload config"
echo ""
