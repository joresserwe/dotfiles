#!/usr/bin/env bash
# install.linux.sh — WSL2/Ubuntu installer for the dotfiles repo.
# Counterpart to install.sh (macOS). Idempotent. Designed to be re-runnable.

# -E (errtrace): without it the ERR trap below stays silent for failures
# inside functions.
set -Eeuo pipefail

# Under set -e a mid-run death is easy to misread as success when the log is
# piped or backgrounded — print the failing line loudly instead.
trap 'echo "ERROR: install.linux.sh failed at line $LINENO: $BASH_COMMAND" >&2' ERR

# ----- XDG defaults --------------------------------------------------------
export XDG_CACHE_HOME="${XDG_CACHE_HOME:-$HOME/.cache}"
export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
export XDG_DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
export XDG_STATE_HOME="${XDG_STATE_HOME:-$HOME/.local/state}"
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$UID}"

DOTFILES_PATH="${DOTFILES_PATH:-$XDG_CONFIG_HOME/.dotfiles}"

# Log every run under XDG state, keeping the newest 5. The guard keeps the
# self re-exec below writing to the same file instead of starting a new one.
if [ -z "${DOTFILES_INSTALL_LOG:-}" ]; then
  install_log_dir="$XDG_STATE_HOME/dotfiles/logs"
  mkdir -p "$install_log_dir"
  export DOTFILES_INSTALL_LOG="$install_log_dir/install-$(date +%Y%m%d-%H%M%S).log"
  : >"$DOTFILES_INSTALL_LOG"
  exec > >(tee -a "$DOTFILES_INSTALL_LOG") 2>&1
  ls -1t "$install_log_dir"/install-*.log 2>/dev/null | tail -n +6 | while IFS= read -r old_log; do rm -f -- "$old_log"; done
  echo "Logging to $DOTFILES_INSTALL_LOG"
fi

if [ -d "$DOTFILES_PATH/.git" ]; then
  before_head="$(git -C "$DOTFILES_PATH" rev-parse HEAD 2>/dev/null)"
  git -C "$DOTFILES_PATH" pull --ff-only || echo "dotfiles pull skipped (offline/dirty/diverged)"
  after_head="$(git -C "$DOTFILES_PATH" rev-parse HEAD 2>/dev/null)"
  if [ "$before_head" != "$after_head" ] && [ -z "${DOTFILES_REEXEC:-}" ]; then
    echo "dotfiles updated — re-executing installer..."
    DOTFILES_REEXEC=1 exec bash "$DOTFILES_PATH/install.linux.sh" "$@"
  fi
fi

# ----- Library -------------------------------------------------------------
if [ ! -f "$DOTFILES_PATH/lib/common.sh" ]; then
  echo "ERROR: $DOTFILES_PATH/lib/common.sh not found. Clone the dotfiles repo first." >&2
  exit 1
fi
# shellcheck source=lib/common.sh
source "$DOTFILES_PATH/lib/common.sh"
# shellcheck source=lib/apps.sh
source "$DOTFILES_PATH/lib/apps.sh"

DOTFILES_PROFILE_FILE="$XDG_STATE_HOME/dotfiles/profile"
DOTFILES_PROFILE_ARG=""
for arg in "$@"; do
  case "$arg" in
    --light) DOTFILES_PROFILE_ARG="light" ;;
    --full)  DOTFILES_PROFILE_ARG="full" ;;
    *)
      apps_parse_arg "$arg" && continue
      echo "Usage: install.linux.sh [--light|--full] [--select]" >&2
      echo "  --light  lightweight no-GPU profile: reduced zebar/WT effects and CLI animations off" >&2
      echo "  --full   full profile: full zebar effects and CLI animations on (default on first run)" >&2
      apps_usage >&2
      echo "Without a flag, the profile persisted in $DOTFILES_PROFILE_FILE is reused." >&2
      exit 1
      ;;
  esac
done
DOTFILES_PROFILE_PREV="$(cat "$DOTFILES_PROFILE_FILE" 2>/dev/null || true)"
case "$DOTFILES_PROFILE_PREV" in
  light|full) ;;
  *) DOTFILES_PROFILE_PREV="" ;;
esac
export DOTFILES_PROFILE="${DOTFILES_PROFILE_ARG:-${DOTFILES_PROFILE_PREV:-full}}"
mkdir -p "${DOTFILES_PROFILE_FILE%/*}"
printf '%s' "$DOTFILES_PROFILE" > "$DOTFILES_PROFILE_FILE"
log_step "Install profile: $DOTFILES_PROFILE (persisted in $DOTFILES_PROFILE_FILE)"
apps_setup

# ============================================================================
# Phase 0 — Bootstrap (XDG dirs, apt packages, Homebrew on Linux)
# ============================================================================
log_step "Phase 0: Bootstrap"

ensure_dir \
  "$XDG_CACHE_HOME" \
  "$XDG_CONFIG_HOME" \
  "$XDG_DATA_HOME" \
  "$XDG_STATE_HOME" \
  "$XDG_STATE_HOME/zsh" \
  "$XDG_STATE_HOME/atuin/logs" \
  "$XDG_CONFIG_HOME/npm" \
  "$XDG_CONFIG_HOME/vim" \
  "$XDG_STATE_HOME/vim" \
  "$XDG_STATE_HOME/node" \
  "$XDG_STATE_HOME/python" \
  "$XDG_STATE_HOME/duckdb" \
  "$XDG_STATE_HOME/psql" \
  "$XDG_STATE_HOME/sqlite" \
  "$XDG_CACHE_HOME/wget" \
  "$XDG_DATA_HOME/duckdb" \
  "$XDG_DATA_HOME/gnupg"
chmod 700 "$XDG_DATA_HOME/gnupg"

log_step "apt: install base packages from apt/packages.txt"
sudo apt-get update -y
# shellcheck disable=SC2046
sudo apt-get install -y $(apps_filter_list "$DOTFILES_PATH/apt/packages.txt")

log_step "locale: ensure en_US.UTF-8"
if command -v locale-gen >/dev/null 2>&1; then
  if locale -a 2>/dev/null | grep -Eqi '^en_US\.utf-?8$'; then
    log_skip "locale en_US.UTF-8 already generated"
  else
    sudo sed -i -E 's/^[#[:space:]]*en_US\.UTF-8 UTF-8$/en_US.UTF-8 UTF-8/' /etc/locale.gen
    sudo locale-gen en_US.UTF-8
    log_done "locale generated: en_US.UTF-8"
  fi
else
  echo "ERROR: locale-gen is unavailable after installing locales." >&2
  exit 1
fi

if [ -d /run/systemd/system ] && command -v systemctl >/dev/null 2>&1; then
  log_step "earlyoom: configure and enable"
  # systemd EnvironmentFile does no shell-style quote stripping — quoted regex
  # args would reach earlyoom with literal quotes, so keep them space-free and
  # bare. The regexes match comm names, truncated to 15 chars.
  sudo tee /etc/default/earlyoom >/dev/null <<'EOF'
EARLYOOM_ARGS="-m 6,3 -r 3600 --avoid ^(init|systemd.*|sshd|tmux.*|zsh|claude|codex|node)$ --prefer ^(chrome|chromium|headless_shell|python[0-9.]*|java)$"
EOF
  sudo systemctl enable earlyoom >/dev/null 2>&1 || true
  sudo systemctl restart earlyoom
  log_done "earlyoom active (SIGTERM at 6% free, SIGKILL at 3%)"
else
  log_skip "earlyoom: systemd not running"
fi

if [ -f /etc/ssl/certs/ca-certificates.crt ]; then
  export SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt
  export NODE_EXTRA_CA_CERTS=/etc/ssl/certs/ca-certificates.crt
fi

log_step "TLS preflight: probe https://formulae.brew.sh"
tls_rc=0
curl -fsS --max-time 15 -o /dev/null https://formulae.brew.sh || tls_rc=$?
if [ "$tls_rc" -eq 0 ]; then
  log_skip "HTTPS certificate trust OK"
elif [ "$tls_rc" -eq 60 ]; then
  "$DOTFILES_PATH/bin/trust-proxy-ca" https://formulae.brew.sh
else
  echo "ERROR: https://formulae.brew.sh unreachable (curl exit $tls_rc) — check network/DNS/proxy." >&2
  exit "$tls_rc"
fi

BREW_BIN="$(command -v brew 2>/dev/null || true)"
if [ -z "$BREW_BIN" ] && [ -n "${HOMEBREW_PREFIX:-}" ] && [ -x "$HOMEBREW_PREFIX/bin/brew" ]; then
  BREW_BIN="$HOMEBREW_PREFIX/bin/brew"
fi
if [ -z "$BREW_BIN" ] && [ -x /home/linuxbrew/.linuxbrew/bin/brew ]; then
  BREW_BIN=/home/linuxbrew/.linuxbrew/bin/brew
fi
if [ -z "$BREW_BIN" ]; then
  log_step "Installing Homebrew on Linux"
  NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
else
  log_skip "Homebrew already installed"
fi
if [ -z "$BREW_BIN" ]; then
  BREW_BIN="$(command -v brew 2>/dev/null || true)"
fi
if [ -z "$BREW_BIN" ] && [ -x /home/linuxbrew/.linuxbrew/bin/brew ]; then
  BREW_BIN=/home/linuxbrew/.linuxbrew/bin/brew
fi
if [ -z "$BREW_BIN" ]; then
  echo "ERROR: Homebrew installation completed but brew was not found." >&2
  exit 1
fi
HOMEBREW_PREFIX="$("$BREW_BIN" --prefix)"
export HOMEBREW_PREFIX
eval "$("$BREW_BIN" shellenv)"
BREW_BIN="$(command -v brew)"
"$BREW_BIN" analytics off

log_done "Phase 0 complete"

# ============================================================================
# Phase 1 — Shell (zsh + oh-my-zsh + powerlevel10k)
# ============================================================================
log_step "Phase 1: zsh, oh-my-zsh, powerlevel10k"

if [ "$(getent passwd "$USER" | cut -d: -f7)" != "$(command -v zsh)" ]; then
  log_step "chsh to zsh"
  sudo chsh -s "$(command -v zsh)" "$USER"
else
  log_skip "default shell already zsh"
fi

# /etc/skel leftovers (.bashrc, .profile, .bash_logout) — the default shell
# is zsh, nothing reads these. Delete only PRISTINE skel copies: a diff against
# /etc/skel guards against ever removing a file someone actually customized.
for f in .bashrc .profile .bash_logout; do
  if [ -f "$HOME/$f" ]; then
    if diff -q "/etc/skel/$f" "$HOME/$f" >/dev/null 2>&1; then
      rm "$HOME/$f"
      log_done "removed skel leftover: ~/$f"
    else
      log_skip "~/$f differs from /etc/skel — keeping"
    fi
  fi
done

# Ubuntu sudo (--enable-admin-flag) recreates ~/.sudo_as_admin_successful on
# every sudo run unless the sudoers admin_flag option is disabled.
if [ -f /etc/sudoers.d/no-admin-flag ]; then
  log_skip "sudo admin_flag already disabled"
elif sudo --version 2>/dev/null | grep -qi 'sudo-rs'; then
  log_skip "sudo-rs has no admin_flag option — nothing to disable"
else
  tmpf="$(mktemp)"
  printf 'Defaults !admin_flag\n' > "$tmpf"
  if sudo visudo -c -q -f "$tmpf"; then
    sudo install -m 440 -o root -g root "$tmpf" /etc/sudoers.d/no-admin-flag
    log_done "sudo: admin_flag disabled"
  else
    log_skip "sudo admin_flag drop-in failed visudo check — not installed"
  fi
  rm -f "$tmpf"
fi
if [ -f "$HOME/.sudo_as_admin_successful" ]; then
  rm "$HOME/.sudo_as_admin_successful"
  log_done "removed ~/.sudo_as_admin_successful"
fi

# show-motd's update-motd.sh recreates ~/.motd_shown and (through the
# landscape-sysinfo motd hook) ~/.landscape on interactive sh/bash logins.
if [ -n "$(dpkg-divert --list /etc/profile.d/update-motd.sh)" ]; then
  log_skip "update-motd.sh already diverted"
elif [ -f /etc/profile.d/update-motd.sh ]; then
  sudo dpkg-divert --quiet --local --rename \
    --divert /etc/profile.d/update-motd.sh.distrib --add /etc/profile.d/update-motd.sh
  log_done "diverted /etc/profile.d/update-motd.sh"
fi
for f in .motd_shown .landscape; do
  if [ -e "$HOME/$f" ]; then
    rm -rf "${HOME:?}/$f"
    log_done "removed ~/$f"
  fi
done

create_link "$DOTFILES_PATH/zsh/.zshenv" "$HOME/.zshenv"
create_link "$DOTFILES_PATH/zsh/.zshenv" "$XDG_CONFIG_HOME/zsh/.zshenv"
create_link "$DOTFILES_PATH/zsh/.zshrc"  "$XDG_CONFIG_HOME/zsh/.zshrc"
create_link "$DOTFILES_PATH/zsh/.aliases" "$XDG_CONFIG_HOME/zsh/.aliases"
if [ -L "$XDG_CONFIG_HOME/zsh/zfunc" ] && [ ! -e "$XDG_CONFIG_HOME/zsh/zfunc" ]; then
  rm "$XDG_CONFIG_HOME/zsh/zfunc"
  log_done "removed dangling zfunc symlink"
fi

if [ ! -d "$XDG_CONFIG_HOME/zsh/oh-my-zsh" ]; then
  log_step "Installing oh-my-zsh"
  # CHSH=no: chsh is already handled above, and without it the installer
  # blocks on an interactive [Y/n] prompt when $SHELL isn't zsh yet
  # (i.e. every non-interactive first run on a fresh machine).
  ZDOTDIR="$XDG_CONFIG_HOME/zsh" ZSH="$XDG_CONFIG_HOME/zsh/oh-my-zsh" RUNZSH=no KEEP_ZSHRC=yes CHSH=no \
    sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)"
else
  update_repo "$XDG_CONFIG_HOME/zsh/oh-my-zsh"
fi

P10K_DIR="$XDG_CONFIG_HOME/zsh/oh-my-zsh/custom/themes/powerlevel10k"
if [ ! -d "$P10K_DIR" ]; then
  git clone --depth=1 https://github.com/joresserwe/powerlevel10k.git "$P10K_DIR"
else
  update_repo "$P10K_DIR"
fi
create_link "$DOTFILES_PATH/zsh/.p10k.zsh" "$XDG_CONFIG_HOME/zsh/.p10k.zsh"

ZSH_AUTOSUG_DIR="$XDG_CONFIG_HOME/zsh/oh-my-zsh/custom/plugins/zsh-autosuggestions"
if [ ! -d "$ZSH_AUTOSUG_DIR" ]; then
  git clone --depth=1 https://github.com/zsh-users/zsh-autosuggestions "$ZSH_AUTOSUG_DIR"
else
  update_repo "$ZSH_AUTOSUG_DIR"
fi

log_done "Phase 1 complete"

# ============================================================================
# Phase 2 — Core CLI (brew bundle + tool configs)
# ============================================================================
log_step "Phase 2: brew bundle (Linux subset) + tool configs"

# Homebrew >=6 refuses to install formulae from untrusted third-party taps
# (needed for arl/arl/gitmux). `|| true`: older brew has no `trust` command.
brew trust arl/arl 2>/dev/null || true

brew bundle install --verbose --file "$DOTFILES_PATH/brew/Brewfile"

# `|| true`: cleanup (without --force) exits nonzero whenever removal
# candidates exist — fatal under set -e
brew bundle cleanup --file "$DOTFILES_PATH/brew/Brewfile" </dev/null || true
apps_logins

create_link "$DOTFILES_PATH/git/config" "$XDG_CONFIG_HOME/git/config"
create_link "$DOTFILES_PATH/git/ignore" "$XDG_CONFIG_HOME/git/ignore"
git -C "$DOTFILES_PATH" config --local core.hooksPath git/hooks

# WSL: make this clone pushable. The shared git/config routes github.com
# credentials to `gh auth git-credential`, which needs a per-machine login;
# without one, fall through to Windows' Git Credential Manager via a
# repo-local override (helper reset + GCM). Symlinked into ~/.local/bin
# because a credential helper path can't contain spaces ("Program Files").
# Machine state — the override lives in .git/config, never in the synced
# git/config.
GCM_WIN=''
for gcm in '/mnt/c/Program Files/Git/'{ucrt64,mingw64}'/bin/git-credential-manager.exe'; do
  if [ -x "$gcm" ]; then GCM_WIN=$gcm; break; fi
done
if gh auth token --hostname github.com >/dev/null 2>&1; then
  git -C "$DOTFILES_PATH" config --local --unset-all "credential.https://github.com.helper" 2>/dev/null || true
  log_done "git: dotfiles clone credentials -> gh"
elif [[ -n "${WSL_DISTRO_NAME:-}" ]] && [ -n "$GCM_WIN" ]; then
  ensure_dir "$HOME/.local/bin"
  ln -sfn "$GCM_WIN" "$HOME/.local/bin/git-credential-manager.exe"
  git -C "$DOTFILES_PATH" config --local --replace-all "credential.https://github.com.helper" ""
  git -C "$DOTFILES_PATH" config --local --add "credential.https://github.com.helper" "$HOME/.local/bin/git-credential-manager.exe"
  log_done "git: dotfiles clone credential fallback -> Windows GCM"
else
  log_skip "git credential bridge: not WSL or GCM missing"
fi
create_link "$DOTFILES_PATH/npm/npmrc"  "$XDG_CONFIG_HOME/npm/npmrc"
create_link "$DOTFILES_PATH/npm/npmrc"  "$HOMEBREW_PREFIX/etc/npmrc"
create_link "$DOTFILES_PATH/pnpm/config.yaml" "$XDG_CONFIG_HOME/pnpm/config.yaml"
create_link "$DOTFILES_PATH/playwright/cli.config.json" "$XDG_CONFIG_HOME/playwright/cli.config.json"
if [ -L "$HOME/.playwright/cli.config.json" ]; then
  rm -f "$HOME/.playwright/cli.config.json"
  rmdir "$HOME/.playwright" 2>/dev/null || true
fi

create_link "$DOTFILES_PATH/vim/vimrc" "$XDG_CONFIG_HOME/vim/vimrc"

create_link "$DOTFILES_PATH/tmux/tmux.conf"         "$XDG_CONFIG_HOME/tmux/tmux.conf"
create_link "$DOTFILES_PATH/tmux/tmux.mapping.conf" "$XDG_CONFIG_HOME/tmux/tmux.mapping.conf"
create_link "$DOTFILES_PATH/tmux/gitmux.conf"       "$XDG_CONFIG_HOME/tmux/gitmux.conf"
create_link "$DOTFILES_PATH/tmux/smart-split.sh"    "$XDG_CONFIG_HOME/tmux/smart-split.sh"
create_link "$DOTFILES_PATH/tmux/pane-dim.sh"       "$XDG_CONFIG_HOME/tmux/pane-dim.sh"
create_link "$DOTFILES_PATH/tmux/sync-cell-size.sh" "$XDG_CONFIG_HOME/tmux/sync-cell-size.sh"

TPM_PREFIX="$(brew --prefix tpm 2>/dev/null || true)"
TPM_INSTALL="${TPM_PREFIX:+$TPM_PREFIX/share/tpm/bin/install_plugins}"
if [ -n "$TPM_INSTALL" ] && [ -x "$TPM_INSTALL" ]; then
  log_step "tmux: installing tpm plugins"
  "$TPM_INSTALL" >/dev/null 2>&1 || true
  log_done "tmux plugins"
else
  log_skip "tpm not installed yet"
fi

# tmux-fingers' own install wizard is interactive and fetches through the
# GitHub API, which is rate-limited to failure from this network's shared NAT
FINGERS_BIN="$XDG_CONFIG_HOME/tmux/plugins/tmux-fingers/bin/tmux-fingers"
if [ -d "$XDG_CONFIG_HOME/tmux/plugins/tmux-fingers" ] && [ ! -x "$FINGERS_BIN" ]; then
  fingers_ver="$(curl -sI https://github.com/Morantron/tmux-fingers/releases/latest | grep -i '^location' | grep -oE 'tag/[^[:space:]]+' | cut -d/ -f2 | tr -d '\r')"
  if [ -n "$fingers_ver" ]; then
    mkdir -p "${FINGERS_BIN%/*}"
    curl -sL -o "$FINGERS_BIN" "https://github.com/Morantron/tmux-fingers/releases/download/${fingers_ver}/tmux-fingers-${fingers_ver#v}-linux-x86_64" \
      && chmod +x "$FINGERS_BIN" \
      && log_done "tmux-fingers binary ${fingers_ver}"
  else
    log_skip "tmux-fingers binary: could not resolve latest release"
  fi
fi

create_link "$DOTFILES_PATH/atuin/config.toml" "$XDG_CONFIG_HOME/atuin/config.toml"
create_link "$DOTFILES_PATH/atuin/themes/catppuccin-mocha-mauve.toml" "$XDG_CONFIG_HOME/atuin/themes/catppuccin-mocha-mauve.toml"

create_link "$DOTFILES_PATH/mise/config.toml" "$XDG_CONFIG_HOME/mise/config.toml"

create_link "$DOTFILES_PATH/wget/wgetrc" "$XDG_CONFIG_HOME/wget/wgetrc"

create_link "$DOTFILES_PATH/wsl/environment.d/xdg.conf" "$XDG_CONFIG_HOME/environment.d/xdg.conf"

# brew imagemagick has no font map; needed for SVG <text> rendering
create_link "$DOTFILES_PATH/imagemagick/type.xml" "$XDG_CONFIG_HOME/ImageMagick/type.xml"

create_link "$DOTFILES_PATH/yazi/yazi.toml"   "$XDG_CONFIG_HOME/yazi/yazi.toml"
create_link "$DOTFILES_PATH/yazi/theme.toml"  "$XDG_CONFIG_HOME/yazi/theme.toml"
create_link "$DOTFILES_PATH/yazi/keymap.toml" "$XDG_CONFIG_HOME/yazi/keymap.toml"
create_link "$DOTFILES_PATH/yazi/init.lua"    "$XDG_CONFIG_HOME/yazi/init.lua"
create_link "$DOTFILES_PATH/yazi/plugins/svg-code.yazi/main.lua" "$XDG_CONFIG_HOME/yazi/plugins/svg-code.yazi/main.lua"
create_link "$DOTFILES_PATH/yazi/plugins/gdu-size.yazi/main.lua" "$XDG_CONFIG_HOME/yazi/plugins/gdu-size.yazi/main.lua"
create_link "$DOTFILES_PATH/yazi/plugins/win-paste.yazi/main.lua" "$XDG_CONFIG_HOME/yazi/plugins/win-paste.yazi/main.lua"
create_link "$DOTFILES_PATH/yazi/plugins/win-paste.yazi/paste.ps1" "$XDG_CONFIG_HOME/yazi/plugins/win-paste.yazi/paste.ps1"
create_link "$DOTFILES_PATH/yazi/plugins/win-copy.yazi/main.lua" "$XDG_CONFIG_HOME/yazi/plugins/win-copy.yazi/main.lua"
create_link "$DOTFILES_PATH/yazi/plugins/win-copy.yazi/copy.ps1" "$XDG_CONFIG_HOME/yazi/plugins/win-copy.yazi/copy.ps1"
create_link "$DOTFILES_PATH/yazi/plugins/win-trash.yazi/main.lua" "$XDG_CONFIG_HOME/yazi/plugins/win-trash.yazi/main.lua"
create_link "$DOTFILES_PATH/yazi/plugins/win-trash.yazi/recycle.ps1" "$XDG_CONFIG_HOME/yazi/plugins/win-trash.yazi/recycle.ps1"

ensure_dir "$HOME/.local/bin"
create_link "$DOTFILES_PATH/bin/term-spawn" "$HOME/.local/bin/term-spawn"
create_link "$DOTFILES_PATH/bin/diskhogs" "$HOME/.local/bin/diskhogs"
create_link "$DOTFILES_PATH/bin/memhogs" "$HOME/.local/bin/memhogs"
create_link "$DOTFILES_PATH/bin/update" "$HOME/.local/bin/update"
create_link "$DOTFILES_PATH/bin/duckdb" "$HOME/.local/bin/duckdb"
create_link "$DOTFILES_PATH/bin/jshell" "$HOME/.local/bin/jshell"
create_link "$DOTFILES_PATH/bin/playwright-cli" "$HOME/.local/bin/playwright-cli"
if app_enabled bitwarden; then
  create_link "$DOTFILES_PATH/bin/bwc" "$HOME/.local/bin/bwc"
  create_link "$DOTFILES_PATH/bin/bwg" "$HOME/.local/bin/bwg"
fi
create_link "$DOTFILES_PATH/bin/trust-proxy-ca" "$HOME/.local/bin/trust-proxy-ca"
create_link "$DOTFILES_PATH/bin/tmux-rebuild-patched" "$HOME/.local/bin/tmux-rebuild-patched"
create_link "$DOTFILES_PATH/bin/agent-mail" "$HOME/.local/bin/agent-mail"
create_link "$DOTFILES_PATH/bin/term-mcp" "$HOME/.local/bin/term-mcp"
create_link "$DOTFILES_PATH/bin/hangul-pty" "$HOME/.local/bin/hangul-pty"
if app_enabled codex; then
  create_link "$DOTFILES_PATH/bin/codex-task" "$HOME/.local/bin/codex-task"
fi

# SwiftPM bundle CodexBar_CodexBarCore.bundle must stay adjacent to CodexBarCLI.
if app_enabled ai-bar; then
  CODEXBAR_DIR="$XDG_DATA_HOME/codexbar"
  if [ ! -x "$CODEXBAR_DIR/CodexBarCLI" ]; then
    case "$(uname -m)" in
      x86_64) codexbar_arch="linux-x86_64" ;;
      aarch64|arm64) codexbar_arch="linux-aarch64" ;;
      *) codexbar_arch="" ;;
    esac
    codexbar_url="$(curl -fsSLo /dev/null -w '%{url_effective}' https://github.com/steipete/CodexBar/releases/latest || true)"
    codexbar_tag="${codexbar_url##*/}"
    if [ -n "$codexbar_arch" ] && [[ "$codexbar_tag" == v* ]]; then
      codexbar_tmp="$(mktemp -d)"
      if curl -fsSL -o "$codexbar_tmp/codexbar.tar.gz" \
          "https://github.com/steipete/CodexBar/releases/download/${codexbar_tag}/CodexBarCLI-${codexbar_tag}-${codexbar_arch}.tar.gz" \
        && mkdir -p "$CODEXBAR_DIR" \
        && tar -xzf "$codexbar_tmp/codexbar.tar.gz" -C "$CODEXBAR_DIR" \
        && chmod +x "$CODEXBAR_DIR/CodexBarCLI"; then
        log_done "CodexBarCLI ${codexbar_tag}"
      else
        log_manual "CodexBarCLI: download failed"
      fi
      rm -rf "$codexbar_tmp"
    else
      log_skip "CodexBarCLI: unsupported arch or release tag lookup failed"
    fi
  fi
  if [ -x "$CODEXBAR_DIR/CodexBarCLI" ]; then
    create_link "$CODEXBAR_DIR/CodexBarCLI" "$HOME/.local/bin/codexbar"
  fi
else
  log_skip "ai-bar: optional app is off"
fi

# xdg-open and Kiro image clipboard bridge (WSL-only). WSLg is disabled on
# this machine, so Kiro reads image/png from a dedicated headless X11 display.
if [[ -n "${WSL_DISTRO_NAME:-}" ]]; then
  ensure_dir "$HOME/.local/bin"
  ln -sfn "$DOTFILES_PATH/wsl/xdg-open" "$HOME/.local/bin/xdg-open"
  create_link "$DOTFILES_PATH/wsl/win-to-wsl-path" "$HOME/.local/bin/win-to-wsl-path"
  create_link "$DOTFILES_PATH/wsl/playwright-win.sh" "$HOME/.local/bin/playwright-win"
  rm -f "$HOME/.local/bin/kiro-image-paste"
  create_link "$DOTFILES_PATH/bin/winps" "$HOME/.local/bin/winps"
  log_done "WSL helpers: xdg-open + win-to-wsl-path + playwright-win + winps"

  if app_enabled kiro || app_enabled antigravity; then
    create_link "$DOTFILES_PATH/bin/wsl-clipboard-paste" "$HOME/.local/bin/wsl-clipboard-paste"
  fi

  if [ -d /run/systemd/system ]; then
    ensure_dir "$XDG_CONFIG_HOME/systemd/user" "$XDG_CONFIG_HOME/user-tmpfiles.d"
    create_link "$DOTFILES_PATH/wsl/user-tmpfiles.d/playwright.conf" \
      "$XDG_CONFIG_HOME/user-tmpfiles.d/playwright.conf"
    systemctl --user daemon-reload || true
    systemctl --user enable --now systemd-tmpfiles-clean.timer >/dev/null 2>&1 || true
    if app_enabled kiro || app_enabled antigravity; then
      create_link "$DOTFILES_PATH/wsl/kiro-clipboard-xvfb.service" \
        "$XDG_CONFIG_HOME/systemd/user/kiro-clipboard-xvfb.service"
      systemctl --user daemon-reload || true
      systemctl --user enable kiro-clipboard-xvfb.service >/dev/null 2>&1 || true
      if systemctl --user restart kiro-clipboard-xvfb.service >/dev/null 2>&1; then
        log_done "Kiro image clipboard: authenticated headless X11 enabled on :99"
      else
        echo "ERROR: Kiro image clipboard service failed to restart." >&2
        exit 1
      fi
    else
      log_skip "Kiro image clipboard: kiro and antigravity are off"
    fi
  else
    log_skip "Kiro image clipboard: systemd not running"
  fi

  if app_enabled guard; then
    if sh "$DOTFILES_PATH/guard/winos/setup.sh" install; then
      ensure_dir "$XDG_STATE_HOME/guard"
      create_link "$DOTFILES_PATH/guard/winos/guard" "$HOME/.local/bin/guard"
      create_link "$DOTFILES_PATH/guard/winos/dotfiles-guard.service" \
        "$XDG_CONFIG_HOME/systemd/user/dotfiles-guard.service"
      if [[ ! -f "$XDG_STATE_HOME/guard/canary.json" ]]; then
        "$HOME/.local/bin/guard" --wsl init || log_manual "guard (WSL): first setup failed; run guard --wsl init"
      fi
      systemctl --user daemon-reload || true
      systemctl --user enable dotfiles-guard.service >/dev/null 2>&1 || true
      if systemctl --user restart dotfiles-guard.service; then
        log_done "guard (WSL): connection tracer, DNS capture, nftables block list and analyzer running"
      else
        log_manual "guard (WSL): analyzer did not start; see systemctl --user status dotfiles-guard.service"
      fi
    else
      log_manual "guard (WSL): capture services not installed; run sh \"$DOTFILES_PATH/guard/winos/setup.sh\" install"
    fi
  fi
else
  log_skip "WSL helpers: not running under WSL"
fi

# win32yank (WSL-only): clipboard tool for WSL. Preferred over clip.exe
# because it handles CRLF correctly and supports paste. Installed into
# ~/.local/bin (already on PATH via .zshenv). Pinned version for reproducibility.
if [[ -n "${WSL_DISTRO_NAME:-}" ]]; then
  WIN32YANK_BIN="$HOME/.local/bin/win32yank.exe"
  WIN32YANK_VERSION="v0.1.1"
  # The binary has no --version; a stamp file makes a pin bump reinstall on
  # the next re-run instead of being skipped forever.
  WIN32YANK_STAMP="$HOME/.local/bin/.win32yank.version"
  if [ ! -x "$WIN32YANK_BIN" ] || [ "$(cat "$WIN32YANK_STAMP" 2>/dev/null)" != "$WIN32YANK_VERSION" ]; then
    log_step "Installing win32yank ${WIN32YANK_VERSION}"
    ensure_dir "$HOME/.local/bin"
    tmp_zip="$(mktemp --suffix=.zip)"
    curl -fsSL -o "$tmp_zip" \
      "https://github.com/equalsraf/win32yank/releases/download/${WIN32YANK_VERSION}/win32yank-x64.zip"
    unzip -p "$tmp_zip" win32yank.exe > "$WIN32YANK_BIN"
    chmod +x "$WIN32YANK_BIN"
    rm -f "$tmp_zip"
    printf '%s' "$WIN32YANK_VERSION" > "$WIN32YANK_STAMP"
    log_done "win32yank installed: $WIN32YANK_BIN"
  else
    log_skip "win32yank already installed (${WIN32YANK_VERSION})"
  fi

  ensure_dir "$HOME/.local/bin"
  for win_bin in \
    /mnt/c/Windows/System32/clip.exe \
    /mnt/c/Windows/explorer.exe \
    /mnt/c/Windows/System32/schtasks.exe \
    /mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe \
    /mnt/c/Windows/System32/cmd.exe; do
    if [ -f "$win_bin" ]; then
      create_link "$win_bin" "$HOME/.local/bin/${win_bin##*/}"
    fi
  done
else
  log_skip "win32yank: not running under WSL"
fi

# Must run after wsl-clipboard-paste and win32yank.exe exist: tmux.conf and
# tmux.mapping.conf gate their bindings on both binaries via if-shell.
TMUX_BIN="$HOME/.local/bin/tmux"
[ -x "$TMUX_BIN" ] || TMUX_BIN="$(command -v tmux 2>/dev/null || true)"
if [ -n "$TMUX_BIN" ] && "$TMUX_BIN" list-sessions >/dev/null 2>&1; then
  "$TMUX_BIN" source-file "$XDG_CONFIG_HOME/tmux/tmux.conf"
  log_done "tmux: reloaded running server config"
fi

if [[ -n "${WSL_DISTRO_NAME:-}" ]]; then
  documents_dir="$(xdg-user-dir DOCUMENTS 2>/dev/null || true)"
  if [[ -z "$documents_dir" || "$documents_dir" == "$HOME" ]]; then
    documents_dir="$HOME/Documents"
    command -v xdg-user-dirs-update >/dev/null 2>&1 \
      && xdg-user-dirs-update --set DOCUMENTS "$documents_dir"
  fi
  mkdir -p "$documents_dir"
  log_done "XDG_DOCUMENTS_DIR: $documents_dir"
fi

# ~/Drives (WSL-only): symlink every Windows drive — local AND mapped network
# drives — under one directory. WSL automount covers only fixed local drives;
# link-drives.sh also drvfs-mounts anything else Windows reports (needs the
# NOPASSWD sudo this user already has). After mapping a NEW network drive in
# Windows, run ~/Drives/refresh.sh to pick it up — no reinstall needed.
if [[ -n "${WSL_DISTRO_NAME:-}" ]]; then
  if bash "$DOTFILES_PATH/wsl/link-drives.sh"; then
    log_done "drive links refreshed under ~/Drives"
  else
    log_skip "drive links: link-drives.sh failed (non-fatal)"
  fi
else
  log_skip "drive links: not running under WSL"
fi

# Windows-side packages (winget) and registry tweaks.
# Package list: winget/packages.txt, registry: winget/registry.ps1
if [[ -n "${WSL_DISTRO_NAME:-}" ]] && command -v winget.exe >/dev/null 2>&1; then
  # HARD REQUIREMENT: elevated interop. Windows interop processes inherit the
  # token of the terminal that launched this WSL session; without elevation,
  # Register-ScheduledTask -RunLevel Highest (glazewm/winkey/tacky autostart),
  # the HKLM Scancode Map in registry.ps1, and machine-scope winget installs
  # all fail SILENTLY behind the >/dev/null redirects below and the log
  # claims success. Fail loudly up front instead.
  if ! powershell.exe -NoProfile -Command \
      '([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)' \
      2>/dev/null | tr -d '\r' | grep -qi '^true$'; then
    echo "ERROR: Windows-side setup needs an ELEVATED terminal." >&2
    echo "  Open Windows Terminal as Administrator, start this WSL" >&2
    echo "  distro from it, and re-run install.linux.sh." >&2
    exit 1
  fi

  # powershell.exe exits 0 even when Register-ScheduledTask is rejected (an
  # out-of-range -RepetitionDuration fails with 0x80041318 and prints nothing to
  # stdout), so the 'REGISTERED' marker under $ErrorActionPreference='Stop' is
  # the only reliable success signal.
  register_task() {
    local name="$1" body="$2" out line
    REGISTER_TASK_ERROR=""
    out="$(powershell.exe -NoProfile -Command "
      try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}
      \$ErrorActionPreference = 'Stop'
      $body
      if (-not (Get-ScheduledTask -TaskName '$name' -ErrorAction SilentlyContinue)) { throw 'task absent after Register-ScheduledTask' }
      'REGISTERED'
    " 2>&1 || true)"
    out="${out//$'\r'/}"
    [[ "$out" == *REGISTERED* ]] && return 0
    while IFS= read -r line; do
      [[ -z "${line//[[:space:]]/}" ]] && continue
      REGISTER_TASK_ERROR="$line"
      break
    done <<<"$out"
    REGISTER_TASK_ERROR="${REGISTER_TASK_ERROR:-no error output}"
    return 1
  }

  log_step "winget: install packages from winget/packages.txt"
  while IFS= read -r line; do
    [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue
    # Parse "<id> [source] [installer-type]". Source defaults to winget.
    read -r pkg src installer_type <<<"$line"
    src="${src:-winget}"
    # Match installed packages by scanning full list: `winget list --id <id>`
    # doesn't reliably match msstore-style IDs (e.g. 9PFXXSHC64H3).
    # </dev/null on every winget.exe call: interop lets it drain our stdin,
    # which is packages.txt — without it the loop dies after the first entry.
    # tr -d '\0': winget emits UTF-16-ish output over interop; NULs break grep.
    # Captured, not piped: under pipefail, grep -q's early exit SIGPIPEs
    # winget.exe (141) and a match reads as "not installed".
    winget_installed="$(winget.exe list --accept-source-agreements </dev/null 2>/dev/null | tr -d '\0' || true)"
    if winget_has_package "$pkg" <<<"$winget_installed"; then
      log_skip "winget: $pkg"
    else
      log_step "winget: installing $pkg (source: $src${installer_type:+, type: $installer_type})"
      winget_install_args=(--id "$pkg" --source "$src" --accept-package-agreements --accept-source-agreements)
      case "$pkg" in Perplexity.Comet|Google.Chrome) winget_install_args+=(--exact) ;; esac
      [[ -n "${installer_type:-}" ]] && winget_install_args+=(--installer-type "$installer_type")
      # Non-fatal: winget exits nonzero for "already installed, no upgrade".
      if winget.exe install "${winget_install_args[@]}" </dev/null; then
        log_done "winget: $pkg"
        if [[ "$pkg" == "Bitwarden.Bitwarden" ]]; then
          add_manual "Bitwarden: in Settings enable Unlock with Windows Hello, Allow browser integration (+ Require verification), short vault timeout, and clipboard clear; then enable Unlock with biometrics in the browser extension"
        fi
      else
        winget_status=$?
        case "$pkg" in
          Perplexity.Comet|Google.Chrome)
            log_manual "winget: $pkg (exit $winget_status) — check installation and retry with winget install --id $pkg --exact --source winget" ;;
          *) log_skip "winget: $pkg (exit $winget_status — already installed or no applicable version)" ;;
        esac
      fi
    fi
  done < <(apps_filter_list "$DOTFILES_PATH/winget/packages.txt")

  win_localappdata_raw="$(cmd.exe /c 'echo %LOCALAPPDATA%' 2>/dev/null | tr -d '\r')"
  if [[ -n "$win_localappdata_raw" ]]; then
    win_localappdata_wsl="$(wslpath "$win_localappdata_raw")"
    gdu_win=("$win_localappdata_wsl"/Microsoft/WinGet/Packages/dundee.gdu_*/gdu_windows_amd64.exe)
    if [[ -f "${gdu_win[0]}" ]]; then
      create_link "${gdu_win[0]}" "$HOME/.local/bin/gdu.exe"
    else
      log_skip "gdu.exe: dundee.gdu not found under WinGet/Packages"
    fi
    btm_win=("$win_localappdata_wsl"/Microsoft/WinGet/Packages/Clement.Bottom_*/btm.exe)
    if [[ -f "${btm_win[0]}" ]]; then
      create_link "${btm_win[0]}" "$HOME/.local/bin/btm.exe"
    elif [[ -f "$win_localappdata_wsl/Microsoft/WinGet/Links/btm.exe" ]]; then
      create_link "$win_localappdata_wsl/Microsoft/WinGet/Links/btm.exe" "$HOME/.local/bin/btm.exe"
    elif [[ -f "/mnt/c/Program Files/bottom/btm.exe" ]]; then
      create_link "/mnt/c/Program Files/bottom/btm.exe" "$HOME/.local/bin/btm.exe"
    else
      log_skip "btm.exe: Clement.Bottom not found under WinGet/Packages"
    fi
  fi

  win_npm=""
  for cand in \
    "$(command -v npm.cmd 2>/dev/null || true)" \
    "/mnt/c/Program Files/nodejs/npm.cmd" \
    "/mnt/c/nvm4w/nodejs/npm.cmd" \
    /mnt/c/Users/*/scoop/apps/nodejs-lts/current/npm.cmd \
    /mnt/c/Users/*/scoop/apps/nodejs/current/npm.cmd; do
    if [[ -n "$cand" && -x "$cand" ]]; then
      win_npm="$cand"
      break
    fi
  done
  if [[ -n "$win_npm" ]]; then
    win_npm="$(wslpath -w "$win_npm")"
    if (cd /mnt/c/Windows && cmd.exe /d /c "$win_npm" list -g @playwright/cli --depth=0 </dev/null >/dev/null 2>&1); then
      log_skip "win-npm: @playwright/cli"
    else
      log_step "win-npm: installing @playwright/cli"
      if (cd /mnt/c/Windows && cmd.exe /d /c "$win_npm" install -g @playwright/cli </dev/null); then
        log_done "win-npm: @playwright/cli"
      else
        log_manual "win-npm: install @playwright/cli manually on Windows (npm install -g @playwright/cli)"
      fi
    fi
  else
    log_skip "win-npm: npm.cmd not found — skipping @playwright/cli"
  fi

  log_step "ShareX: Start Menu capture shortcuts"
  powershell.exe -NoProfile -ExecutionPolicy Bypass \
    -File "$(wslpath -w "$DOTFILES_PATH/winget/sharex-shortcuts.ps1")" >/dev/null 2>&1 || true
  log_done "ShareX: Start Menu capture shortcuts"

  log_step "Flow Launcher: curated settings"
  powershell.exe -NoProfile -ExecutionPolicy Bypass \
    -File "$(wslpath -w "$DOTFILES_PATH/winget/flow-settings.ps1")" >/dev/null 2>&1 || true
  log_done "Flow Launcher: curated settings"

  # systemd-detect-virt classifies WSL as a container, so the stock fstrim
  # units' ConditionVirtualization=!container blocks every trim run unless
  # both units are overridden.
  if [ -d /run/systemd/system ]; then
    sudo mkdir -p /etc/systemd/system/fstrim.service.d /etc/systemd/system/fstrim.timer.d
    printf '[Unit]\nConditionVirtualization=\n\n[Service]\nExecStart=\nExecStart=/sbin/fstrim --verbose /\n' \
      | sudo tee /etc/systemd/system/fstrim.service.d/wsl.conf >/dev/null
    printf '[Unit]\nConditionVirtualization=\n\n[Timer]\nOnCalendar=\nOnCalendar=daily\n' \
      | sudo tee /etc/systemd/system/fstrim.timer.d/wsl.conf >/dev/null
    sudo systemctl daemon-reload
    sudo systemctl enable --now fstrim.timer >/dev/null 2>&1 || true
    log_done "fstrim: WSL override (container condition, / target) + daily timer"
  else
    log_manual "fstrim: systemd not running (set systemd=true in /etc/wsl.conf)"
  fi

  # --- Windows-local dotfiles mirror ----------------------------------------
  # Every Windows-side consumer reads from %USERPROFILE%\.dotfiles (exposed
  # as the DOTFILES_WIN user env var) instead of the \\wsl.localhost UNC. At
  # logon the WSL VM is not up, so UNC-based task actions / config paths are
  # dead on cold boot (observed 2026-07-15: glazewm crashed 0xc0000409,
  # zebar never started, tacky-borders ran configless). The mirror makes
  # logon self-contained; it is refreshed here and by winget/sync-windows.ps1
  # (first step of the Hyper+C reload chain). DOTFILES_UNC stays exported —
  # but only as the sync SOURCE, never dereferenced at logon.
  win_userprofile_raw="$(cmd.exe /c 'echo %USERPROFILE%' 2>/dev/null | tr -d '\r')"
  if [[ -n "$win_userprofile_raw" ]]; then
    win_userprofile_wsl="$(wslpath "$win_userprofile_raw")"
    dotfiles_win_wsl="$win_userprofile_wsl/.dotfiles"
    dotfiles_win="${win_userprofile_raw}\\.dotfiles"
    mkdir -p "$dotfiles_win_wsl"
    printf '%s' "$dotfiles_win_wsl" > "$XDG_STATE_HOME/dotfiles/mirror-path"
    if [[ ! -f "$XDG_STATE_HOME/dotfiles/wslconfig.local" ]]; then
      cp "$DOTFILES_PATH/wsl/wslconfig.local.example" "$XDG_STATE_HOME/dotfiles/wslconfig.local"
      log_done "wslconfig.local seeded (uncomment memory/swap to size this machine)"
    else
      log_skip "wslconfig.local exists"
    fi
    bash "$DOTFILES_PATH/wsl/sync-mirror.sh" \
      || log_skip "mirror sync reported errors (locked files?) — non-fatal"
    cmd.exe /c setx DOTFILES_WIN "$dotfiles_win" >/dev/null 2>&1
    log_done "DOTFILES_WIN -> $dotfiles_win (mirror refreshed)"

    if powershell.exe -NoProfile -ExecutionPolicy Bypass -File "${dotfiles_win}\\winget\\install-nvim-menu.ps1"; then
      log_done "Explorer: NVIM edit command"
    else
      log_manual "Explorer: NVIM edit command setup failed"
    fi

    if [ -d /run/systemd/system ]; then
      ensure_dir "$XDG_CONFIG_HOME/systemd/user"
      create_link "$DOTFILES_PATH/wsl/dotfiles-mirror-watch.service" \
        "$XDG_CONFIG_HOME/systemd/user/dotfiles-mirror-watch.service"
      systemctl --user daemon-reload || true
      systemctl --user enable dotfiles-mirror-watch.service >/dev/null 2>&1 || true
      systemctl --user restart dotfiles-mirror-watch.service || true
      log_done "mirror watcher: dotfiles-mirror-watch.service enabled"
    else
      log_manual "mirror watcher: systemd not running (set systemd=true in /etc/wsl.conf)"
    fi

    if app_enabled market && [[ -f "$XDG_CONFIG_HOME/market-gauge/key" ]]; then
      bash "$DOTFILES_PATH/market-gauge/unlock.sh" </dev/null \
        || log_manual "market gauge: update failed (retry with $DOTFILES_PATH/market-gauge/unlock.sh)"
    fi

    ensure_dir "$HOME/.local/bin"
    create_link "$DOTFILES_PATH/wt/tmux-main" "$HOME/.local/bin/tmux-main"
    create_link "$DOTFILES_PATH/wt/yazi-target" "$HOME/.local/bin/yazi-target"
    create_link "$DOTFILES_PATH/wt/memo-target" "$HOME/.local/bin/memo-target"
    create_link "$DOTFILES_PATH/wt/memo-run" "$HOME/.local/bin/memo-run"

    symbols_font="$DOTFILES_PATH/fonts/DotfilesSymbols.ttf"
    symbols_font_target="$win_userprofile_wsl/AppData/Local/Microsoft/Windows/Fonts/DotfilesSymbols.ttf"
    mkdir -p "${symbols_font_target%/*}"
    if { cmp -s "$symbols_font" "$symbols_font_target" || cp "$symbols_font" "$symbols_font_target"; } \
      && reg.exe add 'HKCU\Software\Microsoft\Windows NT\CurrentVersion\Fonts' /v 'Dotfiles Symbols (TrueType)' \
        /t REG_SZ /d "$(wslpath -w "$symbols_font_target")" /f >/dev/null 2>&1 </dev/null; then
      log_done "font: Dotfiles Symbols"
    else
      log_manual "font: Dotfiles Symbols not installed — close Windows Terminal and re-run this script"
    fi

    wt_settings=""
    for cand in \
      "$win_userprofile_wsl/AppData/Local/Packages/Microsoft.WindowsTerminal_8wekyb3d8bbwe/LocalState/settings.json" \
      "$win_userprofile_wsl/AppData/Local/Packages/Microsoft.WindowsTerminalPreview_8wekyb3d8bbwe/LocalState/settings.json" \
      "$win_userprofile_wsl/AppData/Local/Microsoft/Windows Terminal/settings.json"; do
      [[ -f "$cand" ]] && { wt_settings="$cand"; break; }
    done
    if [[ -n "$wt_settings" ]]; then
      python3 "$DOTFILES_PATH/wt/apply-settings.py" "$wt_settings" "$DOTFILES_PATH/wt/tmux-profile.json"
      log_done "Windows Terminal: tmux profile and scheme applied"
      if [[ "$DOTFILES_PROFILE" == "light" ]]; then
        python3 "$DOTFILES_PATH/wt/apply-settings.py" "$wt_settings" "$DOTFILES_PATH/wt/light-globals.json"
        log_done "Windows Terminal: light-profile globals applied"
      fi
    else
      log_skip "Windows Terminal: settings.json not found"
    fi

    if register_task 'wsl-terminal' "
      \$act = New-ScheduledTaskAction -Execute \"\$env:LOCALAPPDATA\\Microsoft\\WindowsApps\\wt.exe\" -Argument '-f -p Terminal'
      \$set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances Parallel -ExecutionTimeLimit (New-TimeSpan -Minutes 1) -Priority 4
      \$prn = New-ScheduledTaskPrincipal -UserId \$env:USERNAME -LogonType Interactive -RunLevel Highest
      Register-ScheduledTask -TaskName 'wsl-terminal' -Action \$act -Settings \$set -Principal \$prn -Force | Out-Null
    "; then
      log_done "Scheduled Task 'wsl-terminal' registered (on demand, Highest -> wt.exe -f -p Terminal)"
    else
      log_manual "Scheduled Task 'wsl-terminal' NOT registered: $REGISTER_TASK_ERROR"
    fi

    powershell.exe -NoProfile -ExecutionPolicy Bypass \
      -File "$(wslpath -w "$DOTFILES_PATH/winget/wsl-terminal-shortcut.ps1")" >/dev/null 2>&1 || true
    log_done "Start Menu: WSL-Terminal (launcher-indexable -> task wsl-terminal -> elevated wt -f -p Terminal)"

    powershell.exe -NoProfile -ExecutionPolicy Bypass \
      -File "$(wslpath -w "$DOTFILES_PATH/winget/sleep-display-shortcut.ps1")" >/dev/null 2>&1 || true
    log_done "Start Menu: Sleep Display (launcher-indexable -> SC_MONITORPOWER)"

    powershell.exe -NoProfile -ExecutionPolicy Bypass \
      -File "$(wslpath -w "$DOTFILES_PATH/winget/nightlight-shortcut.ps1")" >/dev/null 2>&1 || true
    log_done "Start Menu: Night Light (launcher-indexable -> bluelightreduction toggle)"

    ensure_dir "$HOME/Applications"
    ln -sfn "/mnt/c/ProgramData/Microsoft/Windows/Start Menu/Programs" "$HOME/Applications/system"
    ln -sfn "$win_userprofile_wsl/AppData/Roaming/Microsoft/Windows/Start Menu/Programs" "$HOME/Applications/user"
    log_done "Applications: ~/Applications/{system,user} -> Start Menu Programs"

    # Zero-flash launcher for every powershell-based logon task — see
    # winget/run-hidden.vbs. Console-subsystem task actions flash a window
    # at logon even with -WindowStyle Hidden.
    run_hidden_win="${dotfiles_win}\\winget\\run-hidden.vbs"

    # Claude Code (Windows side): render settings.windows.json into
    # %USERPROFILE%\.claude\settings.json with the machine's mirror path
    # substituted (the statusLine command needs an absolute path — no env
    # var expansion is guaranteed there). statusline.cjs itself runs from
    # the mirror, so script edits propagate via the Hyper+C sync without
    # re-running this installer. The macOS/WSL counterpart is the shared
    # claude/settings.json symlink + claude/statusline.sh (jq-based).
    claude_win_dir="$win_userprofile_wsl/.claude"
    mkdir -p "$claude_win_dir"
    dotfiles_win_fwd="${dotfiles_win//\\//}"
    if [[ "$DOTFILES_PROFILE" == "light" ]]; then
      sed "s|__DOTFILES_WIN__|$dotfiles_win_fwd|g" \
        "$DOTFILES_PATH/claude/settings.windows.json" \
        | jq '. + {prefersReducedMotion: true}' > "$claude_win_dir/settings.json"
    else
      sed "s|__DOTFILES_WIN__|$dotfiles_win_fwd|g" \
        "$DOTFILES_PATH/claude/settings.windows.json" > "$claude_win_dir/settings.json"
    fi
    log_done "Claude Code (Windows): settings.json rendered (statusline -> $dotfiles_win_fwd/claude/statusline.cjs)"
  else
    log_skip "dotfiles mirror: could not resolve %USERPROFILE%"
  fi

  # GlazeWM config — dynamic generation model. The WSL-side config.yaml is a
  # TEMPLATE with BEGIN/END markers around workspaces + ws-keybindings;
  # generate-config.ps1 reads the template, expands to monitor_count × 3
  # workspaces (capped at 3 mons / 9 ws), and writes to the default live path
  # $USERPROFILE\.glzr\glazewm\config.yaml. Invoked from the Hyper+C chain.
  # GLAZEWM_CONFIG_PATH is NOT set here — glazewm falls back to the default
  # live path, which is what the generator writes. GLAZEWM_TEMPLATE_PATH tells
  # the generator where to read the template from (UNC -> WSL dotfiles).
  #
  # Helper ps1 scripts (reload-ahk, reload-indicator, reload-zebar, generate-
  # config, delayed-redraw) are NOT copied to $glzr_dir — config.yaml
  # references them via %DOTFILES_WIN%\glazewm\*.ps1 in the local mirror.
  # GlazeWM's shell-exec calls ShellExecuteExW, which expands %VAR% via
  # ExpandEnvironmentStringsW. The live $glzr_dir only holds the generated
  # config.yaml.
  if [[ -n "$win_userprofile_raw" ]]; then
    glzr_dir="$win_userprofile_wsl/.glzr/glazewm"
    mkdir -p "$glzr_dir"

    # Legacy cleanup: stale local copies of helper ps1 scripts from the
    # pre-UNC model. Safe to delete unconditionally — they're all referenced
    # only via %DOTFILES_WIN% in config.yaml now.
    for stale in delayed-redraw.ps1 reload-indicator.ps1 generate-config.ps1 \
                 reload-ahk.ps1 reload-zebar.ps1 tacky-reload.ps1; do
      rm -f "$glzr_dir/$stale"
    done

    # Template lives in the LOCAL mirror — generate-config.ps1 must be able
    # to read it at logon, before the WSL VM is up.
    glzr_template_win="${dotfiles_win}\\glazewm\\config.yaml"
    cmd.exe /c setx GLAZEWM_TEMPLATE_PATH "$glzr_template_win" >/dev/null 2>&1
    powershell.exe -NoProfile -Command "[Environment]::SetEnvironmentVariable('GLAZEWM_CONFIG_PATH', \$null, 'User')" >/dev/null 2>&1

    # DOTFILES_UNC — SYNC SOURCE ONLY (consumed by winget/sync-windows.ps1).
    # Runtime references all go through DOTFILES_WIN.
    dotfiles_unc="\\\\wsl.localhost\\${WSL_DISTRO_NAME}${DOTFILES_PATH//\//\\}"
    cmd.exe /c setx DOTFILES_UNC "$dotfiles_unc" >/dev/null 2>&1

    # Bootstrap the live config once so glazewm has something to read on
    # first start, even before the user presses Hyper+C.
    powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass \
      -File "$(wslpath -w "$DOTFILES_PATH/glazewm/generate-config.ps1")" >/dev/null 2>&1 || true

    log_done "GLAZEWM_TEMPLATE_PATH -> $glzr_template_win"
    log_done "DOTFILES_UNC -> $dotfiles_unc (sync source)"
    log_done "GlazeWM: live config bootstrapped at $glzr_dir/config.yaml; helpers via mirror"
  else
    log_skip "GlazeWM config: could not resolve %USERPROFILE%"
  fi

  # Zebar — reads widget pack + settings from the dotfiles mirror via
  # `--config-dir` (CLI flag supported by v3.3.x; see zebar/cli.rs).
  # Zebar has NO filesystem watcher (verified against v3.3.1 source — no
  # notify crate dep); reload-zebar.ps1 restarts it. The legacy local copy
  # under $USERPROFILE\.glzr\zebar\ is cleaned up here.
  if [[ -n "${win_userprofile_wsl:-}" ]]; then
    rm -rf "$win_userprofile_wsl/.glzr/zebar" \
      || log_skip "legacy .glzr/zebar removal failed (locked?) — non-fatal"
    log_done "Zebar: legacy local pack dir removed (config read from $dotfiles_win\\zebar via --config-dir)"
  fi

  # ShareX's personal folder is %LOCALAPPDATA%\ShareX (HKCU PersonalPath
  # override in winget/registry.ps1). The repo snapshot is applied on EVERY
  # run — seed-once meant a `git pull` with sharex/ changes never reached an
  # already-set-up machine. ShareX rewrites its JSONs on exit, so it must not
  # be running during the copy; restart it afterwards if it was. A pristine
  # copy of what was applied lands in the mirror (sharex.applied) so
  # winget/sync-windows.ps1 can reverse-capture only real GUI edits.
  sharex_personal_wsl="$win_userprofile_wsl/AppData/Local/ShareX"
  if [[ -n "${win_userprofile_wsl:-}" ]] && ls "$DOTFILES_PATH"/sharex/*.json >/dev/null 2>&1; then
    sharex_was_running="$(powershell.exe -NoProfile -Command \
      "[bool](Get-Process ShareX -ErrorAction SilentlyContinue)" 2>/dev/null | tr -d '\r')"
    if [[ "$sharex_was_running" == "True" ]]; then
      powershell.exe -NoProfile -Command \
        "Stop-Process -Name ShareX -Force -ErrorAction SilentlyContinue; Start-Sleep -Milliseconds 500" \
        >/dev/null 2>&1 || true
    fi
    mkdir -p "$sharex_personal_wsl" "$dotfiles_win_wsl/sharex.applied"
    cp "$DOTFILES_PATH"/sharex/*.json "$dotfiles_win_wsl/sharex.applied/"
    sharex_live="$sharex_personal_wsl/ApplicationConfig.json"
    if [[ -s "$sharex_live" ]]; then
      sharex_merged="$(mktemp)"
      if jq --indent 2 --slurpfile live "$sharex_live" -f "$DOTFILES_PATH/sharex/merge-local.jq" \
        "$DOTFILES_PATH/sharex/ApplicationConfig.json" >"$sharex_merged"; then
        cp "$sharex_merged" "$dotfiles_win_wsl/sharex.applied/ApplicationConfig.json"
      else
        log_manual "ShareX: machine-local fields not preserved (live ApplicationConfig.json unreadable)"
      fi
      rm -f "$sharex_merged"
    fi
    cp "$dotfiles_win_wsl"/sharex.applied/*.json "$sharex_personal_wsl/"
    log_done "ShareX: settings applied from sharex/ (pristine copy -> mirror sharex.applied)"
    if [[ "$sharex_was_running" == "True" ]]; then
      powershell.exe -NoProfile -Command \
        "Start-Process 'C:\Program Files\ShareX\ShareX.exe' -ArgumentList '-silent'" \
        >/dev/null 2>&1 || true
      log_done "ShareX: restarted (-silent)"
    fi
  fi

  # winkey.ahk — launched at login ONLY via Scheduled Task (RunLevel=Highest),
  # NOT via Startup-folder .lnk. The script runs from the local mirror
  # (%DOTFILES_WIN%\winget\winkey.ahk), so boot never depends on WSL/UNC.
  #
  # Why Task + Highest integrity, not Startup .lnk: glazewm runs at High
  # integrity (memory: project_winos_uipi_elevated_windows). When AHK installs
  # its WH_KEYBOARD_LL hook at Medium integrity (the default for Startup-folder
  # launches and RunLevel=Limited tasks), UIPI prevents the hook from receiving
  # keyboard events while a higher-integrity window (glazewm-managed tiles) is
  # foreground. Symptom: AHK process alive, TICK logging, but hotkeys never
  # fire. Confirmed 2026-04-24 by process integrity comparison — Task-spawned
  # AHK at Medium = dead hook; same binary re-spawned at High = working hook.
  # The earlier memory warning "Task Scheduler for AHK doesn't install hook"
  # was for RunLevel=Limited tasks specifically; Highest works the same as
  # tacky-borders' scheduled-task pattern.
  #
  # Dev-edit propagation: sync-windows.ps1 (first step of Hyper+C) refreshes
  # the mirror from the WSL clone, so edits to winget/winkey.ahk take effect
  # on the next Hyper+C without re-running install.linux.sh.
  win_appdata_raw="$(cmd.exe /c 'echo %APPDATA%' 2>/dev/null | tr -d '\r')"
  win_userprofile_raw="$(cmd.exe /c 'echo %USERPROFILE%' 2>/dev/null | tr -d '\r')"
  ahk_exe_win='C:\Program Files\AutoHotkey\v2\AutoHotkey64.exe'
  ahk_exe_wsl='/mnt/c/Program Files/AutoHotkey/v2/AutoHotkey64.exe'
  # Hard requirement, checked loudly: a user-scope AutoHotkey (unelevated
  # winget install) lands in %LOCALAPPDATA%\Programs instead, and the
  # Start-Process below would kill the whole script under set -e with the
  # error swallowed. reload-ahk.ps1 hardcodes the same machine-scope path.
  if [ ! -x "$ahk_exe_wsl" ]; then
    echo "ERROR: $ahk_exe_win not found — install machine-wide:" >&2
    echo "  winget install AutoHotkey.AutoHotkey --scope machine  (elevated)" >&2
    exit 1
  fi
  if [[ -n "$win_appdata_raw" && -n "$win_userprofile_raw" ]]; then
    win_appdata_wsl="$(wslpath "$win_appdata_raw")"
    win_userprofile_wsl="$(wslpath "$win_userprofile_raw")"
    startup_dir="$win_appdata_wsl/Microsoft/Windows/Start Menu/Programs/Startup"
    mkdir -p "$startup_dir"

    # winkey.ahk runs straight from the mirror — no per-file local copy.
    winkey_local_win="${dotfiles_win}\\winget\\winkey.ahk"

    # Legacy cleanup: old scheduled-task name, ~/.ahk/, raw Startup\winkey.ahk,
    # the Startup\winkey.lnk from the pre-Task architecture (2026-04-24
    # replaced with RunLevel=Highest Scheduled Task below to fix Medium→High
    # UIPI hook-event blocking), AND the ~/.config/winkey per-file copy dir
    # from the pre-mirror model.
    # `|| true`: SilentlyContinue suppresses the error but powershell.exe
    # still exits 1 when the task doesn't exist (fresh machine) — fatal
    # under set -e without the guard.
    powershell.exe -NoProfile -Command \
      "Unregister-ScheduledTask -TaskName winkey-ahk -Confirm:\$false -ErrorAction SilentlyContinue | Out-Null" \
      >/dev/null 2>&1 || true

    # Kill AHK BEFORE the legacy dir cleanup: on pre-mirror machines the
    # running instance has ~/.config/winkey as its CWD, which makes the
    # rm -rf below fail with Permission denied and kill the whole run under
    # set -e (observed 2026-07-18). The `|| true` guards cover any other
    # Windows-side lock — legacy leftovers must never abort an install.
    powershell.exe -NoProfile -Command "
      \$pids = @(
        Get-CimInstance Win32_Process -Filter \"Name='AutoHotkey64.exe'\" -EA SilentlyContinue |
          Where-Object { \$_.CommandLine -like '*winkey.ahk*' } |
          Select-Object -ExpandProperty ProcessId
      )
      foreach (\$wpid in \$pids) { & taskkill.exe /F /PID \$wpid /T 2>&1 | Out-Null }
      if (\$pids.Count -gt 0) {
        \$deadline = (Get-Date).AddSeconds(3)
        while ((Get-Date) -lt \$deadline -and (Get-Process -Id \$pids -EA SilentlyContinue)) {
          Start-Sleep -Milliseconds 100
        }
      }
    " >/dev/null 2>&1 || true
    rm -rf "$win_userprofile_wsl/.ahk" || log_skip "legacy ~/.ahk removal failed (locked?) — non-fatal"
    rm -rf "$win_userprofile_wsl/.config/winkey" || log_skip "legacy .config/winkey removal failed (locked?) — non-fatal"
    rm -f "$startup_dir/winkey.ahk"
    rm -f "$startup_dir/winkey.lnk"

    # Live apply: spawn one High-integrity instance right now so the current
    # session isn't left without hotkeys between install and the next logon
    # (the AtLogon task's Highest launch is the sole owner from then on).
    powershell.exe -NoProfile -Command \
      "Start-Process -WindowStyle Hidden -FilePath '$ahk_exe_win' -ArgumentList '\"$winkey_local_win\"'" \
      >/dev/null 2>&1

    log_done "winkey.ahk: local copy @ $winkey_local_win (restarted; Startup .lnk removed — task launches now)"

    # Cold-boot diagnostic Scheduled Task. Fires AtLogon (no delay), script
    # self-samples system state at T+0/+30/+60/+120s into %TEMP%\cold-boot-
    # state.log. Lets us see whether Startup-folder .lnks fired, whether UNC
    # is reachable, process start times, registry state — paired with
    # %TEMP%\winkey-debug.log and %TEMP%\reload-ahk.log it answers "what
    # happened during the failing first 2 minutes post-login". Script path
    # MUST be local (not UNC) — at logon WSL VM isn't up yet so UNC is dead;
    # the mirror satisfies that.
    snapshot_local_win="${dotfiles_win}\\glazewm\\cold-boot-snapshot.ps1"
    if [[ "${DOTFILES_COLD_BOOT_SNAPSHOT:-0}" == "1" ]]; then
      if register_task 'winkey-cold-boot-snapshot' "
        \$act = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument '\"$run_hidden_win\" \"$snapshot_local_win\"'
        \$trg = New-ScheduledTaskTrigger -AtLogOn -User \$env:USERNAME
        \$set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 5)
        \$prn = New-ScheduledTaskPrincipal -UserId \$env:USERNAME -LogonType Interactive -RunLevel Limited
        Register-ScheduledTask -TaskName 'winkey-cold-boot-snapshot' -Action \$act -Trigger \$trg -Settings \$set -Principal \$prn -Force | Out-Null
      "; then
        log_done "Scheduled Task 'winkey-cold-boot-snapshot' registered (AtLogon → $snapshot_local_win)"
      else
        log_manual "Scheduled Task 'winkey-cold-boot-snapshot' NOT registered: $REGISTER_TASK_ERROR"
      fi
    else
      powershell.exe -NoProfile -Command \
        "Unregister-ScheduledTask -TaskName 'winkey-cold-boot-snapshot' -Confirm:\$false -EA SilentlyContinue | Out-Null" \
        >/dev/null 2>&1 || true
      log_skip "Scheduled Task 'winkey-cold-boot-snapshot' disabled (set DOTFILES_COLD_BOOT_SNAPSHOT=1 to enable)"
    fi

    # Primary AHK launcher at logon: Scheduled Task (AtLogon, no delay,
    # RunLevel=Highest). This REPLACES the Startup-folder .lnk — see the
    # winkey comment block above for why Highest is required (glazewm is High
    # integrity; Medium-integrity AHK's WH_KEYBOARD_LL hook doesn't receive
    # events due to UIPI, so hotkeys silently don't fire). The task runs
    # reload-ahk.ps1 (local copy), which hard-kills any leftover AHK then
    # Start-Process-spawns a fresh one at High integrity (inherits from the
    # task's Highest-RunLevel PowerShell parent). Fires once per user logon.
    # No delay — AtLogon fires after the user token is created, and the task
    # itself (taskkill + Start-Process AHK) has no external dependencies.
    # Worst case: Explorer's Shell_TrayWnd isn't up yet when AHK runs, so the
    # initial HideShellTaskbars() no-ops — harmless, the TaskbarCreated
    # OnMessage hook re-hides on Explorer's later WM_TASKBARCREATED broadcast.
    reload_local_win="${dotfiles_win}\\glazewm\\reload-ahk.ps1"
    if register_task 'winkey-cold-boot-autofix' "
      \$act = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument '\"$run_hidden_win\" \"$reload_local_win\"'
      \$trg = New-ScheduledTaskTrigger -AtLogOn -User \$env:USERNAME
      \$set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 2) -Priority 4
      \$prn = New-ScheduledTaskPrincipal -UserId \$env:USERNAME -LogonType Interactive -RunLevel Highest
      Register-ScheduledTask -TaskName 'winkey-cold-boot-autofix' -Action \$act -Trigger \$trg -Settings \$set -Principal \$prn -Force | Out-Null
    "; then
      log_done "Scheduled Task 'winkey-cold-boot-autofix' registered (AtLogon, Highest → $reload_local_win)"
    else
      log_manual "Scheduled Task 'winkey-cold-boot-autofix' NOT registered: $REGISTER_TASK_ERROR"
    fi
  else
    log_skip "winkey: could not resolve %APPDATA% or %USERPROFILE%"
  fi

  # GlazeWM auto-start via Scheduled Task (AtLogon, RunLevel=Highest). Replaces
  # the prior Startup-folder .lnk model. Rationale:
  # - Startup folder .lnks are intentionally throttled by Explorer ("idle task"
  #   scheduling) — on this machine GlazeWM.lnk used to fire ~80s post-boot,
  #   while tacky-borders (already on a task) fired ~60s. Moving GlazeWM to a
  #   task closes that gap.
  # - glazewm.exe self-elevates via its manifest (runs at High integrity); a
  #   Highest task matches that, so the spawned glazewm is consistent with the
  #   running state and there's no UAC prompt at logon.
  glazewm_exe_win='C:\Program Files\glzr.io\GlazeWM\glazewm.exe'
  glazewm_exe_wsl='/mnt/c/Program Files/glzr.io/GlazeWM/glazewm.exe'
  if [[ -x "$glazewm_exe_wsl" && -n "${startup_dir:-}" ]]; then
    # Legacy cleanup: delete the Startup-folder .lnk from the pre-task model.
    rm -f "$startup_dir/GlazeWM.lnk"
    # Action = glazewm/autostart.ps1 (mirror), NOT the exe directly:
    # - glazewm 3.10.1 sometimes aborts (0xc0000409) when launched right at
    #   logon while a later identical launch succeeds; the wrapper retries
    #   with backoff and captures the Rust panic stderr to
    #   %TEMP%\glazewm-autostart.log (the old `cmd /c start` discarded it).
    # - Direct task-action exec of the exe fails with 0x800702E4
    #   (requireAdministrator manifest vs Task Scheduler exec); Start-Process
    #   from the Highest-RunLevel PowerShell parent satisfies it cleanly.
    glazewm_autostart_win="${dotfiles_win}\\glazewm\\autostart.ps1"
    if register_task 'winkey-glazewm-autostart' "
      \$act = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument '\"$run_hidden_win\" \"$glazewm_autostart_win\"'
      \$trg = New-ScheduledTaskTrigger -AtLogOn -User \$env:USERNAME
      \$set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 5) -Priority 4
      \$prn = New-ScheduledTaskPrincipal -UserId \$env:USERNAME -LogonType Interactive -RunLevel Highest
      Register-ScheduledTask -TaskName 'winkey-glazewm-autostart' -Action \$act -Trigger \$trg -Settings \$set -Principal \$prn -Force | Out-Null
    "; then
      log_done "Scheduled Task 'winkey-glazewm-autostart' registered (AtLogon, Highest → $glazewm_autostart_win)"
    else
      log_manual "Scheduled Task 'winkey-glazewm-autostart' NOT registered: $REGISTER_TASK_ERROR"
    fi

    # RunLevel=Limited is load-bearing: an elevated zebar's systray spy window
    # makes Shell_NotifyIcon fail for every Medium app (see glazewm/reload-zebar.ps1).
    zebar_exe_win='C:\Program Files\glzr.io\Zebar\zebar.exe'
    if [[ -x '/mnt/c/Program Files/glzr.io/Zebar/zebar.exe' ]]; then
      zebar_vbs_dir_wsl="$win_userprofile_wsl/AppData/Local/dotfiles"
      mkdir -p "$zebar_vbs_dir_wsl"
      zebar_vbs_wsl="$zebar_vbs_dir_wsl/zebar-launch.vbs"
      cat > "$zebar_vbs_wsl" <<'EOF'
Option Explicit
Dim sh, dir
Set sh = CreateObject("WScript.Shell")
dir = sh.ExpandEnvironmentStrings("%DOTFILES_WIN%")
If dir = "%DOTFILES_WIN%" Or dir = "" Then
  dir = sh.ExpandEnvironmentStrings("%USERPROFILE%") & "\.dotfiles"
End If
sh.Environment("PROCESS")("WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS") = "--process-per-site --disable-background-networking --disable-features=msWebOOUI,msPdfOOUI,msSmartScreenProtection,Translate,MediaRouter"
sh.Run """C:\Program Files\glzr.io\Zebar\zebar.exe"" startup --config-dir """ & dir & "\zebar""", 0, False
EOF
      zebar_vbs_win="$(wslpath -w "$zebar_vbs_wsl")"
      if register_task 'zebar-launch' "
        \$act = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument '//B \"$zebar_vbs_win\"'
        \$set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances Parallel -ExecutionTimeLimit ([TimeSpan]::Zero) -Priority 4
        \$prn = New-ScheduledTaskPrincipal -UserId \$env:USERNAME -LogonType Interactive -RunLevel Limited
        Register-ScheduledTask -TaskName 'zebar-launch' -Action \$act -Settings \$set -Principal \$prn -Force | Out-Null
      "; then
        log_done "Scheduled Task 'zebar-launch' registered (on demand, Limited → $zebar_exe_win)"
      else
        log_manual "Scheduled Task 'zebar-launch' NOT registered: $REGISTER_TASK_ERROR"
      fi
    else
      log_skip "zebar-launch task: zebar.exe missing"
    fi

    # Restart a running glazewm through the task: a pre-existing instance
    # carries the env it was born with, so the setx'd vars above
    # (DOTFILES_WIN, GLAZEWM_TEMPLATE_PATH) are invisible to it — its
    # %DOTFILES_WIN% shell-exec rules then die in cmd ("The syntax of the
    # command is incorrect" console flashes) and the zebar startup_command
    # never comes up (observed 2026-07-18). Task Scheduler rebuilds the env
    # from the registry at launch.
    if powershell.exe -NoProfile -Command \
        "[bool](Get-Process glazewm,zebar -ErrorAction SilentlyContinue)" 2>/dev/null | tr -d '\r' | grep -qi '^true$'; then
      powershell.exe -NoProfile -Command "
        try {
          \$c = New-Object System.IO.Pipes.NamedPipeClientStream('.', 'dotfiles-glazewm-cmd', [System.IO.Pipes.PipeDirection]::Out)
          \$c.Connect(200)
          \$b = [Text.Encoding]::UTF8.GetBytes(\"quit\`n\")
          \$c.Write(\$b, 0, \$b.Length); \$c.Dispose()
        } catch {}
        Get-Process zebar -ErrorAction SilentlyContinue | ForEach-Object {
          & taskkill.exe /F /T /PID \$_.Id 2>&1 | Out-Null
        }
        \$gcli = 'C:\Program Files\glzr.io\GlazeWM\cli\glazewm.exe'
        if ((Get-Process glazewm -ErrorAction SilentlyContinue) -and (Test-Path -LiteralPath \$gcli)) {
          & \$gcli command wm-exit 2>&1 | Out-Null
          \$deadline = (Get-Date).AddSeconds(3)
          while ((Get-Date) -lt \$deadline -and (Get-Process glazewm -ErrorAction SilentlyContinue)) {
            Start-Sleep -Milliseconds 150
          }
        }
        Stop-Process -Name glazewm -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
        Start-ScheduledTask -TaskName 'winkey-glazewm-autostart'
      " >/dev/null 2>&1 || true
      log_done "glazewm restarted via task (fresh env: DOTFILES_WIN et al.)"
    fi

    # Hyper-V's dynamic exclusions can block GlazeWM IPC (6123, abort at
    # logon) and Zebar's asset server (6124, white bar). When already claimed,
    # winnat must release the range with WSL shut down before reserving it.
    for glzr_port in 6123 6124; do
      if netsh.exe int ipv4 add excludedportrange protocol=tcp startport="$glzr_port" numberofports=1 store=persistent </dev/null >/dev/null 2>&1; then
        log_done "TCP $glzr_port persistently reserved for GlazeWM/Zebar"
      else
        log_skip "TCP $glzr_port reservation: already reserved or range busy — if GlazeWM/Zebar fails, run winget/reserve-glazewm-port.ps1 -RestartWinNat elevated after wsl --shutdown"
      fi
    done
  else
    log_skip "GlazeWM task: glazewm.exe missing or startup_dir unset"
  fi

  if [[ -n "${dotfiles_win:-}" && -n "${run_hidden_win:-}" ]]; then
    keepalive_win="${dotfiles_win}\\winget\\wsl-keepalive.vbs"
    if register_task 'wsl-keepalive' "
      \$act = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument '//B \"$keepalive_win\" \"$WSL_DISTRO_NAME\"'
      \$trg = New-ScheduledTaskTrigger -AtLogOn -User \$env:USERNAME
      \$trg.Repetition = (New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 10) -RepetitionDuration (New-TimeSpan -Days 3650)).Repetition
      \$set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero)
      \$prn = New-ScheduledTaskPrincipal -UserId \$env:USERNAME -LogonType Interactive -RunLevel Highest
      Register-ScheduledTask -TaskName 'wsl-keepalive' -Action \$act -Trigger \$trg -Settings \$set -Principal \$prn -Force | Out-Null
      Start-ScheduledTask -TaskName 'wsl-keepalive' -ErrorAction SilentlyContinue
    "; then
      log_done "Scheduled Task 'wsl-keepalive' registered (logon + every 10 min -> keeps $WSL_DISTRO_NAME running; wsl-autocompact pauses it)"
    else
      log_manual "Scheduled Task 'wsl-keepalive' NOT registered: $REGISTER_TASK_ERROR"
    fi

    if app_enabled telegram; then
      telegram_launch_win="${dotfiles_win}\\telegram-bot\\launch.ps1"
      powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass \
        -File "$telegram_launch_win" -Prepare </dev/null >/dev/null 2>&1 || true
      telegram_runner_win="${win_localappdata_raw:-${win_userprofile_raw}\\AppData\\Local}\\telegram-bot\\run.vbs"
      if register_task 'telegram-bot' "
        \$act = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument '//B \"$telegram_runner_win\"'
        \$trg = New-ScheduledTaskTrigger -AtLogOn -User \$env:USERNAME
        \$trg.Repetition = (New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 10) -RepetitionDuration (New-TimeSpan -Days 3650)).Repetition
        \$set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero)
        \$prn = New-ScheduledTaskPrincipal -UserId \$env:USERNAME -LogonType Interactive -RunLevel Highest
        Register-ScheduledTask -TaskName 'telegram-bot' -Action \$act -Trigger \$trg -Settings \$set -Principal \$prn -Force | Out-Null
        Stop-ScheduledTask -TaskName 'telegram-bot' -ErrorAction SilentlyContinue
        Get-CimInstance Win32_Process -Filter \"CommandLine LIKE '%telegram-bot%'\" -ErrorAction SilentlyContinue |
          Where-Object { \$_.ProcessId -ne \$PID } |
          ForEach-Object { Stop-Process -Id \$_.ProcessId -Force -ErrorAction SilentlyContinue }
        Start-ScheduledTask -TaskName 'telegram-bot' -ErrorAction SilentlyContinue
      "; then
        log_done "Scheduled Task 'telegram-bot' registered (logon + every 10 min -> $telegram_runner_win; configure with telegram-bot/setup.sh)"
      else
        log_manual "Scheduled Task 'telegram-bot' NOT registered: $REGISTER_TASK_ERROR"
      fi

      telegram_notify_win="${dotfiles_win}\\telegram-bot\\boot-notify.ps1"
      if register_task 'telegram-boot-notify' "
        \$cfg = Join-Path \$env:LOCALAPPDATA 'telegram-bot\\config.json'
        \$act = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File \"$telegram_notify_win\" -Config \"{0}\"' -f \$cfg)
        \$trg = New-ScheduledTaskTrigger -AtStartup
        \$set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 10)
        \$prn = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
        Register-ScheduledTask -TaskName 'telegram-boot-notify' -Action \$act -Trigger \$trg -Settings \$set -Principal \$prn -Force | Out-Null
      "; then
        log_done "Scheduled Task 'telegram-boot-notify' registered (at startup, before logon -> $telegram_notify_win)"
      else
        log_manual "Scheduled Task 'telegram-boot-notify' NOT registered: $REGISTER_TASK_ERROR"
      fi
      if win_home="$(_apps_win_home)" && [[ ! -f "$win_home/AppData/Local/telegram-bot/config.json" ]]; then
        log_manual "telegram-bot: not connected yet, run $DOTFILES_PATH/telegram-bot/setup.sh"
      fi
    fi

    if app_enabled guard; then
      guard_out="$(powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass \
        -File "${dotfiles_win}\\guard\\winos\\setup.ps1" install </dev/null 2>&1 | tr -d '\r' || true)"
      printf '%s\n' "$guard_out" | sed 's/^/    /'
      if [[ "$guard_out" == *"guard: ready"* ]]; then
        log_done "guard (Windows): Sysmon, Defender rules, firewall block list and analyzer task 'dotfiles-guard'"
      else
        log_manual "guard (Windows): setup did not finish; run powershell -ExecutionPolicy Bypass -File ${dotfiles_win}\\guard\\winos\\setup.ps1 from an elevated terminal"
      fi
      if [[ -x "$HOME/.local/bin/guard" ]] && guard_steps="$("$HOME/.local/bin/guard" steps 2>/dev/null)"; then
        while IFS= read -r guard_step; do
          [[ -z "$guard_step" ]] || add_manual "$guard_step"
        done <<<"$guard_steps"
      else
        log_manual "guard: could not list the remaining setup steps; run guard status"
      fi
    fi

    watchdog_local_win="${dotfiles_win}\\winget\\wslhost-watchdog.ps1"
    if register_task 'wslhost-watchdog' "
      \$act = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument '\"$run_hidden_win\" \"$watchdog_local_win\"'
      # Task Scheduler rejects [TimeSpan]::MaxValue as out of range (0x80041318), hence the bounded span.
      \$trg = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 10) -RepetitionDuration (New-TimeSpan -Days 3650)
      \$set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 5)
      \$prn = New-ScheduledTaskPrincipal -UserId \$env:USERNAME -LogonType Interactive -RunLevel Limited
      Register-ScheduledTask -TaskName 'wslhost-watchdog' -Action \$act -Trigger \$trg -Settings \$set -Principal \$prn -Force | Out-Null
    "; then
      log_done "Scheduled Task 'wslhost-watchdog' registered (every 10 min -> $watchdog_local_win)"
    else
      log_manual "Scheduled Task 'wslhost-watchdog' NOT registered: $REGISTER_TASK_ERROR"
    fi
  else
    log_skip "wslhost-watchdog: dotfiles mirror not resolved"
  fi

  # RunLevel Highest task registration is access-denied from a Medium shell;
  # the script self-elevates via -Register.
  if [[ -n "${dotfiles_win:-}" ]]; then
    autocompact_local_win="${dotfiles_win}\\winget\\wsl-autocompact.ps1"
    autocompact_registered() {
      powershell.exe -NoProfile -Command \
        "[bool](Get-ScheduledTask -TaskName 'wsl-autocompact' -ErrorAction SilentlyContinue)" 2>/dev/null \
        | tr -d '\r' | grep -qi '^true$'
    }
    if autocompact_registered; then
      log_skip "Scheduled Task 'wsl-autocompact'"
    else
      log_step "wsl-autocompact: approve the UAC prompt to register the task"
      powershell.exe -NoProfile -ExecutionPolicy Bypass -Command \
        "& '$autocompact_local_win' -Register" </dev/null >/dev/null 2>&1 || true
      for _ in $(seq 1 30); do
        autocompact_registered && break
        sleep 2
      done
      if autocompact_registered; then
        log_done "Scheduled Task 'wsl-autocompact' registered (daily 04:30/06:30, compacts vhdx while WSL is off)"
      else
        log_manual "Scheduled Task 'wsl-autocompact' NOT registered — run: powershell -ExecutionPolicy Bypass -File $autocompact_local_win -Register (approve UAC)"
      fi
    fi
  else
    log_skip "wsl-autocompact: dotfiles mirror not resolved"
  fi

  # tacky-borders (Windows side): custom window borders with adjustable
  # width, gradients and fade animations. Not published to winget, so we
  # fetch the release zip directly (same pattern as win32yank above).
  #
  # Config: tacky-borders reads TACKY_BORDERS_CONFIG_HOME, pointed at the
  # local dotfiles mirror (%DOTFILES_WIN%\tacky-borders) — readable at logon
  # with WSL down, unlike the old UNC target. Themes sync from the WSL clone
  # via sync-windows.ps1; config.yaml is mirror-owned runtime state. Reload
  # still goes through Start-ScheduledTask, and
  # MultipleInstances=StopExisting (set in register-task.ps1) lets the Task
  # Scheduler service kill the running tacky-borders from LocalSystem
  # context regardless of UIPI. See register-task.ps1 and reload.ps1.
  #
  # Launch: Scheduled Task 'tacky-borders' with RunLevel=Highest (UIPI
  # blocks Medium->High SetWindowPos, so a Startup-folder launch couldn't
  # border GlazeWM-managed elevated windows). Action = tacky-borders.exe
  # directly (no wrapper -> no console flash).
  TACKY_VERSION="v1.4.1"
  if [[ -n "${win_userprofile_wsl:-}" ]]; then
    tacky_install_dir="$win_userprofile_wsl/tacky-borders"
    tacky_exe="$tacky_install_dir/tacky-borders.exe"
    # Stamp file: a TACKY_VERSION bump must reinstall on the next re-run —
    # exe presence alone skipped upgrades forever.
    tacky_stamp="$tacky_install_dir/.tacky-borders.version"
    if [ ! -x "$tacky_exe" ] || [ "$(cat "$tacky_stamp" 2>/dev/null)" != "$TACKY_VERSION" ]; then
      log_step "Installing tacky-borders ${TACKY_VERSION}"
      # A running instance locks the exe and the unzip would fail; the
      # scheduled task registered below brings it back up.
      powershell.exe -NoProfile -Command \
        "Stop-Process -Name tacky-borders -Force -ErrorAction SilentlyContinue" >/dev/null 2>&1 || true
      mkdir -p "$tacky_install_dir"
      tmp_zip="$(mktemp --suffix=.zip)"
      curl -fsSL -o "$tmp_zip" \
        "https://github.com/lukeyou05/tacky-borders/releases/download/${TACKY_VERSION}/tacky-borders-${TACKY_VERSION}.zip"
      unzip -o "$tmp_zip" -d "$tacky_install_dir" >/dev/null
      rm -f "$tmp_zip"
      printf '%s' "$TACKY_VERSION" > "$tacky_stamp"
      log_done "tacky-borders installed: $tacky_exe"
    else
      log_skip "tacky-borders already installed (${TACKY_VERSION})"
    fi

    # Live config.yaml is mirror-owned runtime state — bootstrapped by the
    # mirror block above; rotate.ps1 and the zsh tacky-theme helper write it.

    # Env var: TACKY_BORDERS_CONFIG_HOME -> local mirror. User-scope via setx
    # so newly spawned task processes inherit it on next launch. Readable at
    # logon (no WSL dependency), and the in-app ReadDirectoryChangesW watcher
    # works again on a real NTFS dir.
    tacky_cfg_home_win="${dotfiles_win}\\tacky-borders"
    cmd.exe /c setx TACKY_BORDERS_CONFIG_HOME "$tacky_cfg_home_win" >/dev/null 2>&1
    log_done "TACKY_BORDERS_CONFIG_HOME -> $tacky_cfg_home_win"

    # Legacy cleanup: prior cp model left themes + config.yaml under
    # %USERPROFILE%\.config\tacky-borders\; the intermediate symlink model
    # left an NTFS reparse point there. Either way, nuke it — env var now
    # points tacky-borders straight at the dotfiles dir.
    tacky_legacy_cfg_wsl="$win_userprofile_wsl/.config/tacky-borders"
    if [[ -e "$tacky_legacy_cfg_wsl" || -L "$tacky_legacy_cfg_wsl" ]]; then
      tacky_legacy_cfg_win="$(wslpath -w "$tacky_legacy_cfg_wsl")"
      powershell.exe -NoProfile -Command "
        \$p = '$tacky_legacy_cfg_win'
        if (Test-Path -LiteralPath \$p) {
          \$it = Get-Item -LiteralPath \$p -Force
          if (\$it.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            [IO.Directory]::Delete(\$p)
          } else {
            Remove-Item -LiteralPath \$p -Recurse -Force
          }
        }
      " >/dev/null 2>&1
      log_done "tacky-borders: removed legacy $tacky_legacy_cfg_win"
    fi

    # Drop any legacy Startup-folder shortcut from the pre-task launch model.
    if [[ -n "${startup_dir:-}" && -e "$startup_dir/tacky-borders.lnk" ]]; then
      rm -f "$startup_dir/tacky-borders.lnk"
      log_done "tacky-borders: removed legacy Startup shortcut"
    fi

    # Clean up legacy local rotate.ps1 copy — now referenced via UNC.
    rm -rf "$win_userprofile_wsl/.glzr/tacky-borders"

    # Register the main task. Action = wscript.exe <mirror launch.vbs>; the
    # VBS does taskkill+wait+launch under Highest so reload is atomic and
    # silent (no console flash, no "already running" dialog). Mirror path is
    # readable at logon — the AtLogon trigger works on cold boot.
    tacky_launch_vbs_win="${dotfiles_win}\\tacky-borders\\launch.vbs"
    powershell.exe -NoProfile -ExecutionPolicy Bypass \
      -File "$(wslpath -w "$DOTFILES_PATH/tacky-borders/register-task.ps1")" \
      -ExePath "$(wslpath -w "$tacky_exe")" \
      -LaunchVbs "$tacky_launch_vbs_win" >/dev/null 2>&1
    log_done "tacky-borders scheduled task registered (AtLogOn, Highest) -> $tacky_launch_vbs_win"

    # Daily theme rotator: AtLogOn + Daily 00:05 calls rotate.ps1 from the
    # mirror. rotate.ps1 reads/writes via TACKY_BORDERS_CONFIG_HOME, then
    # Start-ScheduledTask's tacky-borders.
    tacky_rotate_win="${dotfiles_win}\\tacky-borders\\rotate.ps1"
    powershell.exe -NoProfile -ExecutionPolicy Bypass \
      -File "$(wslpath -w "$DOTFILES_PATH/tacky-borders/register-rotate-task.ps1")" \
      -ScriptPath "$tacky_rotate_win" >/dev/null 2>&1
    log_done "tacky-borders daily rotator registered (mirror) -> $tacky_rotate_win"
  else
    log_skip "tacky-borders: could not resolve %USERPROFILE%"
  fi

  log_step "Applying Windows registry tweaks"
  powershell.exe -NoProfile -ExecutionPolicy Bypass \
    -File "$(wslpath -w "$DOTFILES_PATH/winget/registry.ps1")" >/dev/null 2>&1
  log_done "Registry tweaks applied (some require next login)"
else
  log_skip "winget: not running under WSL or winget.exe unavailable"
fi

# trash-cli zsh completions — the Ubuntu package ships none, but each command
# can emit its own via shtab (python3-shtab, from apt/packages.txt). Written to
# a user site-functions dir that .zshrc prepends to fpath before compinit.
# The #compdef header check filters out both unsupported subcommands (trash-rm)
# and the "Please install shtab firstly!" plea shtab-less builds print.
ZSH_SITE_FUNCS="$XDG_DATA_HOME/zsh/site-functions"
ensure_dir "$ZSH_SITE_FUNCS"
for c in trash trash-put trash-empty trash-list trash-restore trash-rm; do
  if command -v "$c" >/dev/null 2>&1 \
     && "$c" --print-completion zsh > "$ZSH_SITE_FUNCS/_$c" 2>/dev/null \
     && head -1 "$ZSH_SITE_FUNCS/_$c" | grep -q '^#compdef'; then
    log_done "zsh completion: _$c"
  else
    rm -f "$ZSH_SITE_FUNCS/_$c"
    log_skip "zsh completion: $c (generation unsupported)"
  fi
done

if command -v ya >/dev/null 2>&1; then
  ya_present=0
  for pkg in \
    boydaihungst/mediainfo \
    ndtoan96/ouch \
    yazi-rs/plugins:jump-to-char \
    yazi-rs/plugins:full-border \
    yazi-rs/plugins:git \
    yazi-rs/plugins:smart-filter \
    yazi-rs/plugins:chmod \
    yazi-rs/plugins:toggle-pane \
    yazi-rs/plugins:smart-enter \
    Reledia/glow \
    h-hg/yamb \
    yazi-rs/flavors:catppuccin-mocha; do
    if grep -qF "use = \"$pkg\"" "$XDG_CONFIG_HOME/yazi/package.toml" 2>/dev/null; then
      ya_present=$((ya_present + 1))
    elif ya pkg add "$pkg"; then
      log_done "yazi package: $pkg"
    else
      log_manual "yazi package NOT installed: $pkg"
    fi
  done
  log_skip "yazi packages: $ya_present already in package.toml"
else
  log_skip "ya command not found; skip yazi plugin install"
fi

log_done "Phase 2 complete"

# ============================================================================
# Phase 3 — Runtime (mise + node/java + global pnpm packages)
# ============================================================================
log_step "Phase 3: mise + node/java + global packages"

eval "$(mise activate bash)"
mise use -g node@lts
mise use -g java@temurin-21 java@temurin-25
# mise activate hooks fire on prompt; in non-interactive bash we must add shims to PATH manually
export PATH="$XDG_DATA_HOME/mise/shims:$PATH"

export PNPM_HOME="${PNPM_HOME:-$XDG_DATA_HOME/pnpm}"
# $PNPM_HOME/bin too: pnpm >=10 places the global bin dir there and refuses
# `install -g` when it's not in PATH.
export PATH="$PNPM_HOME/bin:$PNPM_HOME:$PATH"

for pkg in yarn npm-check-updates @playwright/cli; do
  if pnpm list -g --depth=0 2>/dev/null | grep -q "$pkg"; then
    log_skip "pnpm global: $pkg"
  else
    # </dev/null: pnpm >=10 blocks on an interactive build-approval picker
    # when a TTY is attached, and CI=1 alone does NOT suppress it (verified
    # on pnpm 11.13). Non-interactive stdin forces the prompt to auto-skip;
    # build scripts stay ignored — none of these CLI tools need theirs.
    CI=1 pnpm install -g "$pkg" </dev/null
    log_done "pnpm global: $pkg"
  fi
done
if command -v playwright-cli >/dev/null 2>&1; then
  PLAYWRIGHT_BROWSERS_PATH="$XDG_CACHE_HOME/ms-playwright" playwright-cli install-browser chromium </dev/null
  log_done "playwright-cli browser: chromium"
fi

# esbuild runs on the node Phase 3 installs, so this cannot join the Phase 2
# mirror sync.
"$DOTFILES_PATH/zebar/build/build.sh" \
  || log_manual "zebar bundles: build failed, run $DOTFILES_PATH/zebar/build/build.sh"
if [ -f "$DOTFILES_PATH/zebar/mac-bar/vendor.js" ] && [ -f "$DOTFILES_PATH/zebar/mac-bar/bar.js" ] && [ -f "$DOTFILES_PATH/zebar/mac-bar/ai.js" ]; then
  bash "$DOTFILES_PATH/wsl/sync-mirror.sh" \
    || log_skip "mirror sync after bundle build reported errors — non-fatal"
  log_done "zebar bundles built and mirrored"
else
  log_manual "zebar bundles missing — the bar stays blank until $DOTFILES_PATH/zebar/build/build.sh succeeds"
fi

log_done "Phase 3 complete"

# ============================================================================
# Phase 4 — Editor (nvim-config)
# ============================================================================
log_step "Phase 4: nvim config"

NVIM_DIR="$XDG_CONFIG_HOME/nvim"
NVIM_REPO="https://github.com/joresserwe/nvim-config"
NVIM_REPO_OLD="https://github.com/joresserwe/astronvim_config"

if [ -d "$NVIM_DIR/.git" ]; then
  REMOTE="$(git -C "$NVIM_DIR" config --get remote.origin.url 2>/dev/null || echo)"
  if [ "$REMOTE" = "$NVIM_REPO" ] || [ "$REMOTE" = "${NVIM_REPO}.git" ]; then
    update_repo "$NVIM_DIR"
  elif [ "$REMOTE" = "$NVIM_REPO_OLD" ] || [ "$REMOTE" = "${NVIM_REPO_OLD}.git" ]; then
    git -C "$NVIM_DIR" remote set-url origin "$NVIM_REPO"
    log_done "nvim remote updated to renamed repo"
    update_repo "$NVIM_DIR"
  else
    log_step "Backing up existing nvim dir to nvim_backup_$(date +%s)"
    mv "$NVIM_DIR" "${NVIM_DIR}_backup_$(date +%s)"
    git clone "$NVIM_REPO" "$NVIM_DIR"
  fi
elif [ -d "$NVIM_DIR" ]; then
  log_step "Backing up existing non-git nvim dir to nvim_backup_$(date +%s)"
  mv "$NVIM_DIR" "${NVIM_DIR}_backup_$(date +%s)"
  git clone "$NVIM_REPO" "$NVIM_DIR"
else
  git clone "$NVIM_REPO" "$NVIM_DIR"
fi
git -C "$NVIM_DIR" config --local core.hooksPath "$DOTFILES_PATH/git/hooks"

log_done "Phase 4 complete (run 'nvim --headless \"+Lazy! sync\" +qa' to pre-install plugins)"

# ============================================================================
# Phase 5 — Codex + Claude Code + Antigravity + Kiro
# ============================================================================
log_step "Phase 5: Codex + Claude Code + Antigravity + Kiro"

if app_enabled codex; then
  log_step "Installing/updating Codex CLI (standalone installer)"
  export CODEX_HOME="$XDG_DATA_HOME/codex"
  ensure_dir "$CODEX_HOME"
  curl -fsSL https://chatgpt.com/codex/install.sh | CODEX_NON_INTERACTIVE=1 sh
  log_done "codex CLI installed: $HOME/.local/bin/codex"

  if pnpm list -g --depth=0 2>/dev/null | grep -Fq '@openai/codex@'; then
    pnpm remove -g @openai/codex
    log_done "removed legacy pnpm Codex installation"
  fi

  bash "$DOTFILES_PATH/codex/install.sh"
  install_codex_web_guidance \
    || log_manual "codex: modern-web-guidance plugin NOT installed — run 'codex login', then re-run this script"
else
  log_skip "codex: optional app is off"
fi

# Claude Code CLI — native installer, lands in ~/.local/bin/claude (same
# convention as win32yank; .zshenv already puts ~/.local/bin on PATH) and
# self-updates from then on. `command -v` alone isn't enough here: this
# script runs under bash without .zshenv, so probe the install path too.
# A Windows-side claude resolved through interop (/mnt/c/...) must NOT
# satisfy the probe — WSL needs its own native binary.
claude_on_path="$(command -v claude 2>/dev/null || true)"
if [ -x "$HOME/.local/bin/claude" ] || { [ -n "$claude_on_path" ] && [[ "$claude_on_path" != /mnt/* ]]; }; then
  log_skip "claude CLI already installed"
else
  log_step "Installing Claude Code CLI (native installer)"
  curl -fsSL https://claude.ai/install.sh | bash
  log_done "claude CLI installed: $HOME/.local/bin/claude"
fi

ensure_dir "$XDG_DATA_HOME/claude"

install_claude_settings
install_claude_mcp
configure_git_filters
log_done "git filter set: machine-local claude/settings.json fields kept out of git"
create_link "$DOTFILES_PATH/claude/CLAUDE.md" "$XDG_DATA_HOME/claude/CLAUDE.md"

# Legacy (pre-2026-07): ~/.claude was a symlink to $XDG_DATA_HOME/claude.
# Through that link the create_link below would land on the XDG settings.json
# and clobber it with settings.home.json. CLAUDE_CONFIG_DIR (.zshenv) made
# the link obsolete — drop it so ~/.claude becomes a real directory.
if [ -L "$HOME/.claude" ]; then
  rm "$HOME/.claude"
  log_done "removed legacy ~/.claude symlink"
fi
create_link "$DOTFILES_PATH/claude/settings.home.json" "$HOME/.claude/settings.json"

if [ -L "$XDG_DATA_HOME/claude/skills" ] || [ ! -e "$XDG_DATA_HOME/claude/skills" ]; then
  ln -sfn "$DOTFILES_PATH/claude/skills" "$XDG_DATA_HOME/claude/skills"
  log_done "link: $XDG_DATA_HOME/claude/skills -> $DOTFILES_PATH/claude/skills"
else
  log_skip "$XDG_DATA_HOME/claude/skills exists and is not a symlink — leaving alone"
fi

if app_enabled antigravity; then
  log_step "Antigravity CLI (agy)"
  install_antigravity \
    || log_manual "agy: install or settings merge failed — re-run this script"
else
  log_skip "agy: optional app is off"
fi
install_detected_term_mcp || true

if app_enabled kiro; then
  if [ -x "$HOME/.local/bin/kiro-cli" ]; then
    log_skip "kiro-cli already installed (bin/update keeps it current)"
  elif curl -fsSL https://cli.kiro.dev/install | bash -s -- --no-modify-path; then
    log_done "kiro-cli installed: $HOME/.local/bin/kiro-cli"
  else
    log_manual "kiro-cli: install failed — re-run this script"
  fi
else
  log_skip "kiro-cli: optional app is off"
fi

log_done "Phase 5 complete"

# ============================================================================
log_step "All phases complete. Open a new shell (or 'exec zsh') to start using it."

add_manual "Surfingkeys (once per browser): set 'Load settings from' to https://raw.githubusercontent.com/joresserwe/dotfiles/master/surfingkeys/config.js"

if [[ -n "${WSL_DISTRO_NAME:-}" && ! -f "$XDG_CONFIG_HOME/market-gauge/key" ]]; then
  add_manual "Market gauge (optional): run $DOTFILES_PATH/market-gauge/unlock.sh and enter the password"
fi

print_manual_steps
