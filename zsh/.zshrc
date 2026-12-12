# p10k instant prompt (must be at the very top)
if [[ -r "${XDG_CACHE_HOME:-$HOME/.cache}/p10k/p10k-instant-prompt-${(%):-%n}.zsh" ]]; then
  . "${XDG_CACHE_HOME:-$HOME/.cache}/p10k/p10k-instant-prompt-${(%):-%n}.zsh"
fi

# Restore XDG-compliant HISTFILE (macOS /etc/zshrc overrides .zshenv)
export HISTFILE="$XDG_STATE_HOME/zsh/history"

if [[ "$OSTYPE" == darwin* ]]; then
  ZSH_CACHE_DIR="${ZSH_CACHE_DIR:-$XDG_CACHE_HOME/oh-my-zsh}"
fi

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
  local _carapace_cache="$XDG_CACHE_HOME/carapace/init.zsh"
  if [[ ! -f "$_carapace_cache" || "${commands[carapace]}" -nt "$_carapace_cache" ]]; then
    mkdir -p "${_carapace_cache:h}"
    carapace _carapace zsh > "$_carapace_cache"
  fi
  source "$_carapace_cache"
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
  local _atuin_cache="$XDG_CACHE_HOME/atuin/init.zsh"
  if [[ ! -f "$_atuin_cache" || "${commands[atuin]}" -nt "$_atuin_cache" ]]; then
    mkdir -p "${_atuin_cache:h}"
    atuin init zsh --disable-ctrl-r --disable-up-arrow > "$_atuin_cache"
  fi
  source "$_atuin_cache"
  ZSH_AUTOSUGGEST_STRATEGY=(history)
fi

# Generated for envman. Do not edit.
[ -s "$HOME/.config/envman/load.sh" ] && . "$HOME/.config/envman/load.sh"

[ -f "$XDG_CONFIG_HOME/zsh/.aliases" ] && . "$XDG_CONFIG_HOME/zsh/.aliases"

if [[ "$OSTYPE" == darwin* && -n "${KITTY_WINDOW_ID:-}" && -z "${TMUX:-}" ]]; then
  __kitty_git_status_precmd() {
    setopt local_options no_monitor no_notify
    local pwd_path="$PWD" tty_path="$TTY" json encoded=""
    printf '\033]1337;SetUserVar=IS_NVIM\007'
    [[ -n "$tty_path" && -w "$tty_path" ]] || return 0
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
    local v
    v="$(command tmux show-environment -g WSL_INTEROP 2>/dev/null)" || return
    [[ "$v" == WSL_INTEROP=* ]] && export WSL_INTEROP="${v#WSL_INTEROP=}"
  }
  preexec_functions+=(__wsl_interop_preexec)
fi

#neofetch

