#!/bin/bash
set -euo pipefail

DOTFILE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ASTRA_SRC="$DOTFILE_DIR/config/ai/astra"
CODEX_SRC="$DOTFILE_DIR/config/ai/codex"
ACTIVE_RULES_SRC="$DOTFILE_DIR/config/ai/generated/astra/AGENTS.md"
ALLOWLIST_FILE="$ASTRA_SRC/skills-allowlist.txt"
ASTRA_TARGET_ROOT="${ASTRA_TARGET_ROOT:-}"

resolve_skill_source() {
  local name="$1"
  local candidate

  for candidate in \
    "$ASTRA_SRC/skills/$name" \
    "$CODEX_SRC/skills/$name" \
    "$DOTFILE_DIR/config/ai/shared/skills/$name"; do
    if [ -f "$candidate/SKILL.md" ]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done

  printf '%s\n' "missing Astra skill source: $name" >&2
  return 1
}

link_managed() {
  local src="$1"
  local dst="$2"

  if [ -L "$dst" ] && [ "$(readlink "$dst")" = "$src" ]; then
    return 0
  fi
  if [ -e "$dst" ] && [ ! -L "$dst" ]; then
    printf '%s\n' "refusing to overwrite existing file: $dst" >&2
    return 1
  fi
  if [ -L "$dst" ]; then
    rm -f "$dst"
  fi
  ln -s "$src" "$dst"
}

sync_target() {
  local name
  local source_dir

  [ -n "$ASTRA_TARGET_ROOT" ] || return 0
  mkdir -p "$ASTRA_TARGET_ROOT/skills"
  link_managed "$ACTIVE_RULES_SRC" "$ASTRA_TARGET_ROOT/AGENTS.md"

  while IFS= read -r name || [ -n "$name" ]; do
    [[ -z "$name" || "$name" == \#* ]] && continue
    source_dir="$(resolve_skill_source "$name")"
    link_managed "$source_dir" "$ASTRA_TARGET_ROOT/skills/$name"
  done < "$ALLOWLIST_FILE"
}

bash "$DOTFILE_DIR/script/common/compose_agent_rules.sh" astra
sync_target
if [ -n "$ASTRA_TARGET_ROOT" ]; then
  printf '%s\n' "linked: $ASTRA_TARGET_ROOT"
fi
