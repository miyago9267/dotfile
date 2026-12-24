#!/bin/sh
Y="\033[1;33m"
G="\033[1;32m"
N="\033[0m"
echo "${Y}Building link to dotfiles${N}"
dotfile_dir="${MIYAGO_DOTFILE_ROOT:-$HOME/dotfile}"
config_root="${XDG_CONFIG_HOME:-$HOME/.config}"
mkdir -p "$config_root" "$config_root/ghostty" "$config_root/miyago-agent/personal-model"

link() {
  src="$1"; dst="$2"
  if [ -L "$dst" ] && [ "$(readlink "$dst")" = "$src" ]; then
    echo "  ${G}[OK]${N} $dst"
  else
    ln -sf "$src" "$dst"
    echo "  ${Y}[LINK]${N} $dst -> $src"
  fi
}

link "$dotfile_dir/config/bash/.bashrc"      "$HOME/.bashrc"
link "$dotfile_dir/config/zsh/.zshrc"        "$HOME/.zshrc"
link "$dotfile_dir/config/zsh/.zshenv"        "$HOME/.zshenv"
link "$dotfile_dir/config/zsh/.zshrc.d"      "$HOME/.zshrc.d"
link "$dotfile_dir/config/zsh/.p10k.zsh"     "$HOME/.p10k.zsh"
link "$dotfile_dir/config/zsh/alias.sh"      "$HOME/alias.sh"
link "$dotfile_dir/config/vim/.vimrc"        "$HOME/.vimrc"
link "$dotfile_dir/config/nvim"              "$config_root/nvim"
link "$dotfile_dir/config/ghostty/config"    "$config_root/ghostty/config"
link "$dotfile_dir/config/fastfetch"         "$config_root/fastfetch"
link "$dotfile_dir/config/sketchybar"        "$config_root/sketchybar"
link "$dotfile_dir/config/borders"           "$config_root/borders"
link "$dotfile_dir/config/cava"              "$config_root/cava"
link "$dotfile_dir/config/spicetify"         "$config_root/spicetify"
link "$dotfile_dir/config/opencode"          "$config_root/opencode"
link "$dotfile_dir/config/opencode-harness"  "$config_root/opencode-harness"
link "$dotfile_dir/config/opencode-studio"   "$config_root/opencode-studio"

# k9s：macOS 讀 ~/Library/Application Support/k9s，其他平台讀 XDG config
if [ "$(uname)" = "Darwin" ]; then k9s_dir="$HOME/Library/Application Support/k9s"; else k9s_dir="$config_root/k9s"; fi
mkdir -p "$k9s_dir"
link "$dotfile_dir/config/k9s/config.yaml" "$k9s_dir/config.yaml"
link "$dotfile_dir/config/k9s/plugins.yaml" "$k9s_dir/plugins.yaml"
link "$dotfile_dir/config/k9s/hotkeys.yaml" "$k9s_dir/hotkeys.yaml"

# Übersicht (macOS): 偏好設定沒有 widgets 路徑可改，所以把預設 widgets 資料夾換成 symlink
if [ -d "/Applications/Übersicht.app" ]; then
  ub_widgets="$HOME/Library/Application Support/Übersicht/widgets"
  mkdir -p "$(dirname "$ub_widgets")"
  if [ -d "$ub_widgets" ] && [ ! -L "$ub_widgets" ]; then mv "$ub_widgets" "$ub_widgets.bak.$$"; fi
  link "$dotfile_dir/config/ubersicht/widgets" "$ub_widgets"
fi

# Warp (macOS): settings、Monika 主題與 tab configs（+ 選單直接在指定 repo 啟動各 agent CLI）
if [ -d "$HOME/.warp" ]; then
  mkdir -p "$HOME/.warp/themes"
  link "$dotfile_dir/config/warp/settings.toml"      "$HOME/.warp/settings.toml"
  link "$dotfile_dir/config/warp/themes/Monika.yaml" "$HOME/.warp/themes/Monika.yaml"
  link "$dotfile_dir/config/warp/themes/Monika.png"  "$HOME/.warp/themes/Monika.png"
  link "$dotfile_dir/config/warp/tab_configs"        "$HOME/.warp/tab_configs"
fi

# OpenCode reads these stable, runtime-neutral paths. The links preserve one
# canonical source while keeping config files portable across machines.
link "$dotfile_dir/config/ai/AGENTS.md" "$config_root/miyago-agent/AGENTS.md"
if persona="$(bash "$dotfile_dir/script/common/compose_agent_rules.sh" --persona-path opencode)"; then
  link "$persona" "$config_root/miyago-agent/PERSONA.md"
fi
personal_model="$dotfile_dir/config/ai/personal-model/PROFILE.md"
if [ -e "$personal_model" ]; then
  link "$personal_model" "$config_root/miyago-agent/personal-model/PROFILE.md"
else
  echo "  ${Y}[SKIP]${N} personal model source not found: $personal_model"
fi

# Git hooks：dotfile 的 pre-commit 在 guard / broker 相關檔案變更時重跑回歸測試。
# 用 core.hooksPath 指向有版控的目錄；若 .git/hooks 有非 sample 的既有 hook 就不覆蓋。
hooks_dir="$dotfile_dir/script/git-hooks"
if [ -d "$dotfile_dir/.git" ] && [ -d "$hooks_dir" ]; then
  if [ "$(git -C "$dotfile_dir" config --get core.hooksPath)" = "$hooks_dir" ]; then
    echo "  ${G}[OK]${N} core.hooksPath -> $hooks_dir"
  elif [ -n "$(find "$dotfile_dir/.git/hooks" -type f ! -name '*.sample' 2>/dev/null)" ]; then
    echo "  ${Y}[SKIP]${N} .git/hooks 有既有 hook，未設定 core.hooksPath"
  else
    git -C "$dotfile_dir" config core.hooksPath "$hooks_dir"
    echo "  ${Y}[GIT]${N} core.hooksPath -> $hooks_dir"
  fi
fi

# Orca 會改寫 symlink 進 dotfile 的 config；commit 時用 clean filter 移除，working copy 保留。
if [ -d "$dotfile_dir/.git" ]; then
  git -C "$dotfile_dir" config filter.strip-orca.clean "python3 script/common/strip_orca.py %f"
  echo "  ${G}[OK]${N} git filter strip-orca"
  # 多台機器 pull 不產生 merge commit；Claude 會寫回 settings.json，需 autoStash
  git -C "$dotfile_dir" config pull.rebase true
  git -C "$dotfile_dir" config rebase.autoStash true
fi
