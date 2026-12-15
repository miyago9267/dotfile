#!/usr/bin/env bash
# dispatch-state.py（R3、R4）與 R5（child 內部驗證歸到 session）的回歸測試。
# 全部用 mktemp：DISPATCH_STATE、BASH_WRITE_STATE 指到暫存目錄，不碰真的 ~/.claude/state。
# HOOK 可用環境變數覆寫（mutation gate 用）。
set -u
HD="$(cd "$(dirname "$0")/.." && pwd)"
HOOK=${HOOK:-"$HD/dispatch-state.py"}
GUARD="$HD/agent-dispatch-guard.py"; EVID="$HD/completion-evidence-guard.py"
command -v jq >/dev/null 2>&1 || { echo "FAIL 需要 jq"; exit 1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export DISPATCH_STATE="$T/state" BASH_WRITE_STATE="$T/bw"
fail=0
bad() { echo "FAIL $*"; fail=1; }

# pre 走 agent-dispatch-guard（它在通過其他檢查後呼叫 dispatch-state.admit）
pre() { # session caller(main|agent_id) subagent_type tool_use_id → 印 deny 或 allow
  local out
  out=$(python3 - "$@" <<'PY' | HOOK_UNUSED=1 python3 "$GUARD" 2>/dev/null
import json, sys
s, caller, sub, tuid = sys.argv[1:5]
p = {"session_id": s, "tool_use_id": tuid, "tool_name": "Agent", "tool_input": {"subagent_type": sub, "prompt": "x"}}
if caller != "main":
    p["agent_id"] = caller
print(json.dumps(p))
PY
)
  if printf '%s' "$out" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; then
    printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecisionReason' > "$T/last_reason"; echo deny
  else echo allow; fi
}
ev() { # mode session agent_id agent_type [transcript]
  python3 -c 'import json,sys; a=sys.argv; print(json.dumps({"session_id":a[2],"agent_id":a[3],"agent_type":a[4],"agent_transcript_path":a[5] if len(a)>5 else ""}))' "$@" | python3 "$HOOK" "$1"
}
expect() { [ "$2" = "$3" ] || bad "$1 expect=$2 got=$3"; }
recs() { jq -rc "$2" "$DISPATCH_STATE/$1.json"; }

# --- R4：3 個並行後第 4 個擋 ---
S=s1
for i in 1 2 3; do expect "par$i" allow "$(pre $S main shoal:executor tu$i)"; done
expect par4 deny "$(pre $S main shoal:executor tu4)"
grep -q '等現有 subagent 回報再派，或把工作併進現有的 subagent' "$T/last_reason" || bad "deny 訊息缺替代做法"
expect nrec3 3 "$(recs $S '.records|length')"                       # deny 的不記錄
# 另一個 caller 不受 main 的上限影響
expect other_caller allow "$(pre $S ag1 shoal:scout tuc1)"
# SubagentStart 配對、一個 Stop 後放行
ev start $S aid1 shoal:executor
expect paired aid1 "$(recs $S '.records[0].agent_id')"
expect still_deny deny "$(pre $S main shoal:executor tu5)"
ev stop $S aid1 shoal:executor
expect after_stop allow "$(pre $S main shoal:executor tu6)"
expect stop_removed 0 "$(recs $S '[.records[]|select(.agent_id=="aid1")]|length')"

# --- 配對只看同 subagent_type 最舊的未配對紀錄 ---
S=s2
pre $S main shoal:scout a >/dev/null; sleep 0.05; pre $S main shoal:executor b >/dev/null; sleep 0.05; pre $S main shoal:executor c >/dev/null
ev start $S X shoal:executor
expect pair_oldest b "$(recs $S '.records[]|select(.agent_id=="X")|.tool_use_id')"
ev start $S Y shoal:neon
expect pair_none 0 "$(recs $S '[.records[]|select(.agent_id=="Y")]|length')"

# --- TTL：超過 30 分鐘的紀錄丟棄 ---
S=s3
python3 - "$DISPATCH_STATE/$S.json" <<'PY'
import json, sys, time
old = time.time() - 1900
json.dump({"records": [{"caller": "main", "tool_use_id": f"o{i}", "subagent_type": "executor", "t": old, "agent_id": f"old{i}"} for i in range(3)], "done": {}}, open(sys.argv[1], "w"))
PY
expect ttl_allow allow "$(pre $S main shoal:executor n1)"
expect ttl_dropped 1 "$(recs $S '.records|length')"

# --- 配對失敗（舊的未配對紀錄）只算 session 總量 ---
S=s4
python3 - "$DISPATCH_STATE/$S.json" <<'PY'
import json, sys, time
old = time.time() - 120
json.dump({"records": [{"caller": "main", "tool_use_id": f"u{i}", "subagent_type": "executor", "t": old} for i in range(5)], "done": {}}, open(sys.argv[1], "w"))
PY
for i in 1 2 3; do expect "unpaired_ok$i" allow "$(pre $S main shoal:executor m$i)"; done   # main 5 個舊未配對不算 per-caller，總量到 8
expect session_cap deny "$(pre $S ag9 shoal:scout z1)"
grep -q '本 session' "$T/last_reason" || bad "session 上限訊息"

# --- state 壞掉不擋，記 errors.log，之後自癒 ---
S=s5
mkdir -p "$DISPATCH_STATE"; printf '{broken' > "$DISPATCH_STATE/$S.json"
expect corrupt_allow allow "$(pre $S main shoal:executor k1)"
[ -s "$DISPATCH_STATE/errors.log" ] || bad "壞掉的 state 沒有寫 errors.log"
expect healed 1 "$(recs $S '.records|length')"
# state 目錄不可寫也不擋
out=$(DISPATCH_STATE=/dev/null/x python3 - <<'PY' | DISPATCH_STATE=/dev/null/x python3 "$GUARD" 2>&1
import json
print(json.dumps({"session_id": "s6", "tool_use_id": "q", "tool_input": {"subagent_type": "shoal:executor", "prompt": "x"}}))
PY
)
[ -z "$out" ] || bad "state 目錄不可寫時應無輸出：$out"
# 沒有 session_id 不記錄
printf '{"tool_input":{"subagent_type":"shoal:executor","prompt":"x"}}' | python3 "$GUARD"
[ ! -e "$DISPATCH_STATE/unknown.json" ] || bad "沒有 session_id 不應建立 state"
# 壞輸入不崩
printf 'not json' | python3 "$HOOK" stop; [ $? = 0 ] || bad "stop 壞輸入"
printf 'not json' | python3 "$HOOK" start; [ $? = 0 ] || bad "start 壞輸入"

# --- R5：child 內部驗證歸到 session，main 收尾 ---
child() { # 檔名 步驟... ：E:path / B:cmd（成功）/ F:cmd（失敗）/ A:type:id（內部 Agent，id 為 tool_use_id）
  local out="$T/$1.jsonl"; shift
  python3 - "$out" "$@" <<'PY'
import json, sys
out, steps = sys.argv[1], sys.argv[2:]
rows = [{"type": "user", "isSidechain": True, "message": {"role": "user", "content": "任務"}}]
for i, s in enumerate(steps):
    k, _, v = s.partition(":")
    tid = f"c{i}"
    if k == "E": name, inp = "Edit", {"file_path": v}
    elif k in "BF": name, inp = "Bash", {"command": v}
    else:
        sub, _, tid = v.rpartition(":"); name, inp = "Agent", {"subagent_type": sub, "prompt": "x"}
    rows.append({"type": "assistant", "isSidechain": True, "message": {"role": "assistant", "content": [{"type": "tool_use", "id": tid, "name": name, "input": inp}]}})
    rows.append({"type": "user", "isSidechain": True, "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": tid, "content": "ok", **({"is_error": True} if k == "F" else {})}]}})
open(out, "w").write("\n".join(json.dumps(r) for r in rows) + "\n")
PY
}
main_tr() { # 檔名 tool_use_id agent_id|-：main 派一個 executor 的 transcript
  python3 - "$T/$1.jsonl" "$2" "$3" <<'PY'
import json, sys
out, tid, aid = sys.argv[1:4]
txt = "完成" if aid == "-" else f"done\nagentId: {aid} (internal)"
rows = [{"type": "user", "message": {"role": "user", "content": "做事"}},
        {"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "id": tid, "name": "Agent", "input": {"subagent_type": "shoal:executor", "prompt": "x"}}]}},
        {"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": tid, "content": [{"type": "text", "text": txt}]}]}}]
open(out, "w").write("\n".join(json.dumps(r, ensure_ascii=False) for r in rows) + "\n")
PY
}
stopgate() { # session transcript → allow|block
  local rc
  python3 -c 'import json,sys; print(json.dumps({"session_id":sys.argv[1],"transcript_path":sys.argv[2],"last_assistant_message":"已完成。"}))' "$1" "$T/$2.jsonl" | python3 "$EVID" >/dev/null 2>&1; rc=$?
  [ $rc = 0 ] && echo allow || echo block
}

# 對照：沒有摘要＝原行為，派 executor 就算改檔而被擋
main_tr m0 tm0 am0; expect r5_nosummary block "$(stopgate r5x m0)"

# 方向一：executor 內部改檔後派 verifier 驗證，main 放行
child c1 "E:/r/a.sh" "A:shoal:verifier:cv1"
main_tr m1 tm1 a1; ev stop r5a a1 shoal:executor "$T/c1.jsonl"
expect r5_verified allow "$(stopgate r5a m1)"
# 內部用成功的 Bash 驗證也放行
child c2 "E:/r/a.sh" "B:bash tests/test_a.sh"
main_tr m2 tm2 a2; ev stop r5b a2 shoal:executor "$T/c2.jsonl"
expect r5_bash_verified allow "$(stopgate r5b m2)"
# 方向二：executor 內部改檔沒驗證，main 被擋，訊息點出內部改的檔
child c3 "E:/r/a.sh"
main_tr m3 tm3 a3; ev stop r5c a3 shoal:executor "$T/c3.jsonl"
expect r5_unverified block "$(stopgate r5c m3)"
python3 - "$T/m3.jsonl" "$EVID" "$DISPATCH_STATE/r5c.json" <<'PY' || bad "r5 訊息沒有點出內部改檔"
import json, subprocess, sys
msg = subprocess.run(["python3", sys.argv[2]], input=json.dumps({"session_id": "r5c", "transcript_path": sys.argv[1], "last_assistant_message": "已完成。"}), capture_output=True, text=True).stderr
sys.exit(0 if "內部改了" in msg and "a.sh" in msg else 1)
PY
# 改檔之後的驗證失敗不算
child c4 "E:/r/a.sh" "F:bash tests/test_a.sh"
main_tr m4 tm4 a4; ev stop r5d a4 shoal:executor "$T/c4.jsonl"
expect r5_failed_verify block "$(stopgate r5d m4)"
# 驗證在改檔之前不算
child c5 "B:bash tests/test_a.sh" "E:/r/a.sh"
main_tr m5 tm5 a5; ev stop r5e a5 shoal:executor "$T/c5.jsonl"
expect r5_verify_before_edit block "$(stopgate r5e m5)"
# 只改文件不算改檔：executor 回報後 main 仍依原行為被擋（有摘要但 wrote 為空走原路徑）
# 巢狀：executor 內部派的 executor 未驗證 → 外層 executor 沒驗證 → main 被擋；之後派 verifier 驗證 → 放行
child n_inner "E:/r/b.sh"
ev stop r5f inner1 shoal:executor "$T/n_inner.jsonl"
python3 - "$T/n_outer.jsonl" <<'PY'
import json, sys
rows = [{"type": "user", "isSidechain": True, "message": {"role": "user", "content": "任務"}},
        {"type": "assistant", "isSidechain": True, "message": {"role": "assistant", "content": [{"type": "tool_use", "id": "ci", "name": "Agent", "input": {"subagent_type": "shoal:executor", "prompt": "x"}}]}},
        {"type": "user", "isSidechain": True, "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "ci", "content": "agentId: inner1"}]}}]
open(sys.argv[1], "w").write("\n".join(json.dumps(r) for r in rows) + "\n")
PY
main_tr m6 tm6 outer1; ev stop r5f outer1 shoal:executor "$T/n_outer.jsonl"
expect r5_nested_unverified block "$(stopgate r5f m6)"
child n_inner2 "E:/r/b.sh" "A:shoal:verifier:cv2"
ev stop r5g inner2 shoal:executor "$T/n_inner2.jsonl"
sed 's/inner1/inner2/' "$T/n_outer.jsonl" > "$T/n_outer2.jsonl"
main_tr m7 tm7 outer2; ev stop r5g outer2 shoal:executor "$T/n_outer2.jsonl"
expect r5_nested_verified allow "$(stopgate r5g m7)"
# 沒有 agentId 時靠派工紀錄的 tool_use_id 對上（SubagentStart 配對 → SubagentStop）
S=r5h
pre $S main shoal:executor tm8 >/dev/null; ev start $S a8 shoal:executor
child c8 "E:/r/a.sh" "B:bash tests/test_a.sh"
main_tr m8 tm8 -; ev stop $S a8 shoal:executor "$T/c8.jsonl"
expect r5_pair_fallback allow "$(stopgate $S m8)"
# transcript 讀不到：摘要失敗只記 log，main 維持原行為（擋）
main_tr m9 tm9 a9; ev stop r5i a9 shoal:executor "$T/not-exist.jsonl"
expect r5_missing_transcript block "$(stopgate r5i m9)"

[ $fail = 0 ] && echo "PASS test_dispatch_state"
exit $fail
