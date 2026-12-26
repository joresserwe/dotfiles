# The default C.UTF-8 locale decodes UTF-8 but ships no per-character width
# table, so ZLE treats CJK/wide glyphs as 1 cell while the terminal renders 2
# — the cursor desyncs and Hangul appears to shift left/right on arrow keys.
# A real UTF-8 locale carries the width data. en_US.UTF-8 must be generated:
# sudo locale-gen en_US.UTF-8
export LANG="en_US.UTF-8"

# XDG(https://specifications.freedesktop.org/basedir-spec/basedir-spec-latest.html)
export XDG_CACHE_HOME="${XDG_CACHE_HOME:-$HOME/.cache}"
export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
export XDG_DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
export XDG_STATE_HOME="${XDG_STATE_HOME:-$HOME/.local/state}"

export DOTFILES_PATH="${DOTFILES_PATH:-$XDG_CONFIG_HOME/.dotfiles}"

# Nested shells (tmux panes inherit ZDOTDIR) re-source this file via
# $ZDOTDIR/.zshenv; -U dedupes the repeated PATH prepends. Guarded for shells
# that do not provide zsh's typeset builtin.
[ -n "${ZSH_VERSION:-}" ] && typeset -U PATH path FPATH fpath

export ZDOTDIR="$XDG_CONFIG_HOME/zsh"
export ZSH="$ZDOTDIR/oh-my-zsh"
skip_global_compinit=1

# NOTE: HISTFILE is set in .zshrc — macOS /etc/zshrc runs after .zshenv
# and overrides it, so the export must happen later in .zshrc.

case "$OSTYPE" in
  darwin*)
    export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-$HOME/Library/Caches/Runtime}"
    export MPLCONFIGDIR="$XDG_CACHE_HOME/matplotlib"
    if [ -n "${ZSH_VERSION:-}" ] && [[ ! -o interactive ]] && [ -r "$DOTFILES_PATH/tether-proxy/env.zsh" ]; then
      . "$DOTFILES_PATH/tether-proxy/env.zsh"
    fi
    export HOMEBREW_PREFIX="/opt/homebrew"
    if [ -x "$HOMEBREW_PREFIX/bin/brew" ]; then
      export HOMEBREW_CELLAR="$HOMEBREW_PREFIX/Cellar"
      export HOMEBREW_REPOSITORY="$HOMEBREW_PREFIX"
      if [ -n "${ZSH_VERSION:-}" ]; then
        fpath[1,0]="$HOMEBREW_PREFIX/share/zsh/site-functions"
        typeset +x FPATH
      fi
      export PATH="$HOMEBREW_PREFIX/bin:$HOMEBREW_PREFIX/sbin${PATH+:$PATH}"
      [ -d "$HOMEBREW_PREFIX/opt/macos-trash/bin" ] && export PATH="$HOMEBREW_PREFIX/opt/macos-trash/bin:$PATH"
      [ -z "${MANPATH-}" ] || { export MANPATH="${MANPATH%"${MANPATH##*[!:]}"}"; export MANPATH=":${MANPATH#"${MANPATH%%[!:]*}"}"; }
      export INFOPATH="$HOMEBREW_PREFIX/share/info:${INFOPATH:-}"
    fi
    if [ -z "${ATUIN_HOME:-}" ] && [ ! -e "$HOME/.atuin/config.toml" ] && [ ! -e "$HOME/.atuin/server.toml" ]; then
      export ATUIN_CONFIG_DIR="${ATUIN_CONFIG_DIR:-$XDG_CONFIG_HOME/atuin}"
    fi
    ;;
  linux*)
    export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$UID}"
    export HOMEBREW_PREFIX="${HOMEBREW_PREFIX:-/home/linuxbrew/.linuxbrew}"
    # brew's curl/openssl read $HOMEBREW_PREFIX/etc/ca-certificates/cert.pem,
    # which never sees roots added via update-ca-certificates (e.g. a
    # TLS-intercepting corp proxy) — point OpenSSL at the system bundle.
    if [ -f /etc/ssl/certs/ca-certificates.crt ]; then
      export SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt
      # Node bundles its own CA store and ignores SSL_CERT_FILE, so behind a
      # TLS-intercepting corp proxy node-based tools — notably the
      # kiro-cli v3/KAS TUI — fail with "self-signed certificate in
      # certificate chain". Point node at the same system bundle.
      export NODE_EXTRA_CA_CERTS=/etc/ssl/certs/ca-certificates.crt
    fi
    if [ -n "${WSL_DISTRO_NAME:-}" ] && [ -z "${WIN_USERPROFILE:-}" ]; then
      # Resolve to the canonical /mnt/<drive>/... path so tools matching ^/mnt/%a/ (e.g. yazi win-trash) work.
      if [ -d "$HOME/Drives/UserProfile" ]; then
        if [ -n "${ZSH_VERSION:-}" ]; then
          _win_profile="$HOME/Drives/UserProfile"
          export WIN_USERPROFILE="${_win_profile:A}"
          unset _win_profile
        else
          export WIN_USERPROFILE="$(readlink -f "$HOME/Drives/UserProfile" 2>/dev/null)"
        fi
      else
        case "$PATH" in
          */mnt/c/Users/*)
            _win_user="${PATH#*/mnt/c/Users/}"
            _win_user="${_win_user%%[/:]*}"
            [ -d "/mnt/c/Users/$_win_user" ] && export WIN_USERPROFILE="/mnt/c/Users/$_win_user"
            unset _win_user
            ;;
        esac
      fi
    fi
    if [ -x "$HOMEBREW_PREFIX/bin/brew" ]; then
      export HOMEBREW_CELLAR="$HOMEBREW_PREFIX/Cellar"
      export HOMEBREW_REPOSITORY="$HOMEBREW_PREFIX/Homebrew"
      if [ -n "${ZSH_VERSION:-}" ]; then
        fpath[1,0]="$HOMEBREW_PREFIX/share/zsh/site-functions"
        typeset +x FPATH
      fi
      export PATH="$HOMEBREW_PREFIX/bin:$HOMEBREW_PREFIX/sbin${PATH+:$PATH}"
      [ -z "${MANPATH-}" ] || { export MANPATH="${MANPATH%"${MANPATH##*[!:]}"}"; export MANPATH=":${MANPATH#"${MANPATH%%[!:]*}"}"; }
      export INFOPATH="$HOMEBREW_PREFIX/share/info:${INFOPATH:-}"
    fi
    ;;
esac

# vim (< 9.1.0327) has no XDG support: EXINIT points it at the XDG vimrc.
# Unlike VIMINIT, EXINIT is read only when no vimrc/init is found, so nvim
# (which has init.lua) never sees it.
export MYVIMRC="$XDG_CONFIG_HOME/vim/vimrc"
export EXINIT='source $MYVIMRC'
export EDITOR=nvim

export MISE_DATA_DIR="$XDG_DATA_HOME/mise"
export MISE_CONFIG_DIR="$XDG_CONFIG_HOME/mise"
export MISE_CACHE_DIR="$XDG_CACHE_HOME/mise"
# eval "$(mise activate zsh)"
export PATH="$MISE_DATA_DIR/shims:$PATH"

export NPM_CONFIG_USERCONFIG="$XDG_CONFIG_HOME/npm/npmrc"
export NPM_CONFIG_CACHE="$XDG_CACHE_HOME/npm"
export PNPM_HOME="$XDG_DATA_HOME/pnpm"
# $PNPM_HOME/bin too: pnpm >=10 places the global bin dir there. Prepend so
# WSL-native binaries beat Windows interop copies under /mnt/c (see the
# ~/.local/bin note below).
export PATH="$PNPM_HOME/bin:$PNPM_HOME:$PATH"

export GOPATH="$XDG_DATA_HOME/go"
export GOMODCACHE="$GOPATH/pkg/mod"
export PATH="$GOPATH/bin:$PATH"

# gradle — ignores XDG, writes to ~/.gradle unless GRADLE_USER_HOME is set
export GRADLE_USER_HOME="$XDG_DATA_HOME/gradle"

export SONAR_USER_HOME="$XDG_CACHE_HOME/sonar"
export JDK_JAVA_OPTIONS="-Djava.util.prefs.userRoot=$XDG_CONFIG_HOME/java"

export DOTNET_CLI_HOME="$XDG_DATA_HOME/dotnet"
export DOTNET_GENERATE_ASPNET_CERTIFICATE=false

export GNUPGHOME="$XDG_DATA_HOME/gnupg"

export OCI_CLI_CONFIG_FILE="$XDG_CONFIG_HOME/oci/config"
export OCI_CONFIG_FILE="$OCI_CLI_CONFIG_FILE"
export OCI_CLI_RC_FILE="$XDG_CONFIG_HOME/oci/oci_cli_rc"

export AWS_CONFIG_FILE="$XDG_CONFIG_HOME/aws/config"
export AWS_SHARED_CREDENTIALS_FILE="$XDG_DATA_HOME/aws/credentials"
export AWS_LOGIN_CACHE_DIRECTORY="$XDG_CACHE_HOME/aws/login/cache"

export AZURE_CONFIG_DIR="$XDG_DATA_HOME/azure"

export WRANGLER_LOG_PATH="$XDG_STATE_HOME/wrangler/logs"

# node REPL history — defaults to ~/.node_repl_history; the parent dir must
# already exist or node silently disables history persistence
export NODE_REPL_HISTORY="$XDG_STATE_HOME/node/repl_history"

# python REPL history — honored by CPython >=3.13 (older versions ignore the
# var and fall back to ~/.python_history)
export PYTHON_HISTORY="$XDG_STATE_HOME/python/history"

export DUCKDB_HISTORY="$XDG_STATE_HOME/duckdb/history"
export PSQL_HISTORY="$XDG_STATE_HOME/psql/history"
export SQLITE_HISTORY="$XDG_STATE_HOME/sqlite/history"

export ATUIN_THEME_DIR="$XDG_CONFIG_HOME/atuin/themes"

export WGETRC="$XDG_CONFIG_HOME/wget/wgetrc"

export PLAYWRIGHT_BROWSERS_PATH="$XDG_CACHE_HOME/ms-playwright"
export PLAYWRIGHT_MCP_CONFIG="$XDG_CONFIG_HOME/playwright/cli.config.json"
export PLAYWRIGHT_MCP_OUTPUT_DIR="$XDG_CACHE_HOME/playwright-cli"

export FZF_DEFAULT_OPTS="--height=40% --layout=reverse --border --info=inline"
export FZF_DEFAULT_COMMAND='fd --type f --hidden --exclude .git'

export PATH="/opt/nvim/bin:$PATH"

# pipx / native tool installs (claude, win32yank, xdg-open shim, ...)
# PREPEND, don't append: on WSL the inherited PATH already contains the
# Windows interop dirs (/mnt/c/...), and appending lets a Windows-side
# claude/node shadow the WSL-native ones — slow 9P round-trips for every
# file op. ~/.local/bin must win inside WSL.
export PATH="$HOME/.local/bin:$PATH"

export CLAUDE_CONFIG_DIR="$XDG_DATA_HOME/claude"

# codex — ignores XDG, defaults to ~/.codex unless CODEX_HOME is set
export CODEX_HOME="$XDG_DATA_HOME/codex"

export DISABLE_TELEMETRY=1

# promptfoo — ignores XDG, defaults to ~/.promptfoo unless PROMPTFOO_CONFIG_DIR
# is set (holds the eval SQLite db, cache, and logs)
export PROMPTFOO_CONFIG_DIR="$XDG_CONFIG_HOME/promptfoo"

# EasyOCR — ignores XDG, defaults to ~/.EasyOCR. EASYOCR_MODULE_PATH points at
# the parent dir; EasyOCR creates model/ and user_network/ underneath it.
export EASYOCR_MODULE_PATH="$XDG_DATA_HOME/easyocr"

export CUDA_CACHE_PATH="$XDG_CACHE_HOME/nv"

# remove less history
export LESSHISTFILE=-

# vscode
# export VSCODE_EXTENSIONS="$XDG_DATA_HOME"/vscode/extensions
