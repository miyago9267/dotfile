#!/bin/bash
# PreToolUse(Bash)：擋下不可逆的 local/git/DB 操作。
# SQL 的 DROP TABLE/DATABASE/SCHEMA 與 TRUNCATE：確定會送進資料庫 client 或直譯器執行時回 deny
# （bypassPermissions 模式下也擋，由 Miyago 自己在 terminal 執行）；只是搜尋、列印或提到字樣的指令不 deny。
# force push 與刪遠端 branch/tag 同樣回 deny（2026-12-11 Miyago 決定停止清單改 deny，取代 2026-09-24 的全面 ask；
# bypassPermissions 模式下也擋，替代路徑是改成非 force 推送，或由 Miyago 自己在 terminal 執行）。
# 其餘規則也不回 ask（2026-12-15 實測 bypass 模式下 ask 仍會跳 Yes/No 等人，SPEC R35）：
#   rm -rf、shred 的目標與 find -delete 的起始路徑不在專案與 temp 目錄 -> deny（R36：同一指令內的變數賦值會解析，mktemp 結果與字面 temp / 專案路徑視為安全，
#   無法解析的變數 deny 並要求改用字面路徑；專案外的刪除屬關卡類，deny 並要求記成阻塞）；sudo、
#   不確定會不會執行的 DROP / TRUNCATE 字樣 -> deny 並附替代路徑；DROP INDEX / VIEW 可由定義重建 -> 放行，只留 systemMessage。
# 2026-10-10 的本機放行決定適用於 git reset --hard 與不含 -x/-X 的 clean。
# git clean 同時強制清除並帶 -x/-X 時擋下，試跑放行。
# 取代原本的 safe-ops skill；kubectl/gcloud 由 ops-write-guard.sh 處理，git add 由 git-add-guard.sh 處理。
guard_destructive() {
set -uo pipefail

# --- SQL：看字樣會不會被執行 ---
# awk 把指令切成 pipeline / simple command（認得引號、$'..'、$() 與 heredoc），`bash -c "..."` 這類帶空白的
# 字串參數、以及 pipe 或 heredoc 餵給 shell 的內容會當成指令再掃一次。每條 pipeline 分三種：
#   執行者：有資料庫 client（psql、mysql ...），或直譯器以 -c / -e / stdin 執行字串（python3 -c、node -e、python3 - <<EOF）
#   不執行：整條都是 echo、grep、rg、git、head、ls 這類只印字、只讀字或只動檔名的指令
#   其他：  不確定（測試 runner、自訂 script ...）
# 輸出 deny：執行者的 pipeline 出現 DROP TABLE/DATABASE/SCHEMA 或 TRUNCATE（不帶 TABLE 的 TRUNCATE 只認資料庫 client）
#      unsure：字樣出現在「其他」的 pipeline，或整條指令另有執行者（沿用改版前的判斷，結果改為 deny）
#      soft： 執行者的 pipeline 出現 DROP INDEX / VIEW（放行，只留提示）
sql_scan() {
  GUARD_CMD="$1" awk '
function enqueue(s) { if (qn < 300) queue[qn++] = s }
function base(w) { sub(/^.*\//, "", w); return w }
# s[i] 起是 "<<"：回傳 heredoc delimiter，HD_NEXT 指向 delimiter 之後
function hd_delim(s, i,    n, c, d, q) {
  n = length(s); i += 2; d = ""
  if (substr(s, i, 1) == "-") i++
  while (i <= n && substr(s, i, 1) ~ /[ \t]/) i++
  while (i <= n) {
    c = substr(s, i, 1)
    if (c == "\047" || c == "\"") { q = c; i++; while (i <= n && substr(s, i, 1) != q) { d = d substr(s, i, 1); i++ } i++; continue }
    if (c == "\\") { d = d substr(s, i + 1, 1); i += 2; continue }
    if (c ~ /[ \t\n;&|()<>]/) break
    d = d c; i++
  }
  HD_NEXT = i
  return d
}
# s[i] 是換行：往下讀到只含 delimiter 的那一行；內容放 HD_BODY，回傳終止行結尾換行的位置
function hd_body(s, i, d,    n, rest, line, p, t, body) {
  n = length(s); body = ""; i++
  while (i <= n) {
    rest = substr(s, i); p = index(rest, "\n")
    line = (p ? substr(rest, 1, p - 1) : rest)
    t = line; gsub(/^[ \t]+|[ \t]+$/, "", t)
    if (t == d) { HD_BODY = body; return (p ? i + p - 1 : n + 1) }
    body = body line "\n"
    i = (p ? i + p : n + 1)
  }
  HD_BODY = body
  return n + 1
}
# s[i] 是 $( 的左括號：找到對應的右括號，內容排進 queue 另外掃，也留在外層 token 裡
function sub_paren(s, i,    n, j, c, depth, x, k, np, pend) {
  n = length(s); depth = 1; j = i + 1; np = 0
  while (j <= n) {
    c = substr(s, j, 1)
    if (c == "\\") { j += 2; continue }
    if (c == "$" && substr(s, j + 1, 1) == "\047") { j += 2; while (j <= n && substr(s, j, 1) != "\047") { if (substr(s, j, 1) == "\\") j++; j++ } j++; continue }
    if (c == "\047") { k = index(substr(s, j + 1), "\047"); if (k == 0) { j = n + 1; break } j += k + 1; continue }
    if (c == "\"") { j++; while (j <= n && substr(s, j, 1) != "\"") { if (substr(s, j, 1) == "\\") j++; j++ } j++; continue }
    if (c == "<" && substr(s, j + 1, 1) == "<") {
      if (substr(s, j + 2, 1) == "<") { j += 3; continue }
      x = hd_delim(s, j); j = HD_NEXT; if (x != "") pend[++np] = x
      continue
    }
    if (c == "\n" && np > 0) { for (k = 1; k <= np; k++) j = hd_body(s, j, pend[k]); np = 0; j++; continue }
    if (c == "(") depth++
    else if (c == ")") { depth--; if (depth == 0) break }
    j++
  }
  x = substr(s, i + 1, j - i - 1)
  enqueue(x); tok = tok " " x " "
  return j + 1
}
function sub_tick(s, i,    n, j, x) {
  n = length(s); j = i + 1
  while (j <= n && substr(s, j, 1) != "`") { if (substr(s, j, 1) == "\\") j++; j++ }
  x = substr(s, i + 1, j - i - 1)
  enqueue(x); tok = tok " " x " "
  return j + 1
}
function endtok() { if (intok) { cn[cur]++; ct[cur, cn[cur]] = tok; cw[cur, cn[cur]] = (tok ~ /[ \t\n]/) } tok = ""; intok = 0 }
function endcmd() { if (cn[cur] > 0) { cp[cur] = pipe; ncmd = cur; cur = ncmd + 1; cn[cur] = 0 } }
function scan(s,    n, i, c, d, j, x, np, pend, pp) {
  n = length(s); i = 1; tok = ""; intok = 0; np = 0
  pipe = ++npipe; cur = ncmd + 1; cn[cur] = 0
  while (i <= n) {
    c = substr(s, i, 1); d = substr(s, i + 1, 1)
    if (c == "\\") { if (d == "\n") { i += 2; continue } tok = tok d; intok = 1; i += 2; continue }
    if (c == "$" && d == "\047") {   # $'"'"'...'"'"'：反斜線可以跳脫單引號
      i += 2; intok = 1
      while (i <= n) {
        c = substr(s, i, 1)
        if (c == "\\") { d = substr(s, i + 1, 1); tok = tok (d == "n" ? "\n" : (d == "t" ? "\t" : d)); i += 2; continue }
        if (c == "\047") { i++; break }
        tok = tok c; i++
      }
      continue
    }
    if (c == "$" && d == "\"") { i++; continue }
    if (c == "\047") {
      j = index(substr(s, i + 1), "\047")
      if (j == 0) { tok = tok substr(s, i + 1); i = n + 1 } else { tok = tok substr(s, i + 1, j - 1); i += j + 1 }
      intok = 1; continue
    }
    if (c == "\"") {
      i++; intok = 1
      while (i <= n) {
        c = substr(s, i, 1); d = substr(s, i + 1, 1)
        if (c == "\\") { tok = tok d; i += 2; continue }
        if (c == "\"") { i++; break }
        if (c == "$" && d == "(") { i = sub_paren(s, i + 1); continue }
        if (c == "`") { i = sub_tick(s, i); continue }
        tok = tok c; i++
      }
      continue
    }
    if (c == "$" && d == "(") { i = sub_paren(s, i + 1); intok = 1; continue }
    if (c == "`") { i = sub_tick(s, i); intok = 1; continue }
    if (c == "#" && !intok) { while (i <= n && substr(s, i, 1) != "\n") i++; continue }
    if (c == "<" && d == "<") {
      endtok()
      if (substr(s, i + 2, 1) == "<") { i += 3; continue }
      x = hd_delim(s, i); i = HD_NEXT
      if (x != "") { np++; pend[np] = x; pp[np] = pipe }
      continue
    }
    if (c == " " || c == "\t") { endtok(); i++; continue }
    if (c == "\n") {
      endtok(); endcmd(); pipe = ++npipe
      for (j = 1; j <= np; j++) { i = hd_body(s, i, pend[j]); nh++; hb[nh] = HD_BODY; hp[nh] = pp[j] }
      np = 0; i++; continue
    }
    if (c == ";") { endtok(); endcmd(); pipe = ++npipe; i++; continue }
    if (c == "&") {
      if (d == "&") { endtok(); endcmd(); pipe = ++npipe; i += 2; continue }
      if (d == ">" || (i > 1 && substr(s, i - 1, 1) ~ /[<>]/)) { tok = tok c; intok = 1; i++; continue }
      endtok(); endcmd(); pipe = ++npipe; i++; continue
    }
    if (c == "|") {
      endtok(); endcmd()
      if (d == "|") { pipe = ++npipe; i += 2 } else if (d == "&") i += 2; else i++
      continue
    }
    if (c == "(" || c == ")") { endtok(); endcmd(); pipe = ++npipe; i++; continue }
    tok = tok c; intok = 1; i++
  }
  endtok(); endcmd()
}
# 把 command k 的參數（指令名之後）當成指令再掃：整串一次，帶空白的參數各一次
function rescan_args(k,    x, s) {
  s = ""
  for (x = cj[k] + 1; x <= cn[k]; x++) { s = s " " ct[k, x]; if (cw[k, x]) enqueue(ct[k, x]) }
  if (s != "") enqueue(s)
}
function analyze(k,    m, j, t, w, x, b, p, k2, pos, flagexec) {
  m = cn[k]; p = cp[k]
  for (j = 1; j <= m; j++) {
    t = ct[k, j]
    if ((t in KW) || t ~ /^[A-Za-z_][A-Za-z0-9_]*=/) continue
    break
  }
  cj[k] = j
  if (j > m) { cnx[k] = 1; return }   # 只有變數指定
  w = base(ct[k, j]); cwd[k] = w
  if (w != "truncate") for (x = 1; x <= m; x++) txt[p] = txt[p] " " ct[k, x]   # coreutils 的 truncate 不是 SQL

  if (w == "xargs") {   # xargs 看它實際要跑的指令
    for (x = j + 1; x <= m; x++) {
      t = ct[k, x]
      if (t ~ /^-[nIPLdsE]$/) { x++; continue }
      if (t ~ /^-/) continue
      break
    }
    if (x <= m && (base(ct[k, x]) in NONEXEC)) { cnx[k] = 1; return }
  } else if (w == "find") {
    for (x = j + 1; x <= m; x++) if (ct[k, x] ~ /^-(exec|execdir|ok|okdir)$/) break
    if (x > m) { cnx[k] = 1; return }
  } else if (w in NONEXEC) {
    cnx[k] = 1
    # git -c alias.x="!cmd" 會執行 cmd
    if (w == "git") for (x = j + 1; x <= m; x++) if (ct[k, x] ~ /^alias\.[^=]*=!/) { t = ct[k, x]; sub(/^[^=]*=!/, "", t); enqueue(t) }
    return
  }
  ex[p] = 1
  for (x = j; x <= m; x++) {
    b = base(ct[k, x])
    if (b in CLIENT) cli[p] = 1
    if (b ~ /^(python[0-9.]*|node|nodejs|bun|deno|ruby|perl|php)$/) {
      # 直譯器：第一個位置參數之前有 -c / -e 這類旗標、位置參數是 - 或 eval、或完全沒有位置參數（讀 stdin）
      pos = 0; flagexec = 0
      for (k2 = x + 1; k2 <= m; k2++) {
        t = ct[k, k2]
        if (t ~ /^[0-9]*[<>]/) continue
        if (t ~ /^(-c|-e|-p|-E|-r|--eval|--print)$/) { flagexec = 1; break }
        if (t == "-" || t == "eval") { flagexec = 1; break }
        if (t ~ /^-/) continue
        pos = 1; break
      }
      if (flagexec || !pos) itp[p] = 1
      break
    }
  }
  if (w in SHELL) {
    pos = 0
    for (x = j + 1; x <= m; x++) { t = ct[k, x]; if (t ~ /^-/ || t ~ /^[0-9]*[<>]/) continue; pos = 1; break }
    if (!pos) {   # shell 從 stdin 讀指令：同一條 pipeline 前面印出來的字、heredoc 都是指令
      shin[p] = 1
      for (k2 = 1; k2 < k; k2++) if (cp[k2] == p && cnx[k2]) rescan_args(k2)
    }
  }
  for (x = j + 1; x <= m; x++) if (cw[k, x]) enqueue(ct[k, x])
}
BEGIN {
  n = split("echo printf git gh glab grep egrep fgrep rg ag sed awk gawk jq yq cat bat tee head tail wc sort uniq cut tr less more ls ll stat file mv cp mkdir touch cd pwd basename dirname diff test [ true false : man which type", a, " ")
  for (i = 1; i <= n; i++) NONEXEC[a[i]] = 1
  n = split("{ } if then else elif fi do done while until ! time function", a, " "); for (i = 1; i <= n; i++) KW[a[i]] = 1
  n = split("psql mysql mariadb sqlite3 sqlite sqlcmd clickhouse-client clickhouse duckdb cockroach pgcli mycli litecli usql mysqlsh sqlplus snowsql bq tsql isql osql trino presto impala-shell spanner-cli turso", a, " ")
  for (i = 1; i <= n; i++) CLIENT[a[i]] = 1
  n = split("bash sh zsh dash ksh", a, " "); for (i = 1; i <= n; i++) SHELL[a[i]] = 1

  dk = 0; dh = 0
  enqueue(ENVIRON["GUARD_CMD"])
  while (qh < qn || dk < ncmd || dh < nh) {
    if (qh < qn) { scan(queue[qh++]); continue }
    if (dk < ncmd) { dk++; analyze(dk); continue }
    dh++
    txt[hp[dh]] = txt[hp[dh]] " " hb[dh]
    if (shin[hp[dh]]) enqueue(hb[dh])
  }
  anyexec = 0
  for (p = 1; p <= npipe; p++) if (cli[p] || itp[p]) anyexec = 1
  deny = 0; unsure = 0; soft = 0
  for (p = 1; p <= npipe; p++) {
    if (txt[p] == "") continue
    t = tolower(txt[p]); gsub(/[\n\t\r]/, " ", t); gsub(/\/\*[^*]*\*\//, " ", t)
    hard = (t ~ /(^|[^a-z0-9_])drop +(table|database|schema)([^a-z0-9_]|$)/ || t ~ /(^|[^a-z0-9_-])truncate +table([^a-z0-9_]|$)/)
    if ((cli[p] || itp[p]) && hard) deny = 1
    if (cli[p] && t ~ /(^|[^a-z0-9_-])truncate +(only +)?["`]?[a-z_]/) deny = 1
    if ((cli[p] || itp[p]) && t ~ /(^|[^a-z0-9_])drop +(materialized +)?(index|view)([^a-z0-9_]|$)/) soft = 1
    # 改版前的字面比對（沒有邊界）：不確定會不會執行、或整條指令另有執行者時維持 ask
    if (t ~ /drop +(table|database|schema)|truncate +table/ && (ex[p] || anyexec)) unsure = 1
  }
  print (deny ? "deny" : (unsure ? "unsure" : (soft ? "soft" : "")))
}'
}
sql_literal() { printf '%s' "$cmd" | grep -qiE '(drop[[:space:]]+(table|database|schema)|truncate[[:space:]]+table)'; }
# 快速排除：所有 sql 結果都要求字樣含 drop 或 truncate（引號與反斜線拆開的字也會被 awk 接回，先拿掉再比）
_sqlq=$(printf '%s' "$cmd" | tr -d "'\"\\\\\n")
_nc=$(shopt -p nocasematch); shopt -s nocasematch
if [[ $_sqlq != *drop* && $_sqlq != *truncate* ]]; then
  sql=""
elif [ ${#cmd} -gt 65536 ]; then
  # 指令過長不做完整解析（逐字掃描的成本隨長度平方成長）：字面命中就 deny，請拆短
  sql=""
  sql_literal && sql=unsure
elif sql=$(sql_scan "$cmd"); then
  :
else
  # 解析失敗時退回字面比對
  sql=""
  sql_literal && sql=unsure
fi
eval "$_nc"
if [ "$sql" = deny ]; then
  jq -n --arg r "destructive-guard：已擋下 DROP / TRUNCATE。這會永久刪除資料或結構、無法復原，agent 不代為執行；替代路徑：改成可還原的做法（軟刪除、備份後再處理、rename 成待刪表），或把它記成「阻塞：DROP / TRUNCATE 需要 Miyago 確認目標資料庫」並繼續做其他範圍內的事。" \
    '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
  exit 0
fi

reason=""
sep='(^|[[:space:];&|`(])'
# --- rm -rf、shred、find -delete（R36）：解析同一指令內的變數賦值，目標在 temp 目錄或專案內才放行 ---
# 判斷結果放 _dg_r：ok（安全）、rel（整個專案 / .git / 含 ..）、gate（專案與 temp 之外）、unres（變數無法解析）
_dg_top=""
_dg_has_dd() { [[ "/$1/" == */../* ]]; }
_dg_classify() { # 路徑 [exact]：exact 允許 temp 根目錄（cd 用），find 允許目前目錄
  local p=$1 t
  _dg_r=gate
  if [[ ${2:-} == shred && "/$p/" == */.git/* ]]; then _dg_r=rel; return 0; fi
  # 清空整個 temp 根目錄（/tmp/*、/tmp/.* 等）不算安全
  [[ $p =~ ^(/tmp|/private/tmp|/var/folders|\$TMPDIR|\$\{TMPDIR\})/+[*?.]*[*?][*?.]*$ ]] && return 0
  case $p in
    /tmp/?*|/private/tmp/?*|/var/folders/?*|'$TMPDIR'/?*|'${TMPDIR}'/?*)
      _dg_has_dd "$p" || _dg_r=ok; return 0 ;;
    /tmp|/private/tmp|/var/folders|'$TMPDIR'|'${TMPDIR}')
      [ "${2:-}" = exact ] && _dg_r=ok; return 0 ;;
    '$'*|'`'*) _dg_r=unres; return 0 ;;
    /*)
      if [ -n "${cwd:-}" ] && [ -z "$_dg_top" ]; then _dg_top=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null || true); [ -z "$_dg_top" ] && _dg_top=$cwd; fi
      t=$_dg_top
      if [ -n "$t" ] && [[ $p == "$t"/?* ]] && ! _dg_has_dd "$p" && [[ $p != "$t"/.git && $p != "$t"/.git/* ]]; then _dg_r=ok; fi
      return 0 ;;
    '~'*) return 0 ;;
  esac
  if [[ ${2:-} == find && ( $p == . || $p == ./ ) ]]; then _dg_r=ok
  elif _dg_has_dd "$p" || [[ $p == .git || $p == .git/* || $p == ./.git || $p == ./.git/* ]]; then _dg_r=rel
  elif [[ $p =~ ^(\./)?\.?[A-Za-z0-9_] ]]; then _dg_r=ok
  else _dg_r=rel; fi
  return 0
}
# 同一指令內的賦值：_dgv_<名稱> = M（mktemp 結果）、L<值>（字面值）、U（無法判斷）
_dg_assign() {
  local rest=$cmd name val inner w prev bad re
  re='(^|[^A-Za-z0-9_$])([A-Za-z_][A-Za-z0-9_]*)=("?\$\([^)]*\)"?|`[^`]*`|"[^"]*"|'"'"'[^'"'"']*'"'"'|[^[:space:];&|)]*)'
  while [[ $rest =~ $re ]]; do
    name=${BASH_REMATCH[2]}; val=${BASH_REMATCH[3]}
    rest=${rest#*"${BASH_REMATCH[0]}"}
    case $val in
      \"\$\(*|\$\(*|\`*|\"\`*)
        if [[ $val =~ ^\"?(\$\(|\`)[[:space:]]*mktemp([[:space:]]|\)|\`|\"|$) ]]; then
          inner=${val#*mktemp}; inner=${inner%[\)\`\"]*}; inner=${inner//\"/}; bad=0; prev=""
          set -f
          for w in $inner; do
            if [[ $prev == -p || $w == --tmpdir=* || $w == */* ]]; then
              w=${w#--tmpdir=}; _dg_classify "$w" exact; [ "$_dg_r" = ok ] || bad=1
            fi
            prev=$w
          done
          set +f
          if [ $bad = 0 ]; then printf -v "_dgv_$name" '%s' M; else printf -v "_dgv_$name" '%s' U; fi
        else
          printf -v "_dgv_$name" '%s' U
        fi ;;
      *)
        val=${val//\"/}; val=${val//\'/}
        if [[ $val == *'$('* || $val == *'`'* ]]; then printf -v "_dgv_$name" '%s' U; else printf -v "_dgv_$name" 'L%s' "$val"; fi ;;
    esac
  done
}
# 解析一個目標（已去掉引號）：結果在 _dg_r
_dg_resolve() { # token [exact|find|shred|rm]
  local tk=$1 name suf ref v re1 re2
  re1='^\$\{([A-Za-z_][A-Za-z0-9_]*)\}(.*)$'; re2='^\$([A-Za-z_][A-Za-z0-9_]*)(.*)$'
  if [[ $tk =~ $re1 || $tk =~ $re2 ]]; then
    name=${BASH_REMATCH[1]}; suf=${BASH_REMATCH[2]}
    if [ -n "$suf" ] && [[ $suf != /* ]]; then _dg_r=unres; return 0; fi
    if [[ ( ${2:-} == find || ${2:-} == shred ) && ( $suf == *'$'* || $suf == *'`'* ) ]]; then _dg_r=unres; return 0; fi
    ref="_dgv_$name"; v=${!ref-}
    case $v in
      M) if [ -z "$suf" ] || ! _dg_has_dd "$suf"; then _dg_r=ok; else _dg_r=gate; fi ;;
      L?*) _dg_classify "${v#L}$suf" "${2:-}" ;;
      *) if [ "$name" = TMPDIR ]; then _dg_classify "$tk" "${2:-}"; else _dg_r=unres; fi ;;
    esac
    return 0
  fi
  if [[ $tk == *'$'* || $tk == *'`'* ]]; then
    if [[ ${2:-} == find || ${2:-} == shred ]]; then _dg_r=unres; return 0; fi
    _dg_classify "$tk" "${2:-}"
    [ "$_dg_r" = ok ] || _dg_r=unres
    return 0
  fi
  _dg_classify "$tk" "${2:-}"
}

_dg_py=${BASH_SOURCE[0]%/*}/shell_cmd.py
[[ ${BASH_SOURCE[0]} == */* ]] || _dg_py=./shell_cmd.py
_dg_q=$(printf '%s' "$cmd" | tr -d "'\"\\\\\n")
calls="[]"
if [[ $_dg_q =~ (^|[^A-Za-z0-9_])(rm|shred)([^A-Za-z0-9_]|$) ||
      ( $_dg_q == *find* && $_dg_q == *-delete* ) ||
      ( $_dg_q == *git* && $_dg_q == *clean* ) ]]; then
  if ! calls=$(printf '%s' "$cmd" | python3 "$_dg_py" destructive 2>/dev/null); then
    reason="阻塞：無法解析刪除指令，請確認 python3 與 shell_cmd.py 可用後再試。"
  elif [[ $calls != "[]" ]] && jq -e 'any(.[]; .tool == "git clean")' <<<"$calls" >/dev/null; then
    reason="阻塞：git clean 強制清除搭配 -x 或 -X 會刪除已忽略的檔案。請改用 git clean -fd，或先用 git clean -nx 查看清單。"
  fi
  if [ -n "$reason" ]; then
    jq -n --arg r "$reason" \
      '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
    exit 0
  fi
fi
if [[ $calls != "[]" ]]; then
  _dg_assign
  # cd 到專案與 temp 之外時，後面的相對路徑不再代表專案內
  cdbad=0
  while IFS= read -r t; do
    [ -z "$t" ] && continue
    t=${t//\"/}; t=${t//\'/}
    _dg_resolve "$t" exact; [ "$_dg_r" = ok ] || cdbad=1
  done < <(printf '%s' "$cmd" | grep -oE "${sep}cd[[:space:]]+[^;&|[:space:]]+" | sed -E 's/^[^c]*cd[[:space:]]+//' || true)
  g_gate=""; g_rel=""; g_unres=""
  while IFS= read -r -d '' tool && IFS= read -r -d '' t; do
    if [ "$tool" = xargs ]; then g_unres="$g_unres $t <xargs 管線給的目標>"; continue; fi
    [ -z "$t" ] && continue
    t=${t//\"/}; t=${t//\'/}
    _dg_resolve "$t" "${tool%% *}"
    if [ "$_dg_r" = ok ] && [ $cdbad = 1 ] && [[ $t != /* && $t != '$'* && $t != '~'* ]]; then _dg_r=gate; fi
    case $_dg_r in
      gate) g_gate="$g_gate $tool $t" ;;
      rel) g_rel="$g_rel $tool $t" ;;
      unres) g_unres="$g_unres $tool $t" ;;
    esac
  done < <(jq -j '.[] | .tool as $tool |
    (if .xargs then "xargs", "\u0000", $tool, "\u0000" else empty end),
    (.targets[] | select(test("^[0-9]*[<>]") | not) | $tool, "\u0000", ., "\u0000")' <<<"$calls")
  if [ -n "$g_gate$g_rel$g_unres" ]; then
    reason="destructive-guard：已擋下刪除操作。"
    [ -n "$g_gate" ] && reason="阻塞：刪除目標在專案與 temp 目錄之外（$(printf '%s' "$g_gate" | head -c 120)）。專案外的刪除不可逆，agent 不代為執行；請記成「阻塞：刪除專案外路徑」留給 Miyago，然後繼續做其他範圍內的事。"
    [ -n "$g_rel" ] && reason="$reason 刪除目標是整個專案、.git 或含 ..（$(printf '%s' "$g_rel" | head -c 120)）。請改成專案內明確的子路徑（例如 ./build），或改用 temp 目錄。"
    [ -n "$g_unres" ] && reason="$reason 刪除目標的變數無法解析（$(printf '%s' "$g_unres" | head -c 120)）。請改用字面路徑，或用 scratchpad 底下的路徑（也可在同一條指令內用 T=\$(mktemp -d) 建立再刪 \"\$T\"）。"
    jq -n --arg r "$reason" \
      '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
    exit 0
  fi
fi

# 拿掉 git 全域參數（-C path、-c k=v、--git-dir= 等），讓 git -C x reset --hard 也比對得到
[[ $cmd == *git* ]] && cmd=$(printf '%s' "$cmd" | sed -E ':a
s/(git)[[:space:]]+(-C|-c)[[:space:]]+[^[:space:];&|]+/\1/g
s/(git)[[:space:]]+(--git-dir|--work-tree|--namespace)=[^[:space:];&|]+/\1/g
s/(git)[[:space:]]+(--no-pager|--bare|-P)([[:space:]])/\1\3/g
ta')

if printf '%s' "$cmd" | grep -qE "${sep}git[[:space:]]+push([[:space:]][^;&|]*)?[[:space:]](--force([[:space:]]|=|$)|--force-with-lease|-f([[:space:]]|$)|\+[^[:space:]]+)"; then
  reason="force push 會改寫遠端歷史"
elif printf '%s' "$cmd" | grep -qE "${sep}git[[:space:]]+push([[:space:]][^;&|]*)?[[:space:]](--delete|-d([[:space:]]|$)|:[^[:space:]]+)"; then
  reason="會刪除遠端分支或 tag"
fi
if [ -n "$reason" ]; then
  jq -n --arg r "阻塞：destructive-guard 已擋下（${reason}）。這類操作 agent 不代為執行，bypass 模式下也一樣；替代路徑：改成非 force 的推送（例如 revert 或新增 commit、不刪遠端分支），或把它記成「阻塞：${reason}」留給 Miyago，然後繼續做其他範圍內的事。" \
    '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
  exit 0
fi

if [ "$sql" = unsure ]; then
  reason="DROP / TRUNCATE 字樣出現在無法確認是否會執行的指令裡。若只是搜尋、測試名稱或文件文字，請把字樣從指令拿掉（例如把測試名稱改成不含 drop table 的寫法，或先寫進檔案再用 Read 讀）；若確實要執行，屬不可逆操作，請記成「阻塞：DROP / TRUNCATE 需要 Miyago 確認」並繼續做其他範圍內的事"
elif printf '%s' "$cmd" | grep -qE "${sep}sudo([[:space:]]|$)"; then
  reason="規則禁止 sudo/root。替代路徑：改用不需要 root 的做法（使用者層安裝、使用者自己的目錄、非特權 port），或記成「阻塞：需要 root 才能做 <事項>」並繼續做其他範圍內的事"
elif [ "$sql" = soft ]; then
  jq -n --arg m "[destructive-guard] DROP INDEX / VIEW 會移除資料庫結構（不刪資料，可由定義重建），已放行；請確認有保留定義。" '{systemMessage:$m}'
  exit 0
fi

[ -z "$reason" ] && exit 0
jq -n --arg r "destructive-guard：已擋下（${reason}）。" \
  '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -uo pipefail
  command -v jq >/dev/null 2>&1 || exit 0
  input=$(cat)
  cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null)
  [ -z "$cmd" ] && exit 0
  cwd=$(printf '%s' "$input" | jq -r '.cwd // empty' 2>/dev/null)
  guard_destructive
fi
