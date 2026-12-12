typeset -a _wsl_mnt_path=()
if [[ -n "${WSL_DISTRO_NAME:-}" ]]; then
  () {
    local -a _linux_path=()
    local _p
    for _p in $path; do
      if [[ "$_p" == /mnt/[a-zA-Z]/* ]]; then
        [[ -d "$_p" ]] && _wsl_mnt_path+=("$_p")
      else
        _linux_path+=("$_p")
      fi
    done
    path=("${_linux_path[@]}")
  }
fi

# p10k instant prompt (must be at the very top)
if [[ -r "${XDG_CACHE_HOME:-$HOME/.cache}/p10k/p10k-instant-prompt-${(%):-%n}.zsh" ]]; then
  . "${XDG_CACHE_HOME:-$HOME/.cache}/p10k/p10k-instant-prompt-${(%):-%n}.zsh"
fi

# Restore XDG-compliant HISTFILE (macOS /etc/zshrc overrides .zshenv)
export HISTFILE="$XDG_STATE_HOME/zsh/history"

ZSH_CACHE_DIR="${ZSH_CACHE_DIR:-$XDG_CACHE_HOME/oh-my-zsh}"
[[ -d "$ZSH_CACHE_DIR/completions" ]] || mkdir -p "$ZSH_CACHE_DIR/completions"

ZSH_THEME="powerlevel10k/powerlevel10k"

plugins=(
	git
	zsh-autosuggestions

	sprunge
)

# User-generated completions (install.linux.sh writes trash-cli's here).
# Must be on fpath BEFORE oh-my-zsh runs compinit.
[ -d "$XDG_DATA_HOME/zsh/site-functions" ] && fpath=("$XDG_DATA_HOME/zsh/site-functions" $fpath)

zstyle ':omz:update' mode disabled
ZSH_DISABLE_COMPFIX=true
[ -f "$ZSH/oh-my-zsh.sh" ] && . "$ZSH/oh-my-zsh.sh"

if command -v fzf &>/dev/null; then
  local _fzf_cache="$XDG_CACHE_HOME/fzf/init.zsh"
  if [[ ! -f "$_fzf_cache" || "${commands[fzf]}" -nt "$_fzf_cache" ]]; then
    mkdir -p "${_fzf_cache:h}"
    fzf --zsh > "$_fzf_cache"
  fi
  source "$_fzf_cache"
fi

[ -f "$HOMEBREW_PREFIX/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh" ] && . "$HOMEBREW_PREFIX/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh"

[ -f "$ZDOTDIR/.p10k.zsh" ] && . "$ZDOTDIR/.p10k.zsh"

# Case-insensitive completion (including first char). Also allow partial-word
# matching on separators and left/right partial matches.
zstyle ':completion:*' matcher-list 'm:{a-zA-Z}={A-Za-z}' 'r:|[._-]=* r:|=*' 'l:|=* r:|=*'

# carapace: unified multi-shell completion for 600+ CLIs (must be after compinit)
if command -v carapace &>/dev/null; then
  export CARAPACE_BRIDGES='zsh,fish,bash,inshellisense'
  export CARAPACE_MATCH=CASE_INSENSITIVE
  if [[ ${functions[_main_complete]-} != 'builtin autoload -X'* ]] && (( $+functions[_main_complete] )); then
    functions[__carapace_orig_main_complete]=$functions[_main_complete]
  fi
  _main_complete() {
    if (( $+functions[__carapace_orig_main_complete] )); then
      functions[_main_complete]=$functions[__carapace_orig_main_complete]
      unfunction __carapace_orig_main_complete
    else
      unfunction _main_complete
      autoload -Uz _main_complete
    fi
    local _carapace_cache="$XDG_CACHE_HOME/carapace/init.zsh"
    if [[ ! -f "$_carapace_cache" || "${commands[carapace]}" -nt "$_carapace_cache" ]]; then
      mkdir -p "${_carapace_cache:h}"
      if carapace _carapace zsh >| "$_carapace_cache.tmp.$$" </dev/null 2>/dev/null; then
        mv -f "$_carapace_cache.tmp.$$" "$_carapace_cache"
      else
        rm -f "$_carapace_cache.tmp.$$"
      fi
    fi
    [[ -r "$_carapace_cache" ]] && source "$_carapace_cache"
    (( $+commands[trash] )) && compdef _files trash
    (( $+compstate )) || return 0
    _main_complete "$@"
  }
fi

# trash has no native carapace spec, so carapace bridges it: every Tab spawns
# captive shells (seconds-long stall on bridge-cache rebuild) and still yields
# nothing, since trash-cli's shtab _trash completes no files. Complete plain
# files instead. Ordering: must come after the carapace source, or its compdef
# for trash wins.
command -v trash &>/dev/null && compdef _files trash

if command -v zoxide &>/dev/null; then
  local _zoxide_cache="$XDG_CACHE_HOME/zoxide/init.zsh"
  if [[ ! -f "$_zoxide_cache" || "${commands[zoxide]}" -nt "$_zoxide_cache" ]]; then
    mkdir -p "${_zoxide_cache:h}"
    zoxide init zsh > "$_zoxide_cache"
  fi
  source "$_zoxide_cache"
fi

if command -v atuin &>/dev/null; then
  () {
    setopt local_options pipe_fail
    local cache="$XDG_CACHE_HOME/atuin/init.zsh" hdr=""
    [[ -r "$cache" ]] && IFS= read -r hdr < "$cache"
    if [[ "$hdr" != "# atuin-filtered-v1" || "${commands[atuin]}" -nt "$cache" ]]; then
      mkdir -p "${cache:h}"
      if {
        print -r -- "# atuin-filtered-v1"
        atuin init zsh --disable-ctrl-r --disable-up-arrow |
          sed -e 's/.*ATUIN_SESSION=.*atuin uuid.*/:/' -e 's/.*prepare-search-index.*/:/'
      } >| "$cache.tmp.$$"; then
        mv -f "$cache.tmp.$$" "$cache"
      else
        rm -f "$cache.tmp.$$"
      fi
    fi
    if [[ -z "${ATUIN_SESSION:-}" || "${ATUIN_SHLVL:-}" != "$SHLVL" ]]; then
      zmodload zsh/datetime 2>/dev/null
      local ts=${EPOCHREALTIME:-0.0} ts_s ts_f
      ts_s=${ts%.*}
      ts_f=${(r:9::0:)${ts#*.}[1,9]}
      printf -v ATUIN_SESSION '%012x7%03x%04x%04x%04x%04x' \
        "$(( ts_s * 1000 + 10#${ts_f[1,3]} ))" \
        "$(( (RANDOM ^ 10#${ts_f[4,9]}) & 0xfff ))" \
        "$(( 0x8000 | (((RANDOM << 1) ^ $$) & 0x3fff) ))" \
        "$(( ((RANDOM << 1) ^ RANDOM) & 0xffff ))" \
        "$(( ((RANDOM << 1) ^ RANDOM) & 0xffff ))" \
        "$(( ((RANDOM << 1) ^ RANDOM) & 0xffff ))"
      export ATUIN_SESSION ATUIN_SHLVL=$SHLVL
    fi
  }
  [[ -r "$XDG_CACHE_HOME/atuin/init.zsh" ]] && source "$XDG_CACHE_HOME/atuin/init.zsh"
  ZSH_AUTOSUGGEST_STRATEGY=(history)
fi

# Generated for envman. Do not edit.
[ -s "$HOME/.config/envman/load.sh" ] && . "$HOME/.config/envman/load.sh"

[ -f "$XDG_CONFIG_HOME/zsh/.aliases" ] && . "$XDG_CONFIG_HOME/zsh/.aliases"

(( $#_wsl_mnt_path )) && path+=("${_wsl_mnt_path[@]}")
unset _wsl_mnt_path

if [[ "$OSTYPE" == darwin* && -n "${KITTY_WINDOW_ID:-}" && -z "${TMUX:-}" ]]; then
  typeset -gi __kitty_git_was_empty=0
  __kitty_git_status_precmd() {
    setopt local_options no_monitor no_notify
    local pwd_path="$PWD" tty_path="$TTY" d="$PWD" json encoded=""
    printf '\033]1337;SetUserVar=IS_NVIM\007'
    [[ -n "$tty_path" && -w "$tty_path" ]] || return 0
    while [[ -n "$d" && ! -e "$d/.git" ]]; do
      d="${d%/*}"
    done
    if [[ -z "${GIT_DIR:-}" && ! -e "${d:-/}/.git" ]]; then
      if (( ! __kitty_git_was_empty )); then
        __kitty_git_was_empty=1
        printf '\033]1337;SetUserVar=git_status=\007' > "$tty_path"
      fi
      return 0
    fi
    __kitty_git_was_empty=0
    (
      json="$(command gitmux -dbg -timeout 500ms "$pwd_path" 2>/dev/null)" || json=""
      if [[ -n "$json" ]]; then
        encoded="$(printf %s "$json" | /usr/bin/base64)"
        encoded="${encoded//$'\n'/}"
      fi
      [[ -w "$tty_path" ]] && printf '\033]1337;SetUserVar=git_status=%s\007' "$encoded" > "$tty_path"
    ) >/dev/null 2>&1 &!
  }
  autoload -Uz add-zsh-hook
  add-zsh-hook precmd __kitty_git_status_precmd
fi

if [[ -n "${WSL_DISTRO_NAME:-}" && -n "${TMUX:-}" ]]; then
  __wsl_interop_preexec() {
    [[ -S "${WSL_INTEROP:-}" ]] && return 0
    local v
    v="$(command tmux show-environment -g WSL_INTEROP 2>/dev/null)" || return
    [[ "$v" == WSL_INTEROP=* ]] && export WSL_INTEROP="${v#WSL_INTEROP=}"
  }
  preexec_functions+=(__wsl_interop_preexec)
fi

#neofetch

