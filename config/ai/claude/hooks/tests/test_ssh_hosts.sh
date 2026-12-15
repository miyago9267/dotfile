#!/usr/bin/env bash
# script/common/ssh-hosts 的回歸測試：假 ssh config（含 Include），輸出只有 alias user@host:port，不含任何金鑰或 proxy 內容。
set -u
H=${HELPER:-"$(cd "$(dirname "$0")/../../../../.." && pwd)/script/common/ssh-hosts"}
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0; bad() { echo "FAIL $*"; fail=1; }
cat > "$T/inc.conf" <<EOF
Host aluo
  HostName 10.1.2.3
  User miyago
  Port 2222
  IdentityFile ~/.ssh/KEYFILE_SECRET
  ProxyCommand ssh -W %h:%p PROXY_SECRET
EOF
cat > "$T/config" <<EOF
Include $T/inc.conf
Host web1 web2
  HostName web.example.com
  ProxyJump JUMP_SECRET
Host nohost
Host *
  User deploy
  IdentityFile ~/.ssh/ALLKEY_SECRET
Match host foo
  User nobody
EOF
out=$(SSH_HOSTS_CONFIG="$T/config" python3 "$H" 2>&1); rc=$?
[ $rc = 0 ] || bad "rc=$rc $out"
exp=$'aluo  miyago@10.1.2.3:2222\nweb1  deploy@web.example.com:22\nweb2  deploy@web.example.com:22\nnohost  deploy@nohost:22'
[ "$out" = "$exp" ] || bad "輸出不符：$out"
printf '%s' "$out" | grep -qiE 'SECRET|identityfile|proxy|\.ssh' && bad "輸出含不該有的內容"
out=$(SSH_HOSTS_CONFIG="$T/missing" python3 "$H" 2>&1); [ $? = 0 ] && [ -z "$out" ] || bad "缺檔應該靜默空輸出：$out"
[ $fail = 0 ] && echo "all passed"; exit $fail
