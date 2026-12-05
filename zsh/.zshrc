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
	fzf
	zsh-autosuggestions

	sprunge
)

# User-generated completions (install.linux.sh writes trash-cli's here).
# Must be on fpath BEFORE oh-my-zsh runs compinit.
[ -d "$XDG_DATA_HOME/zsh/site-functions" ] && fpath=("$XDG_DATA_HOME/zsh/site-functions" $fpath)

[ -f "$ZSH/oh-my-zsh.sh" ] && . "$ZSH/oh-my-zsh.sh"
[ -f "$HOMEBREW_PREFIX/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh" ] && . "$HOMEBREW_PREFIX/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh"

[ -f "$ZDOTDIR/.p10k.zsh" ] && . "$ZDOTDIR/.p10k.zsh"

# brew completions (compinit already handled by oh-my-zsh; must run before carapace)
if [[ -d "$HOMEBREW_PREFIX/share/zsh/site-functions" ]]; then
  FPATH="$HOMEBREW_PREFIX/share/zsh/site-functions:${FPATH}"
fi

# Case-insensitive completion (including first char). Also allow partial-word
# matching on separators and left/right partial matches.
zstyle ':completion:*' matcher-list 'm:{a-zA-Z}={A-Za-z}' 'r:|[._-]=* r:|=*' 'l:|=* r:|=*'

# carapace: unified multi-shell completion for 600+ CLIs (must be after compinit)
if command -v carapace &>/dev/null; then
  export CARAPACE_BRIDGES='zsh,fish,bash,inshellisense'
  export CARAPACE_MATCH=CASE_INSENSITIVE
  local _carapace_cache="$XDG_CACHE_HOME/carapace/init.zsh"
  if [[ ! -f "$_carapace_cache" || "$(command -v carapace)" -nt "$_carapace_cache" ]]; then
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

eval "$(zoxide init zsh)"

eval "$(atuin init zsh --disable-ctrl-r --disable-up-arrow)"

# Generated for envman. Do not edit.
[ -s "$HOME/.config/envman/load.sh" ] && . "$HOME/.config/envman/load.sh"

[ -f "$XDG_CONFIG_HOME/zsh/.aliases" ] && . "$XDG_CONFIG_HOME/zsh/.aliases"

if [[ "$OSTYPE" == darwin* && -n "${KITTY_WINDOW_ID:-}" && -z "${TMUX:-}" ]]; then
  __kitty_git_status_precmd() {
    local json
    printf '\033]1337;SetUserVar=IS_NVIM\007'
    json="$(command gitmux -dbg -timeout 500ms "$PWD" 2>/dev/null)" || json=""
    printf '\033]1337;SetUserVar=git_status=%s\007' "$(printf %s "$json" | base64 | tr -d '\n')"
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

