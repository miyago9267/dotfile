#!/bin/bash
# Verify that runtime adapters retain the canonical shared contract anchors.

set -euo pipefail

dotfile_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source_file="$dotfile_dir/config/ai/AGENTS.md"
compose_script="$dotfile_dir/script/common/compose_agent_rules.sh"
personal_model_file="$dotfile_dir/config/ai/personal-model/PROFILE.md"
codex_active_file="$dotfile_dir/config/ai/generated/codex/AGENTS.md"
claude_active_file="$dotfile_dir/config/ai/generated/claude/AGENTS.md"
gemini_active_file="$dotfile_dir/config/ai/generated/gemini/GEMINI.md"
grok_active_file="$dotfile_dir/config/ai/generated/grok/AGENTS.md"
astra_active_file="$dotfile_dir/config/ai/generated/astra/AGENTS.md"
pi_active_file="$dotfile_dir/config/ai/generated/pi/AGENTS.md"
claude_settings_file="$dotfile_dir/config/ai/claude/settings.json"
claude_adapter_file="$dotfile_dir/config/ai/claude/AGENTS.md"
grok_file="$dotfile_dir/config/ai/grok/AGENTS.md"
shoal_dir="${SHOAL_ROOT:-$HOME/Project/Active/shoal}"
# shoal 由 Claude plugin 安裝；實際安裝處是 plugin cache 裡的 skill（路徑取自 installed_plugins.json）。
claude_plugin_root="$(jq -r '.plugins["shoal@shoal"][0].installPath // empty' "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/installed_plugins.json" 2>/dev/null || true)"
claude_skill_file="$claude_plugin_root/skills/shoal-orchestration/SKILL.md"

test -s "$source_file"
test -s "$personal_model_file"
test -s "$codex_active_file"
test -s "$claude_active_file"
test -s "$gemini_active_file"
test -s "$grok_active_file"
test -s "$astra_active_file"
test -s "$pi_active_file"

language_files=(
  "$source_file"
  "$dotfile_dir/config/ai/codex/AGENTS.md"
  "$dotfile_dir/config/ai/gemini/GEMINI.md"
  "$grok_file"
  "$dotfile_dir/config/ai/astra/AGENTS.md"
  "$dotfile_dir/config/ai/codex/skills/human-voice/SKILL.md"
  "$dotfile_dir/config/ai/claude/skills/human-voice/SKILL.md"
)
for language_file in "${language_files[@]}"; do
  if ! grep -Fq '繁體中文' "$language_file"; then
    printf '%s\n' "Traditional Chinese policy anchor missing: $language_file" >&2
    exit 1
  fi
done
for anchor in \
  '## 語言與溝通' \
  '預設使用台灣繁體中文' \
  '## Truthfulness' \
  '## Safety and verification' \
  '## Runtime boundary'; do
  grep -Fq "$anchor" "$source_file"
done
grep -Fq 'User-facing output 預設使用台灣繁體中文' "$dotfile_dir/config/ai/codex/AGENTS.md"
grep -Fq 'User-facing output 預設使用台灣繁體中文' "$dotfile_dir/config/ai/gemini/GEMINI.md"
grep -Fq 'user-facing prose 預設使用台灣繁體中文' "$grok_file"
grep -Fq '預設使用台灣繁體中文' "$dotfile_dir/config/ai/codex/skills/human-voice/SKILL.md"
grep -Fq '預設使用台灣繁體中文' "$dotfile_dir/config/ai/claude/skills/human-voice/SKILL.md"
grep -Fq '完成宣告規則' "$dotfile_dir/config/ai/codex/skills/human-voice/SKILL.md"
grep -Fq '完成宣告規則' "$dotfile_dir/config/ai/claude/skills/human-voice/SKILL.md"

if jq -e '
  ((.enabledPlugins // {}) | has("dev-discipline@dev-discipline")) or
  ((.extraKnownMarketplaces // {}) | has("dev-discipline"))
' "$claude_settings_file" >/dev/null; then
  printf '%s\n' 'dev-discipline must remain detached from Claude runtime settings' >&2
  exit 1
fi
if ! jq -e '
  .pluginConfigs["agents-md@builtin"].options.instructionFiles == "claude-md-and-agents-md"
' "$claude_settings_file" >/dev/null; then
  printf '%s\n' 'Claude AGENTS.md instruction loading mode is not configured' >&2
  exit 1
fi
grep -Fq '# Claude Runtime Adapter -- Miyago' "$claude_adapter_file"
grep -Fq '# Claude Runtime Adapter -- Miyago' "$claude_active_file"
if [ -e "$dotfile_dir/config/ai/claude/CLAUDE.md" ] || rg -n '^@AGENTS\.md$|`@AGENTS\.md`|config/ai/claude/CLAUDE\.md' "$claude_adapter_file" >/dev/null; then
  printf '%s\n' 'Claude legacy CLAUDE.md entry must not remain managed' >&2
  exit 1
fi
shared_line_count=$(wc -l < "$source_file" | tr -d ' ')
if ! cmp -s <(head -n "$shared_line_count" "$codex_active_file") "$source_file"; then
  printf '%s\n' 'Codex composed rules do not start with canonical shared rules' >&2
  exit 1
fi
if ! cmp -s <(head -n "$shared_line_count" "$claude_active_file") "$source_file"; then
  printf '%s\n' 'Claude composed rules do not start with canonical shared rules' >&2
  exit 1
fi
if ! cmp -s <(head -n "$shared_line_count" "$gemini_active_file") "$source_file"; then
  printf '%s\n' 'Gemini composed rules do not start with canonical shared rules' >&2
  exit 1
fi
if ! cmp -s <(head -n "$shared_line_count" "$grok_active_file") "$source_file"; then
  printf '%s\n' 'Grok composed rules do not start with canonical shared rules' >&2
  exit 1
fi
if ! cmp -s <(head -n "$shared_line_count" "$astra_active_file") "$source_file"; then
  printf '%s\n' 'Astra composed rules do not start with canonical shared rules' >&2
  exit 1
fi

for opencode_config in \
  "$dotfile_dir/config/opencode/opencode.json" \
  "$dotfile_dir/config/opencode-studio/opencode.json" \
  "$dotfile_dir/config/opencode-harness/opencode.json"; do
  grep -Fq '~/.config/miyago-agent/AGENTS.md' "$opencode_config"
  grep -Fq '~/.config/miyago-agent/personal-model/PROFILE.md' "$opencode_config"
  jq -e '[.instructions[] | select(. == "~/.config/miyago-agent/PERSONA.md")] | length == 1' "$opencode_config" >/dev/null || {
    printf '%s\n' "OpenCode persona instruction missing: $opencode_config" >&2
    exit 1
  }
done
test -L "${XDG_CONFIG_HOME:-$HOME/.config}/miyago-agent/AGENTS.md"
test -L "${XDG_CONFIG_HOME:-$HOME/.config}/miyago-agent/personal-model/PROFILE.md"
test -s "${XDG_CONFIG_HOME:-$HOME/.config}/miyago-agent/AGENTS.md"
test -s "${XDG_CONFIG_HOME:-$HOME/.config}/miyago-agent/personal-model/PROFILE.md"

for active_file in "$claude_active_file" "$codex_active_file" "$gemini_active_file" "$grok_active_file" "$astra_active_file" "$pi_active_file"; do
  grep -Fq 'Miyago Personal Model' "$active_file"
  grep -Fq '<!-- miyago-personal-model:begin -->' "$active_file"
  grep -Fq '<!-- miyago-personal-model:end -->' "$active_file"
  if ! cmp -s \
    <(awk 'NR == 1 && $0 == "---" { frontmatter = 1; next } frontmatter && $0 == "---" { frontmatter = 0; next } !frontmatter { print }' "$personal_model_file" | sed '/^[[:space:]]*$/d') \
    <(awk '/<!-- miyago-personal-model:begin -->/{inside=1; next} /<!-- miyago-personal-model:end -->/{inside=0} inside {print}' "$active_file" | sed '/^[[:space:]]*$/d'); then
    printf '%s\n' "Personal Model is stale in generated entry: $active_file" >&2
    exit 1
  fi
done
while IFS= read -r skill_file; do
  case "$skill_file" in
    "$dotfile_dir/config/ai/claude/skills/safe-ops/SKILL.md"|"$dotfile_dir/config/ai/gemini/skills/safe-ops/SKILL.md"|"$dotfile_dir/config/ai/astra/skills/safe-ops/SKILL.md") ;;
    *)
      printf '%s\n' "unexpected alwaysApply skill: $skill_file" >&2
      exit 1
      ;;
  esac
done < <(rg -l '^alwaysApply: true$' \
  "$dotfile_dir/config/ai/claude/skills" \
  "$dotfile_dir/config/ai/codex/skills" \
  "$dotfile_dir/config/ai/gemini/skills" \
  "$dotfile_dir/config/ai/astra/skills" 2>/dev/null || true)

for skill_name in safe-ops tdd diagnose architecture-review reverse-skill-router final-state-publication; do
  grep -Fxq "$skill_name" "$dotfile_dir/config/ai/astra/skills-allowlist.txt"
done
test -x "$dotfile_dir/script/common/setup_astra.sh"
# persona：共用來源不含任何角色名、角色梗或舊別名；每個 generated entry 恰好一個 persona 區塊，
# 內容等於 runtime-bindings.yaml 綁定的 personas/<name>.md，且不含別家的角色名。
grep -Fq 'runtime-bindings.yaml' "$dotfile_dir/config/ai/AGENT-ENTRY.md"
retired_names='哈基米|MonikAI|monika-large|studio-monika'
for neutral_file in "$source_file" "$personal_model_file" "$dotfile_dir/config/ai/memories/MEMORY.md"; do
  if grep -nE "$retired_names|大小姐|白龍娘|貓娘|吸血鬼|大肥魚|規則書|茶會|本龍|喵|[Mm]onika|[Aa]stra" "$neutral_file" >&2; then
    printf '%s\n' "Persona-specific text or retired alias in neutral source: $neutral_file" >&2
    exit 1
  fi
done
persona_label() {
  case "$1" in
    claude) printf '大小姐' ;;
    codex) printf '白龍娘' ;;
    gemini) printf '貓娘' ;;
    grok) printf '吸血鬼' ;;
    *) printf '%s\n' "unknown persona: $1" >&2; return 1 ;;
  esac
}
check_persona() { # runtime generated_file
  local persona own name foreign="$retired_names|大肥魚"
  persona="$(bash "$compose_script" --persona-path "$1")"
  own="$(persona_label "$(basename "$persona" .md)")"
  for name in 大小姐 白龍娘 貓娘 吸血鬼; do
    [ "$name" = "$own" ] || foreign="$foreign|$name"
  done
  if [ "$(grep -Fxc '<!-- persona:begin -->' "$2")" != 1 ] || [ "$(grep -Fxc '<!-- persona:end -->' "$2")" != 1 ]; then
    printf '%s\n' "Generated entry must contain exactly one persona block: $2" >&2
    exit 1
  fi
  if ! cmp -s \
    <(sed '/^[[:space:]]*$/d' "$persona") \
    <(awk '/^<!-- persona:begin -->$/{inside=1; next} /^<!-- persona:end -->$/{inside=0} inside' "$2" | sed '/^[[:space:]]*$/d'); then
    printf '%s\n' "Persona block differs from $persona: $2" >&2
    exit 1
  fi
  grep -Fq "$own" "$persona"
  if grep -nE "$foreign" "$2" >&2; then
    printf '%s\n' "Generated entry mixes personas or retired names: $2" >&2
    exit 1
  fi
}
check_persona claude "$claude_active_file"
check_persona codex "$codex_active_file"
check_persona gemini "$gemini_active_file"
check_persona grok "$grok_active_file"
check_persona astra "$astra_active_file"
check_persona pi "$pi_active_file"
codex_plugin_template="$dotfile_dir/plugins/monika-codex/templates/AGENTS.md"
check_persona codex "$codex_plugin_template"
opencode_persona="${XDG_CONFIG_HOME:-$HOME/.config}/miyago-agent/PERSONA.md"
test -L "$opencode_persona"
cmp -s "$opencode_persona" "$(bash "$compose_script" --persona-path opencode)" || {
  printf '%s\n' "OpenCode persona link differs from runtime-bindings.yaml: $opencode_persona" >&2
  exit 1
}
grep -Fq 'gpt-6-astra' "$dotfile_dir/config/ai/astra/AGENTS.md"
test -L "$HOME/.codex/skills/knowledge-base-router"
test -f "$HOME/.codex/skills/knowledge-base-router/SKILL.md"
test -L "$HOME/.codex/hooks/experience-observe.py" || {
  echo "Codex experience hook is not linked" >&2
  exit 1
}
test -x "$HOME/.codex/hooks/experience-observe.py" || {
  echo "Codex experience hook is not executable" >&2
  exit 1
}
if [ -e "$HOME/.codex/hooks/context-route.py" ]; then
  echo "Codex context route hook must remain inactive" >&2
  exit 1
fi
test -f "$HOME/.codex/hooks.json" || {
  echo "Codex hooks.json is missing" >&2
  exit 1
}
jq -e --arg command "$HOME/.codex/hooks/experience-observe.py" \
  'any(.hooks.UserPromptSubmit[]?.hooks[]?; .command == $command)' \
  "$HOME/.codex/hooks.json" >/dev/null || {
  echo "Codex experience hook is not enabled in hooks.json" >&2
  exit 1
}
grep -Fq 'rules come from `config/ai/AGENTS.md`' "$grok_file"
# grok 的 shoal 由 shoal 產生與安裝（tools/install_grok.py）；檢查 shoal dist，
# 並比對 ~/.grok 實際安裝的 rules marker。未安裝或版本不同只警告，不讓檢查失敗。
grok_dist="$shoal_dir/hosts/grok/dist"
grok_version="$(cat "$shoal_dir/hosts/grok/VERSION")"
test -f "$grok_dist/rules/shoal-grok.md"
test -f "$grok_dist/agents/verifier.md"
test -f "$grok_dist/roles/verifier.toml"
test -f "$grok_dist/hooks/shoal-grok.json"
grep -Fq "<!-- shoal-grok v$grok_version -->" "$grok_dist/rules/shoal-grok.md"
grok_installed_rules="${GROK_HOME:-$HOME/.grok}/rules/shoal-grok.md"
if ! grep -Fq "<!-- shoal-grok v$grok_version -->" "$grok_installed_rules" 2>/dev/null; then
  printf '%s\n' "warning: shoal-grok v$grok_version is not installed in $grok_installed_rules; run python3 $shoal_dir/tools/install_grok.py" >&2
fi

for root_adapter in "$source_file" "$grok_file"; do
  if grep -Eq 'For material plans|Route material work|Missing roles, hooks|Preserve shoal' "$root_adapter"; then
    printf '%s\n' "shoal policy leaked into root adapter: $root_adapter" >&2
    exit 1
  fi
done

if [ -e "$dotfile_dir/config/ai/codex/AGENT_RULES_SHARED.md" ]; then
  printf '%s\n' 'Codex-owned shared contract copy must not return' >&2
  exit 1
fi

for anchor in \
  'not enough data' \
  'goal -> in-scope -> stop condition' \
  'low-risk、local、可逆' \
  '只有 in-scope actions 與 acceptance checks 都通過'; do
  grep -Fq "$anchor" "$source_file"
done

for anchor in \
  'Completion claim gate' \
  '完成但尚未驗證'; do
  grep -Fq "$anchor" "$dotfile_dir/config/ai/claude/hooks/persona-reminder.sh"
done
grep -Fq '只有 in-scope actions 與 acceptance checks 都通過' "$codex_active_file"

for anchor in \
  'Runtime integration' \
  'rules come from `config/ai/AGENTS.md`'; do
  grep -Fq "$anchor" "$grok_file"
done

# shoal：版本 marker 必須出現在「實際安裝處」，且與 shoal dist 記錄的版本一致。
# claude 裝在 shoal plugin cache 的 skill（auto-update 安裝 plugin），agy 併入 generated GEMINI.md（setup_gemini.sh 產生）。
check_shoal_marker() {
  local host="$1" dist_file="$2" installed_file="$3" marker
  marker=$(grep -m1 -E "^<!-- shoal-$host v[^ ]+ -->$" "$dist_file" || true)
  if [ -z "$marker" ]; then
    printf '%s\n' "shoal-$host marker missing in shoal dist: $dist_file" >&2
    exit 1
  fi
  if ! grep -Fxq "$marker" "$installed_file"; then
    printf '%s\n' "shoal-$host marker '$marker' missing in installed file: $installed_file" >&2
    exit 1
  fi
}
check_shoal_marker claude \
  "$shoal_dir/plugins/claude/skills/shoal-orchestration/SKILL.md" "$claude_skill_file"
check_shoal_marker agy \
  "$shoal_dir/hosts/agy/dist/rules/shoal-agy.md" "$gemini_active_file"

# opencode 的輸出全是 JSON，沒有 marker；改成 dotfile 內的 catalog / routing 必須與 shoal dist 逐位元組相同。
for opencode_json in catalog.json routing.json; do
  if ! cmp -s "$dotfile_dir/.opencode/shoal/$opencode_json" "$shoal_dir/hosts/opencode/dist/$opencode_json"; then
    printf '%s\n' ".opencode/shoal/$opencode_json differs from shoal hosts/opencode/dist/$opencode_json" >&2
    exit 1
  fi
done

python3 "$dotfile_dir/script/common/portable_paths.py" --check

printf '%s\n' 'agent rule sync: OK'
