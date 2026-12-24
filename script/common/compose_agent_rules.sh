#!/bin/bash
# 組裝 runtime 的 active rules：共用契約、Personal Model、persona、runtime adapter、shoal 區塊。
#
# 用法：
#   compose_agent_rules.sh <claude|codex|gemini|grok|pi|astra>   寫入 config/ai/generated/<runtime>/
#   compose_agent_rules.sh --persona-path <runtime>              印出綁定的 persona 檔路徑
#
# persona 綁定讀自 config/ai/runtime-bindings.yaml 的 persona_bindings。
# 只寫 generated 檔，不改 symlink 或 runtime 設定。
set -euo pipefail

DOTFILE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
AI_DIR="$DOTFILE_DIR/config/ai"
PERSONAL_MODEL_SRC="${PERSONAL_MODEL_SRC:-$AI_DIR/personal-model/PROFILE.md}"
SHOAL_ROOT="${SHOAL_ROOT:-$HOME/Project/Active/shoal}"
SHOAL_AGY_SRC="${SHOAL_AGY_SRC:-$SHOAL_ROOT/hosts/agy/dist}"

persona_path() {
  local name
  name="$(awk -v key="$1:" '/^persona_bindings:/ { on = 1; next } /^[^ ]/ { on = 0 } on && $1 == key { print $2 }' "$AI_DIR/runtime-bindings.yaml")"
  if [ -z "$name" ] || [ ! -s "$AI_DIR/personas/$name.md" ]; then
    printf '%s\n' "no persona bound to runtime: $1" >&2
    return 1
  fi
  printf '%s\n' "$AI_DIR/personas/$name.md"
}

block() { # marker file
  printf '\n<!-- %s:begin -->\n\n' "$1"
  cat "$2"
  printf '\n<!-- %s:end -->\n' "$1"
}

personal_model() {
  if [ -f "$PERSONAL_MODEL_SRC" ]; then
    awk 'NR == 1 && $0 == "---" { frontmatter = 1; next } frontmatter && $0 == "---" { frontmatter = 0; next } !frontmatter { print }' "$PERSONAL_MODEL_SRC"
  else
    printf '%s\n' 'Personal Model unavailable; use shared contract only.' >&2
  fi
}

# 本機沒有 shoal 時沿用已產生檔 adapter 結尾之後的區塊，避免同步時洗掉。
keep_existing_tail() {
  [ ! -f "$output" ] || awk 'kept { print } /<!-- runtime-adapter:end -->/ { kept = 1 }' "$output"
}

if [ "${1:-}" = --persona-path ]; then
  persona_path "${2:?runtime required}"
  exit
fi

runtime="${1:?runtime required}"
adapter="$AI_DIR/$runtime/AGENTS.md"
marker=runtime-adapter
output="$AI_DIR/generated/$runtime/AGENTS.md"
case "$runtime" in
  claude) marker=claude-runtime-adapter ;;
  gemini) adapter="$AI_DIR/gemini/GEMINI.md"; output="$AI_DIR/generated/gemini/GEMINI.md" ;;
  astra) adapter="$AI_DIR/codex/AGENTS.md" ;;
  codex|grok|pi) ;;
  *) printf '%s\n' "unknown runtime: $runtime" >&2; exit 2 ;;
esac
persona="$(persona_path "$runtime")"

mkdir -p "$(dirname "$output")"
tmp_file="$output.tmp.$$"
trap 'rm -f "$tmp_file"' EXIT
{
  if [ "$runtime" = pi ]; then printf '%s\n\n' '<!-- markdownlint-disable MD012 MD013 MD025 -->'; fi
  cat "$AI_DIR/AGENTS.md"
  printf '\n'
  block miyago-personal-model <(personal_model)
  block persona "$persona"
  block "$marker" "$adapter"
  case "$runtime" in
    codex)
      # 與 shoal install.py 的 merge_instruction_text 同形，來源是 shoal committed HEAD，
      # 重新產生後 install.py 不會看到 drift。
      if shoal_bootstrap="$(git -C "$SHOAL_ROOT" show HEAD:templates/agents-md.bootstrap.md 2>/dev/null)"; then
        printf '\n%s\n' "$shoal_bootstrap"
      else
        keep_existing_tail
        printf 'shoal bootstrap unavailable at %s; kept existing shoal-codex block\n' "$SHOAL_ROOT" >&2
      fi
      ;;
    gemini)
      if [ -f "$SHOAL_AGY_SRC/rules/shoal-agy.md" ]; then
        printf '\n'
        cat "$SHOAL_AGY_SRC/rules/shoal-agy.md"
      else
        keep_existing_tail
      fi
      ;;
    astra) block astra-adapter "$AI_DIR/astra/AGENTS.md" ;;
    pi) printf '\n%s\n' '<!-- markdownlint-enable MD012 MD013 MD025 -->' ;;
  esac
} > "$tmp_file"
mv "$tmp_file" "$output"
printf '%s\n' "generated: $output"
