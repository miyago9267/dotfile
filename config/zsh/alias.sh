# common cmd
# 互動式 -i alias 只在互動 shell 生效，避免 agent 背景 cp/mv 卡在覆寫確認；Claude Code 的 shell snapshot 也是互動 shell 拍的，靠 CLAUDECODE 排除
if [[ $- == *i* && -z ${CLAUDECODE-} ]]; then
  alias rm='rm -i'
  alias cp='cp -i -r'
  alias mv='mv -i'
fi
alias l='ls -l'
alias ll='ls -alFh'
alias py='uv run python'
alias uvr='uv run'
alias uvp='uv run python'
alias nv='nvim'
alias clr='clear'
alias sudo='sudo '
pinkcat() { printf '\e[38;2;245;194;205m'; printcat; printf '\e[0m'; }
alias neofetch='neofetch;pinkcat'
alias fastfetch='fastfetch;pinkcat'
alias ff='fastfetch'
alias rc='~/dotfile/script/utils/runcpp.sh '
alias dt='bash ~/dotfile/script/common/dotfile-track.sh'
alias god='go '
alias du='du -had1'
alias ptr='poetry run '

# 各種ai大混戰
alias codex='codex --dangerously-bypass-approvals-and-sandbox'
alias claude='claude --dangerously-skip-permissions'
alias agy='agy --dangerously-skip-permissions'
# 啟動前先修正 Orca 寫入的 hook matcher，否則 ask_question 的選項不會顯示；用 function 關鍵字，名稱才不會被上面的別名展開
function agy {
  python3 "$HOME/dotfile/script/common/agy_orca_matcher.py" </dev/null >/dev/null 2>&1 || :
  command agy "$@"
}
# alias cc='claude ' # 得想個辦法給clang給揚了

OS_NAME="$(uname -s)"

case "$OS_NAME" in
  Darwin)
    if command -v eza >/dev/null 2>&1; then
      alias ls='eza --icons --group-directories-first'
      alias ll='eza -alh --icons --group-directories-first --git'
      alias tree='eza --tree --icons'
    else
      alias ls='ls -G'
      alias l='ls -l -G'
      alias ll='ls -alFG'
    fi
    alias du='gdu -had1'
    alias flushdns='sudo dscacheutil -flushcache; sudo killall -HUP mDNSResponder'
    alias brewu='brew update && brew upgrade && brew cleanup'
    ;;
  Linux)
    if command -v pacman >/dev/null 2>&1; then
      alias updatepkg='sudo pacman -Syu'
      alias ls='ls --color=auto'
    elif command -v apt >/dev/null 2>&1; then
      alias updatepkg='sudo apt update && sudo apt upgrade'
    fi
    ;;
esac

# yazi: 退出後 cd 到最後所在目錄
function y() {
  local tmp="$(mktemp -t "yazi-cwd.XXXXXX")" cwd
  command yazi "$@" --cwd-file="$tmp"
  IFS= read -r -d '' cwd < "$tmp"
  [ "$cwd" != "$PWD" ] && [ -d "$cwd" ] && builtin cd -- "$cwd"
  rm -f -- "$tmp"
}

# enable ls color (GNU dircolors)
if [ -x /usr/bin/dircolors ]; then
	if [ -r ~/.dircolors ]; then
		eval "$(dircolors -b ~/.dircolors)"
	else
		eval "$(dircolors -b)"
	fi
	alias ls='ls --color=auto'
	alias dir='dir --color=auto'
	alias grep='grep --color=auto'
	alias fgrep='fgrep --color=auto'
	alias egrep='egrep --color=auto'
fi
