#!/bin/bash
# Gemini CLI 全域設定 symlink 建立腳本
# 將 dotfile/config/ai/gemini/ 下的設定 symlink 回 ~/.gemini/
# 安裝 shared-core skills + Gemini native skills/policies，避免整包混入 Claude runtime skills

set -euo pipefail

DOTFILE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GEMINI_SRC="$DOTFILE_DIR/config/ai/gemini"
GEMINI_DST="$HOME/.gemini"
SHARED_RULES_SRC="$DOTFILE_DIR/config/ai/AGENTS.md"
PERSONAL_MODEL_SRC="${PERSONAL_MODEL_SRC:-$DOTFILE_DIR/config/ai/personal-model/PROFILE.md}"
ACTIVE_RULES_DIR="$DOTFILE_DIR/config/ai/generated/gemini"
ACTIVE_RULES_SRC="$ACTIVE_RULES_DIR/GEMINI.md"
SHARED_SKILL_SRC="$DOTFILE_DIR/config/ai/shared/skills"
GEMINI_SKILL_SRC="$DOTFILE_DIR/config/ai/gemini/skills"
CLAUDE_SKILL_SRC="$DOTFILE_DIR/config/ai/claude/skills"
GEMINI_POLICIES_SRC="$DOTFILE_DIR/config/ai/gemini/policies"
AGY_SETTINGS_SRC="$GEMINI_SRC/antigravity-cli/settings.json"
AGY_SETTINGS_DST="$GEMINI_DST/antigravity-cli/settings.json"
AGY_STATUSLINE_SRC="$GEMINI_SRC/antigravity-cli/statusline.sh"
AGY_STATUSLINE_DST="$GEMINI_DST/antigravity-cli/statusline.sh"
AGY_CORALLINE_CONF_SRC="$GEMINI_SRC/antigravity-cli/coralline.conf"
AGY_CORALLINE_CONF_DST="$GEMINI_DST/antigravity-cli/coralline.conf"
AGY_KEYBINDINGS_SRC="$GEMINI_SRC/antigravity-cli/keybindings.json"
AGY_KEYBINDINGS_DST="$GEMINI_DST/antigravity-cli/keybindings.json"
AGY_MCP_TMPL_SRC="$GEMINI_SRC/antigravity-cli/mcp_config.json.tmpl"
AGY_MCP_DST="$GEMINI_DST/config/mcp_config.json"
GEMINI_HOOKS_SRC="$GEMINI_SRC/hooks.json"
GEMINI_HOOKS_DST="$GEMINI_DST/config/hooks.json"
SHOAL_CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/shoal"
AGY_SWARM_CONFIG_SRC="$GEMINI_SRC/agy-swarm.local.toml"
AGY_SWARM_CONFIG_DST="$SHOAL_CONFIG_DIR/agy-swarm.local.toml"
# agy (Antigravity CLI) 的 global customization root 是 ~/.gemini/config/，skills 不讀 ~/.gemini/skills
AGY_SKILL_DST="$GEMINI_DST/config/skills"
AGY_AGENT_DST="$GEMINI_DST/config/agents"
# agy 的 shoal 來源是 shoal 的 hosts/agy/dist；維持 symlink 到工作樹（spec R7 明列例外）。
SHOAL_AGY_SRC="${SHOAL_AGY_SRC:-$HOME/Project/Active/shoal/hosts/agy/dist}"

Y='\033[1;33m'
G='\033[1;32m'
R='\033[1;31m'
N='\033[0m'

link_item() {
  local src="$1"
  local dst="$2"
  local label="$3"

  if [ ! -e "$src" ]; then
    printf "${R}  [SKIP] %s -- source missing${N}\n" "$label"
    return
  fi

  if [ -L "$dst" ] && [ "$(readlink "$dst")" = "$src" ]; then
    printf "${G}  [OK]   %s${N}\n" "$label"
    return
  fi

  if [ -e "$dst" ] && [ ! -L "$dst" ]; then
    local backup="${dst}.bak.$(date +%Y%m%d_%H%M%S)"
    printf "${Y}  [BAK]  %s -> %s${N}\n" "$label" "$backup"
    mv "$dst" "$backup"
  elif [ -L "$dst" ]; then
    rm -f "$dst"
  fi

  ln -s "$src" "$dst"
  printf "${G}  [LINK] %s${N}\n" "$label"
}

render_agy_mcp_config() {
  if [ "$(uname)" != "Darwin" ]; then
    printf "${Y}  [SKIP] antigravity CLI mcp_config.json -- MCP 只給 macOS（路徑指向 macOS 上的 dotfile 工具）${N}\n"
    return
  fi

  mkdir -p "$(dirname "$AGY_MCP_DST")"
  local tmp_file="$AGY_MCP_DST.tmp.$$"
  sed "s|__HOME__|$HOME|g" "$AGY_MCP_TMPL_SRC" > "$tmp_file"

  if [ -f "$AGY_MCP_DST" ] && cmp -s "$tmp_file" "$AGY_MCP_DST"; then
    rm -f "$tmp_file"
    printf "${G}  [OK]   antigravity CLI mcp_config.json${N}\n"
    return
  fi

  if [ -e "$AGY_MCP_DST" ]; then
    local backup="${AGY_MCP_DST}.bak.$(date +%Y%m%d_%H%M%S)"
    printf "${Y}  [BAK]  antigravity CLI mcp_config.json -> %s${N}\n" "$backup"
    mv "$AGY_MCP_DST" "$backup"
  fi

  mv "$tmp_file" "$AGY_MCP_DST"
  printf "${G}  [RENDER] antigravity CLI mcp_config.json${N}\n"
}

SHARED_CORE_SKILLS=(
  knowledge-base-router
  community-tech-brief
  jev-tools
  desktop-ops
  term-reels
)

should_install_gemini_skill() {
  local name="$1"

  case "$name" in
    ask-tty)
      return 1
      ;;
    *)
      return 0
      ;;
  esac
}

compose_active_rules() {
  mkdir -p "$ACTIVE_RULES_DIR"
  local tmp_file="$ACTIVE_RULES_SRC.tmp.$$"
  {
    cat "$SHARED_RULES_SRC"
    printf '\n\n<!-- miyago-personal-model:begin -->\n\n'
    if [ -f "$PERSONAL_MODEL_SRC" ]; then
      awk 'NR == 1 && $0 == "---" { frontmatter = 1; next } frontmatter && $0 == "---" { frontmatter = 0; next } !frontmatter { print }' "$PERSONAL_MODEL_SRC"
    else
      printf '%s\n' 'Personal Model unavailable; use shared contract only.' >&2
    fi
    printf '\n<!-- miyago-personal-model:end -->\n\n'
    printf '%s\n\n' '<!-- runtime-adapter:begin -->'
    cat "$GEMINI_SRC/GEMINI.md"
    printf '\n%s\n' '<!-- runtime-adapter:end -->'
    if [ -f "$SHOAL_AGY_SRC/rules/shoal-agy.md" ]; then
      printf '\n'
      cat "$SHOAL_AGY_SRC/rules/shoal-agy.md"
    else
      # 本機沒有 shoal 時沿用已產生檔 adapter 結尾之後的區塊，避免同步時洗掉（與 Personal Model 同策略）
      awk 'kept { print } /<!-- runtime-adapter:end -->/ { kept = 1 }' "$ACTIVE_RULES_SRC" 2>/dev/null
    fi
  } > "$tmp_file"
  mv "$tmp_file" "$ACTIVE_RULES_SRC"
}

printf "${Y}=== Gemini CLI 設定 Symlink ===${N}\n"

mkdir -p "$GEMINI_DST" "$GEMINI_DST/skills" "$AGY_SKILL_DST" "$AGY_AGENT_DST" "$(dirname "$AGY_SETTINGS_DST")" "$(dirname "$GEMINI_HOOKS_DST")" "$SHOAL_CONFIG_DIR"

compose_active_rules
link_item "$ACTIVE_RULES_SRC" "$GEMINI_DST/GEMINI.md" "GEMINI.md"
link_item "$SHARED_RULES_SRC" "$GEMINI_DST/AGENTS.shared.md" "shared agent contract"
link_item "$GEMINI_POLICIES_SRC" "$GEMINI_DST/policies" "policies"
link_item "$AGY_SETTINGS_SRC" "$AGY_SETTINGS_DST" "antigravity CLI settings"
link_item "$AGY_STATUSLINE_SRC" "$AGY_STATUSLINE_DST" "antigravity CLI statusline.sh"
link_item "$AGY_CORALLINE_CONF_SRC" "$AGY_CORALLINE_CONF_DST" "antigravity CLI coralline.conf"
link_item "$AGY_KEYBINDINGS_SRC" "$AGY_KEYBINDINGS_DST" "antigravity CLI keybindings.json"
render_agy_mcp_config
link_item "$GEMINI_HOOKS_SRC" "$GEMINI_HOOKS_DST" "hooks.json"
link_item "$AGY_SWARM_CONFIG_SRC" "$AGY_SWARM_CONFIG_DST" "agy-swarm.local.toml (shoal)"

printf "\n${Y}--- Shared Core Skills ---${N}\n"
for name in "${SHARED_CORE_SKILLS[@]}"; do
  if [ -f "$SHARED_SKILL_SRC/$name/SKILL.md" ]; then
    link_item "$SHARED_SKILL_SRC/$name" "$GEMINI_DST/skills/$name" "skills/$name"
    link_item "$SHARED_SKILL_SRC/$name" "$AGY_SKILL_DST/$name" "config/skills/$name (agy)"
  fi
done

if [ -d "$GEMINI_SKILL_SRC" ]; then
  printf "\n${Y}--- Gemini Native Skills ---${N}\n"
  for skill_dir in "$GEMINI_SKILL_SRC"/*/; do
    name=$(basename "$skill_dir")
    if [ -f "$skill_dir/SKILL.md" ] && should_install_gemini_skill "$name"; then
      link_item "$skill_dir" "$GEMINI_DST/skills/$name" "skills/$name"
      link_item "${skill_dir%/}" "$AGY_SKILL_DST/$name" "config/skills/$name (agy)"
    fi
  done
fi

if [ -d "$CLAUDE_SKILL_SRC" ]; then
  printf "\n${Y}--- Claude Skills (agy) ---${N}\n"
  for skill_dir in "$CLAUDE_SKILL_SRC"/*/; do
    name=$(basename "$skill_dir")
    dst="$AGY_SKILL_DST/$name"
    if [ -f "$skill_dir/SKILL.md" ]; then
      if { [ -e "$dst" ] || [ -L "$dst" ]; } && [ "$(readlink "$dst")" != "$CLAUDE_SKILL_SRC/$name" ]; then
        printf "  [KEEP] config/skills/%s (agy 專用版本，略過)\n" "$name"
        continue
      fi
      link_item "$CLAUDE_SKILL_SRC/$name" "$dst" "config/skills/$name (agy, from claude)"
    fi
  done
fi

if [ -d "$SHOAL_AGY_SRC" ]; then
  # 只裝給 agy：Gemini CLI 沒有這些 subagent 角色
  printf "\n${Y}--- Shoal (agy) ---${N}\n"
  for agent_dir in "$SHOAL_AGY_SRC"/agents/*/; do
    name=$(basename "$agent_dir")
    if [ -f "$agent_dir/agent.md" ]; then
      link_item "${agent_dir%/}" "$AGY_AGENT_DST/$name" "config/agents/$name (agy)"
    fi
  done
  link_item "$SHOAL_AGY_SRC/skills/shoal-orchestration" "$AGY_SKILL_DST/shoal-orchestration" "config/skills/shoal-orchestration (agy)"
else
  printf "${Y}  [SKIP] shoal (agy) -- 找不到 %s；clone miyago9267/shoal 或設定 SHOAL_AGY_SRC${N}\n" "$SHOAL_AGY_SRC"
fi

printf "${G}=== 完成 ===${N}\n"
