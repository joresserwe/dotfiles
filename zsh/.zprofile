case "$OSTYPE" in
  darwin*)
    # /etc/zprofile runs path_helper after .zshenv, moving /usr/bin ahead of user paths.
    typeset -U PATH path
    if [[ -x "$HOMEBREW_PREFIX/bin/brew" ]]; then
      path=(
        "$HOME/.local/bin"
        "/opt/nvim/bin"
        "$PNPM_HOME/bin"
        "$PNPM_HOME"
        "$MISE_DATA_DIR/shims"
        "$HOMEBREW_PREFIX/bin"
        "$HOMEBREW_PREFIX/sbin"
        $path
      )
    else
      path=(
        "$HOME/.local/bin"
        "/opt/nvim/bin"
        "$PNPM_HOME/bin"
        "$PNPM_HOME"
        "$MISE_DATA_DIR/shims"
        $path
      )
    fi
    ;;
esac
