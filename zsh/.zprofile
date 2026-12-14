case "$OSTYPE" in
  darwin*)
    # /etc/zprofile runs path_helper after .zshenv, moving /usr/bin ahead of user paths.
    typeset -U PATH path
    if [[ -x "$HOMEBREW_PREFIX/bin/brew" ]]; then
      _macos_trash=()
      [[ -d "$HOMEBREW_PREFIX/opt/macos-trash/bin" ]] && _macos_trash=("$HOMEBREW_PREFIX/opt/macos-trash/bin")
      path=(
        "$HOME/.local/bin"
        "/opt/nvim/bin"
        "$PNPM_HOME/bin"
        "$PNPM_HOME"
        "$MISE_DATA_DIR/shims"
        "${_macos_trash[@]}"
        "$HOMEBREW_PREFIX/bin"
        "$HOMEBREW_PREFIX/sbin"
        $path
      )
      unset _macos_trash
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
