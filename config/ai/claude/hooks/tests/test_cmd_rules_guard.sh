#!/usr/bin/env bash
# cmd-rules-guard.sh（R12 agent-secret run 後不印環境、R13 agent-secret put|rm|delete|set、R14 只為等待的指令）的回歸測試。
# 指令只以 JSON 字串餵給 hook，不會被執行。HOOK 可用環境變數覆寫（teeth check 用）。
set -u
HOOK=${HOOK:-"$(cd "$(dirname "$0")/.." && pwd)/cmd-rules-guard.sh"}
command -v jq >/dev/null 2>&1 || { echo "FAIL 需要 jq"; exit 1; }
fail=0; n=0
run() { # name expect(deny|none) command [bg]
  n=$((n + 1))
  local bg=false; [ "${4:-}" = bg ] && bg=true
  out=$(printf '%s' "$3" | jq -Rs --argjson bg "$bg" '{tool_input:{command:., run_in_background:$bg}}' | bash "$HOOK" 2>/dev/null); rc=$?
  dec=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null)
  text=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' 2>/dev/null)
  ok=0
  if [ "$2" = none ]; then [ -z "$out" ] && ok=1; else [ "$dec" = "$2" ] && printf '%s' "$text" | grep -q "cmd-rules guard" && ok=1; fi
  [ $rc = 0 ] || ok=0
  [ $ok = 1 ] || { echo "FAIL $1 expect=$2 rc=$rc dec=$dec out=$out"; fail=1; }
}

# --- R12 ---
for w in echo printf printenv set export declare tee; do
  run "r12_$w" deny "agent-secret run N -- $w \$X"
done
run r12_bare_env deny 'agent-secret run N -- env'
run r12_redirect deny 'agent-secret run N -- cmd > out.txt'
run r12_redirect_attached deny 'agent-secret run N -- cmd >out.txt'
run r12_append deny 'agent-secret run N -- cmd >> out.txt'
run r12_bash_c deny 'agent-secret run N -- bash -c "echo $X"'
run r12_sh_c_redirect deny "agent-secret run N -- sh -c 'cmd > f'"
run r12_eval deny 'agent-secret run N -- eval "printf %s $X"'
run r12_full_path deny "$HOME/bin/agent-secret run N -- echo hi"
run r12_secret2 deny 'agent-secret2 run N -- echo hi'
run r12_ok_glab none 'agent-secret run N -- glab mr list'
run r12_ok_stderr_merge none 'agent-secret run N -- glab mr list 2>&1'
run r12_ok_env_with_cmd none 'agent-secret run N -- env FOO=1 glab mr list'
run r12_ok_bash_c_plain none 'agent-secret run N -- bash -c "glab mr list"'
run r12_ok_list none 'agent-secret list'
run r12_ok_echo_outside none 'echo hi; agent-secret run N -- glab mr list'
run r12_ok_quoted_mention none "echo 'agent-secret run N -- echo x'"

# --- R13 ---
for w in put rm delete set; do run "r13_$w" deny "agent-secret $w FOO"; done
run r13_secret2 deny 'agent-secret2 put FOO'
run r13_full_path deny "$HOME/dotfile/script/utils/agent-secret rm FOO"
run r13_after_and deny 'cd ~ && agent-secret put FOO'
run r13_ok_list none 'agent-secret list'
run r13_ok_run none 'agent-secret run N -- glab mr list'

# --- R14 ---
run r14_bg_sleep deny 'sleep 30' bg
run r14_bg_sleep_short deny 'sleep 5' bg
run r14_bg_tail deny 'tail -f /var/log/x.log' bg
run r14_bg_tail_F deny 'tail -F x.log' bg
run r14_bg_watch deny 'watch -n 5 ls' bg
run r14_bg_loop deny 'while true; do sleep 5; done' bg
run r14_bg_poll deny 'until [ -f /tmp/x ]; do sleep 2; done' bg
run r14_fg_sleep_30 deny 'sleep 30'
run r14_fg_sleep_10 deny 'sleep 10'
run r14_fg_sleep_minutes deny 'sleep 2m'
run r14_ok_fg_sleep_5 none 'sleep 5'
run r14_ok_fg_sleep_1 none 'sleep 1'
run r14_ok_bg_server none 'npm run dev' bg
run r14_ok_bg_build_then_sleep none 'make build && sleep 5' bg
run r14_ok_fg_sleep_then_work none 'sleep 30 && gh run view'
run r14_ok_fg_tail none 'tail -n 20 x.log'
run r14_ok_fg_tail_f none 'tail -f x.log'
run r14_ok_mention none "echo 'sleep 30'"
run r14_ok_plain none 'ls'

# --- codex-agy-routing R3 ---
SP=/private/tmp/claude-501/s/abc/scratchpad/wt
run c3_bypass deny 'command codex exec --dangerously-bypass-approvals-and-sandbox "x"'
run c3_full_access deny 'command codex exec --sandbox danger-full-access "x"'
run c3_full_access_short deny 'command codex exec -s danger-full-access "x"'
run c3_full_access_eq deny 'command codex exec --sandbox=danger-full-access "x"'
run c3_full_access_config deny 'command codex exec -c sandbox_mode="danger-full-access" "x"'
run c3_bypass_after_and deny 'cd /tmp && command codex exec -m gpt-6.3-astra --dangerously-bypass-approvals-and-sandbox "x"'
run c3_cd_outside deny "command codex exec -m gpt-6.3-astra --sandbox workspace-write --cd $HOME/dotfile \"x\""
run c3_cd_outside_short deny "command codex exec -s workspace-write -C $HOME/Project/Active/shoal \"x\""
run c3_cd_var deny 'command codex exec --sandbox workspace-write --cd "$W" "x"'
run c3_ok_cd_scratch none "command codex exec -m gpt-6.3-astra --sandbox workspace-write --cd $SP \"x\""
run c3_ok_cd_tmp none 'command codex exec --sandbox workspace-write -C /tmp/wt "x"'
run c3_ok_readonly_real_repo none "command codex exec --sandbox read-only --cd $HOME/dotfile \"x\""
run c3_ok_profile_review none "command codex exec --ignore-user-config -p fast --cd $HOME/dotfile \"x\""
run c3_ok_review_cmd none 'codex review'
run c3_alias_bare deny 'codex exec --sandbox read-only "x"'
run c3_alias_bare_after_and deny 'cd /tmp && codex exec -m gpt-6.3-astra "x"'
run c3_alias_bare_env deny 'FOO=1 codex exec "x"'
run c3_ok_full_path none '/opt/homebrew/bin/codex exec --sandbox read-only "x"'
run c3_ok_command none 'command codex exec --sandbox read-only "x"'
run c3_ok_mention none "echo 'command codex exec --sandbox danger-full-access'"
run c3_ok_bare_mention none "echo 'codex exec x'"
run c3_ok_other_tool none 'ls --sandbox danger-full-access'

# 壞輸入：放行
n=$((n + 1))
out=$(printf 'not json' | bash "$HOOK" 2>/dev/null); rc=$?
{ [ -z "$out" ] && [ $rc = 0 ]; } || { echo "FAIL bad_json rc=$rc out=$out"; fail=1; }

# helper 缺失或出錯：命中相關字樣才 deny，不相關指令放行（資料都在 mktemp）
T=$(mktemp -d) || { echo "FAIL mktemp"; exit 1; }
trap 'rm -rf "$T"' EXIT
BASH_BIN=$(command -v bash)
mkdir -p "$T/bin"
for b in jq cat; do ln -s "$(command -v $b)" "$T/bin/$b"; done
run_nopy() { # command -> hook output with PATH lacking python3
  printf '%s' "$1" | jq -Rs '{tool_input:{command:.}}' | PATH="$T/bin" "$BASH_BIN" "$HOOK" 2>/dev/null
}
n=$((n + 1))
out=$(run_nopy 'sleep 30'); printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' | grep -q '規則檢查程式出錯' \
  && [ "$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision')" = deny ] \
  || { echo "FAIL nopy_sleep_deny out=$out"; fail=1; }
n=$((n + 1))
out=$(run_nopy 'agent-secret run N -- echo hi'); [ "$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision')" = deny ] \
  || { echo "FAIL nopy_agent_secret_deny out=$out"; fail=1; }
n=$((n + 1))
out=$(run_nopy 'ls -la'); { [ -z "$out" ]; } || { echo "FAIL nopy_plain_allow out=$out"; fail=1; }

# helper 回傳壞輸出（非零結束，stdout 有或沒有內容）：deny
cp "$HOOK" "$T/cmd-rules-guard.sh"
for body in 'exit 1' 'echo garbage; exit 1'; do
  printf '%s\n' "$body" > "$T/cmd_rules.py"
  n=$((n + 1))
  out=$(printf 'sleep 30' | jq -Rs '{tool_input:{command:.}}' | bash "$T/cmd-rules-guard.sh" 2>/dev/null)
  [ "$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // empty')" = deny ] \
    && printf '%s' "$out" | grep -q '規則檢查程式出錯' || { echo "FAIL helper_bad_output ($body) out=$out"; fail=1; }
done

# R29：每個 deny 訊息都有 agent 自己能走的路
n=$((n + 1))
for c in 'agent-secret run N -- echo hi' 'agent-secret put X' 'sleep 30'; do
  t=$(printf '%s' "$c" | jq -Rs '{tool_input:{command:.}}' | bash "$HOOK" | jq -r '.hookSpecificOutput.permissionDecisionReason')
  printf '%s' "$t" | grep -Eq '改|ScheduleWakeup|阻塞' || { echo "FAIL r29_path $c -> $t"; fail=1; }
done
[ $fail = 0 ] && echo "all passed ($n cases)"; exit $fail
