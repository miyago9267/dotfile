#!/usr/bin/env bash
# agy (Antigravity CLI) statusline adapter for coralline.
# Reads agy status JSON on stdin, maps schema + terminal width with one jq call,
# and renders via ~/.claude/coralline/statusline.sh with isolated agy config.

read -t 5 -r -d '' input || true
[ -z "$input" ] && exit 0
command -v jq >/dev/null 2>&1 || exit 0

jq_out=$(jq -r '
def to_rl:
  if (type == "object") and ((.disabled // false) == false) and ((.remaining_fraction | type) == "number") then
    (((1 - .remaining_fraction) * 100) | if . < 0 then 0 elif . > 100 then 100 else (. * 100 | round / 100) end) as $used
    | (if ((.reset_time | type) == "string") and ((.reset_time | length) > 0) then .reset_time
       elif ((.reset_in_seconds | type) == "number") and (.reset_in_seconds > 0) then ((now + .reset_in_seconds) | floor)
       else null end) as $rst
    | { used_percentage: $used } + (if $rst != null then { resets_at: $rst } else {} end)
  else null end;

def find_bucket($q; $primary; $re):
  ($q[$primary] | to_rl) as $p
  | if $p != null then $p
    else ([$q | to_entries[] | select((.key | test($re; "i")) and ((.value | type) == "object") and ((.value.disabled // false) == false)) | (.value | to_rl) | select(. != null)] | .[0] // null)
    end;

((if (.model | type) == "object" then (.model.id // .model.display_name // "") else "" end) | ascii_downcase | test("claude|gpt")) as $is_3p
| (if (.quota | type) == "object" then
    {
      rl5: find_bucket(.quota; (if $is_3p then "3p-5h" else "gemini-5h" end); "5h"),
      rl7: find_bucket(.quota; (if $is_3p then "3p-weekly" else "gemini-weekly" end); "weekly|7d")
    }
   else { rl5: null, rl7: null } end) as $rl
| ({
    cwd: (.cwd // .workspace.current_dir // ""),
    workspace: (.workspace // { current_dir: (.cwd // "") }),
    session_id: (.session_id // .conversation_id // ""),
    transcript_path: (.transcript_path // "")
  }
  + (if (.model | type) == "object" then { model: { id: (.model.id // ""), display_name: (.model.display_name // .model.id // "") } } else {} end)
  + (if ((.model | type) == "object") and ((.model.effort | type) == "string") and ((.model.effort | length) > 0) then { effort: { level: .model.effort } } else {} end)
  + (if .context_window != null then { context_window: .context_window } else {} end)
  + (if ((.cost | type) == "object") and (.cost.total_usd != null) then { cost: { total_cost_usd: .cost.total_usd } } else {} end)
  + (if ($rl.rl5 != null or $rl.rl7 != null) then
      { rate_limits: ((if $rl.rl5 != null then { five_hour: $rl.rl5 } else {} end) + (if $rl.rl7 != null then { seven_day: $rl.rl7 } else {} end)) }
     else {} end)
  ) as $mapped
| (.terminal_width | if (type == "number") and (. > 0) then (floor | tostring) elif (type == "string") and test("^[1-9][0-9]*$") then . else "" end) as $tw
| (($mapped.model.display_name // $mapped.model.id // "agy") | tostring | gsub("[\r\n]+"; " ")) as $mname
| (if (($mapped.context_window | type) == "object") and (($mapped.context_window.used_percentage | type) == "number") then "\($mapped.context_window.used_percentage | round)%" else "--%" end) as $ctx_s
| (if $rl.rl5 != null then "\($rl.rl5.used_percentage | round)%" else "--%" end) as $r5_s
| (if $rl.rl7 != null then "\($rl.rl7.used_percentage | round)%" else "--%" end) as $r7_s
| "\($tw)\n\($mname) · ctx \($ctx_s) · 5h \($r5_s) · 7d \($r7_s)\n\($mapped | tojson)"
' <<< "$input" 2>/dev/null) || exit 0

{
  IFS= read -r term_w
  IFS= read -r fallback
  IFS= read -r mapped
} <<< "$jq_out"

[ -z "$mapped" ] && exit 0

case "$term_w" in
  ''|*[!0-9]*) ;;
  *) [ "$term_w" -gt 0 ] && export COLUMNS="$term_w" ;;
esac

CORALLINE_BIN="${CORALLINE_BIN:-$HOME/.claude/coralline/statusline.sh}"
CORALLINE_AGY_CONF="${CORALLINE_CONFIG:-$HOME/.gemini/antigravity-cli/coralline.conf}"

if [ -f "$CORALLINE_BIN" ]; then
  cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/coralline-agy"
  [ -d "$cache_dir" ] || mkdir -p "$cache_dir"
  CORALLINE_CONFIG="$CORALLINE_AGY_CONF" bash "$CORALLINE_BIN" <<< "$mapped"
else
  printf '%s\n' "$fallback"
fi
