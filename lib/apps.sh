DOTFILES_APPS_FILE="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/apps"
DOTFILES_APPS=" "
DOTFILES_SELECT=0

apps_all() {
  printf '%s\n' codex antigravity kiro telegram bitwarden gcloud wrangler oci aws
  if [ -n "${WSL_DISTRO_NAME:-}" ]; then printf '%s\n' ai-bar market guard; fi
  if [ "$(detect_os)" = darwin ]; then printf '%s\n' ai-bar market maccare rustdesk-lid guard; fi
}

_apps_default_on() {
  case "$1" in ai-bar) return 0 ;; esac
  return 1
}

apps_describe() {
  case "$1" in
    codex) echo "Codex CLI, config, web-guidance plugin, codex-task" ;;
    antigravity) echo "Antigravity CLI (agy), settings, skills, plugin" ;;
    kiro)
      if [ -n "${WSL_DISTRO_NAME:-}" ]; then echo "Kiro CLI, image-paste X server (shared with agy)"
      else echo "Kiro CLI"; fi ;;
    telegram)
      if [ -n "${WSL_DISTRO_NAME:-}" ]; then echo "Telegram Desktop, telegram-bot + boot-notify tasks, Windows uv"
      else echo "Telegram app, macOS command bot, monthly settings reminder"; fi ;;
    bitwarden)
      if [ "$(detect_os)" = darwin ] || [ -n "${WSL_DISTRO_NAME:-}" ]; then echo "Bitwarden app + CLI, bwc / bwg"
      else echo "Bitwarden CLI, bwc / bwg"; fi ;;
    gcloud) echo "Google Cloud CLI (gcloud, gsutil, bq)" ;;
    wrangler) echo "Cloudflare Wrangler CLI (logs in right after install)" ;;
    oci) echo "Oracle Cloud CLI (logs in right after install)" ;;
    aws) echo "AWS CLI (logs in right after install)" ;;
    ai-bar)
      if [ "$(detect_os)" = darwin ]; then echo "AI usage menu bar app (Antigravity, Claude, Codex, Kiro; on by default)"
      else echo "AI usage bar & panel for zebar (Antigravity, Claude, Codex, Kiro; on by default)"; fi ;;
    market)
      if [ "$(detect_os)" = darwin ]; then echo "market gauge menu bar app (asks for its password)"
      else echo "market gauge for zebar (asks for its password)"; fi ;;
    maccare) echo "mac-care: Mole, KnockKnock, BlockBlock" ;;
    rustdesk-lid) echo "Use a 4K virtual display and keep the MacBook awake during incoming RustDesk desktop sessions" ;;
    guard)
      if [ -n "${WSL_DISTRO_NAME:-}" ]; then echo "guard: connection capture + alerts on WSL and Windows, Sysmon, block lists, osv-scanner"
      else echo "guard: connection capture + alerts, LuLu, RansomWhere, KnockKnock, BlockBlock, osv-scanner"; fi ;;
  esac
}

apps_usage() {
  echo "  --select  pick optional apps again; switched on = installed, switched off = removed"
  echo "            ($(apps_all | paste -sd' ' -))"
}

apps_parse_arg() {
  case "$1" in
    --select) DOTFILES_SELECT=1 ;;
    *) return 1 ;;
  esac
}

app_enabled() {
  case "$DOTFILES_APPS" in *" $1 "*) return 0 ;; esac
  return 1
}

apps_set() {
  if [ "$2" = on ]; then
    if ! app_enabled "$1"; then DOTFILES_APPS="$DOTFILES_APPS$1 "; fi
  else
    DOTFILES_APPS="${DOTFILES_APPS// $1 / }"
  fi
}

_apps_words() { printf '%s' "$1" | tr ',' ' '; }

_apps_pick() {
  local i=0 n
  for n in $(apps_all); do
    i=$((i + 1))
    if [ "$1" = "$i" ] || [ "$1" = "$n" ]; then
      printf '%s\n' "$n"
      return 0
    fi
  done
  return 1
}

_apps_known() {
  case "$1" in [0-9]*) return 1 ;; esac
  _apps_pick "$1" >/dev/null
}

_apps_win_home() {
  local mirror
  mirror="$(cat "${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/mirror-path" 2>/dev/null)" || return 1
  dirname "$mirror"
}

_apps_detect() {
  local win
  case "$1" in
    codex) [ -x "$HOME/.local/bin/codex" ] ;;
    antigravity) [ -x "$HOME/.local/bin/agy" ] ;;
    kiro) command -v kiro-cli >/dev/null 2>&1 || [ -x "$HOME/.local/bin/kiro-cli" ] || [ -d "/Applications/Kiro CLI.app" ] ;;
    telegram)
      if [ -d /Applications/Telegram.app ]; then return 0; fi
      win="$(_apps_win_home)" || return 1
      [ -f "$win/AppData/Roaming/Telegram Desktop/Telegram.exe" ] || [ -f "$win/AppData/Local/telegram-bot/config.json" ] ;;
    bitwarden)
      if command -v bw >/dev/null 2>&1; then return 0; fi
      [ -n "${WSL_DISTRO_NAME:-}" ] || return 1
      win="$(_apps_win_home)" || return 1
      [ -f "$win/AppData/Local/Programs/Bitwarden/Bitwarden.exe" ] || [ -f "/mnt/c/Program Files/Bitwarden/Bitwarden.exe" ] ;;
    gcloud) command -v gcloud >/dev/null 2>&1 ;;
    wrangler) command -v wrangler >/dev/null 2>&1 ;;
    oci) command -v oci >/dev/null 2>&1 ;;
    aws) command -v aws >/dev/null 2>&1 ;;
    ai-bar) return 0 ;;
    market) [ -f "${XDG_CONFIG_HOME:-$HOME/.config}/market-gauge/key" ] ;;
    maccare) [ -L "$HOME/.local/bin/mac-care" ] || command -v mole >/dev/null 2>&1 ;;
    rustdesk-lid) [ -f /Library/LaunchDaemons/com.dotfiles.rustdesk-lid.plist ] ;;
    guard) [ -f /Library/LaunchDaemons/com.dotfiles.guard-capture.plist ] || [ -f /etc/default/dotfiles-guard ] ;;
    *) return 1 ;;
  esac
}

apps_load() {
  local line n off=" "
  DOTFILES_APPS=" "
  if [ -f "$DOTFILES_APPS_FILE" ]; then
    while IFS= read -r line; do
      case "$line" in
        -*)
          if _apps_known "${line#-}"; then off="$off${line#-} "; fi ;;
        *)
          if _apps_known "$line"; then apps_set "$line" on; fi ;;
      esac
    done <"$DOTFILES_APPS_FILE"
    for n in $(apps_all); do
      if _apps_default_on "$n"; then
        case "$off" in *" $n "*) ;; *) apps_set "$n" on ;; esac
      fi
    done
    return 0
  fi
  for n in $(apps_all); do
    if _apps_default_on "$n" || _apps_detect "$n"; then apps_set "$n" on; fi
  done
  return 0
}

apps_save() {
  local n
  mkdir -p "$(dirname "$DOTFILES_APPS_FILE")"
  for n in $(apps_all); do
    if app_enabled "$n"; then printf '%s\n' "$n"
    elif _apps_default_on "$n"; then printf -- '-%s\n' "$n"; fi
  done >"$DOTFILES_APPS_FILE"
}

apps_summary() {
  local s
  s="$(printf '%s' "$DOTFILES_APPS" | sed 's/^ *//; s/ *$//')"
  printf '%s' "${s:-none}"
}

_apps_tty() { { : </dev/tty; } 2>/dev/null; }

_apps_ask() {
  local answer
  printf '    %s [y/N] ' "$1" >/dev/tty
  IFS= read -r answer </dev/tty || return 1
  case "$answer" in [yY]* | ㅛ*) return 0 ;; esac
  return 1
}

apps_prompt() {
  local answer tok n i mark orig="$DOTFILES_APPS"
  while :; do
    printf '\n\033[1;34m==> Optional apps\033[0m (type numbers to toggle, e.g. "1 3"; Enter continues; Esc or q keeps the old choice)\n' >/dev/tty
    i=0
    for n in $(apps_all); do
      i=$((i + 1))
      if app_enabled "$n"; then mark=x; else mark=' '; fi
      printf '    %d) [%s] %-12s %s\n' "$i" "$mark" "$n" "$(apps_describe "$n")" >/dev/tty
    done
    printf '    > ' >/dev/tty
    IFS= read -r answer </dev/tty || answer=""
    [ -n "$answer" ] || break
    case "$answer" in
      $'\e' | q | Q)
        DOTFILES_APPS="$orig"
        printf '    kept: %s\n' "$(apps_summary)" >/dev/tty
        break ;;
    esac
    for tok in $(_apps_words "$answer"); do
      if n="$(_apps_pick "$tok")"; then
        if app_enabled "$n"; then apps_set "$n" off; else apps_set "$n" on; fi
      else
        printf '    unknown: %s (use 1-%d or a name)\n' "$(printf '%s' "$tok" | tr -cd '[:print:]')" "$i" >/dev/tty
      fi
    done
  done
}

apps_setup() {
  local before n removed=""
  apps_load
  before="$DOTFILES_APPS"
  if { [ "$DOTFILES_SELECT" = 1 ] || [ ! -f "$DOTFILES_APPS_FILE" ]; } && _apps_tty; then
    apps_prompt
  fi
  apps_save
  export HOMEBREW_DOTFILES_APPS_FILE="$DOTFILES_APPS_FILE"
  log_step "Optional apps: $(apps_summary) (change with --select)"
  for n in $(apps_all); do
    case "$before" in *" $n "*) if ! app_enabled "$n"; then removed="$removed $n"; fi ;; esac
  done
  if [ -n "$removed" ]; then
    if _apps_tty && _apps_ask "Switched off:$removed. Also delete their data (logins, history, settings)?"; then
      apps_remove 1 "$removed"
    else
      apps_remove 0 "$removed"
    fi
  fi
  if app_enabled market; then apps_market_unlock; fi
  return 0
}

apps_market_unlock() {
  [ ! -f "${XDG_CONFIG_HOME:-$HOME/.config}/market-gauge/key" ] || return 0
  if ! _apps_tty; then
    log_manual "market gauge: locked, run $DOTFILES_PATH/market-gauge/unlock.sh in a terminal"
    return 0
  fi
  if [ "$(detect_os)" = darwin ]; then
    if ! command -v age >/dev/null 2>&1 || ! command -v gtar >/dev/null 2>&1; then
      brew install age gnu-tar || { log_manual "market gauge: could not install age and gnu-tar"; return 0; }
    fi
  elif ! command -v age >/dev/null 2>&1; then
    sudo apt-get install -y age || { sudo apt-get update -y && sudo apt-get install -y age; } \
      || { log_manual "market gauge: could not install age"; return 0; }
  fi
  log_step "market gauge: enter its password"
  if ! bash "$DOTFILES_PATH/market-gauge/unlock.sh" </dev/tty; then
    apps_set market off
    apps_save
    log_manual "market gauge: not unlocked, so it stays off (turn it on again with --select)"
  fi
}

apps_logins() {
  if app_enabled wrangler \
    && ! grep -q '^oauth_token' "${XDG_CONFIG_HOME:-$HOME/.config}/.wrangler/config/default.toml" 2>/dev/null; then
    _apps_login Cloudflare wrangler login
  fi
  if app_enabled oci; then
    local oci_cfg oci_region
    oci_cfg="$(_apps_oci_config)"
    oci_region="${OCI_CLI_REGION:-ap-tokyo-1}"
    _apps_oci_relocate
    if [ ! -f "$oci_cfg" ]; then
      mkdir -p "$(dirname "$oci_cfg")" && chmod 700 "$(dirname "$oci_cfg")"
      _apps_login "Oracle Cloud ($oci_region)" \
        oci --region "$oci_region" setup bootstrap --profile-name DEFAULT --config-location "$oci_cfg"
      _apps_oci_relocate
    fi
  fi
  if app_enabled aws; then
    local aws_cfg aws_creds aws_cache
    aws_cfg="$(_apps_aws_config)"
    aws_creds="$(_apps_aws_credentials)"
    aws_cache="$(_apps_aws_login_cache)"
    if ! grep -Eq '^[[:space:]]*(login_session|sso_start_url|aws_access_key_id)[[:space:]]*=' "$aws_cfg" "$aws_creds" 2>/dev/null; then
      mkdir -p "$(dirname "$aws_cfg")" "$(dirname "$aws_creds")" "$aws_cache" \
        && chmod 700 "$(dirname "$aws_cfg")" "$(dirname "$aws_creds")" "$aws_cache"
      AWS_CONFIG_FILE="$aws_cfg" AWS_SHARED_CREDENTIALS_FILE="$aws_creds" AWS_LOGIN_CACHE_DIRECTORY="$aws_cache" \
        _apps_login AWS aws login
    fi
  fi
  return 0
}

_apps_aws_config() {
  printf '%s\n' "${AWS_CONFIG_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/aws/config}"
}

_apps_aws_credentials() {
  printf '%s\n' "${AWS_SHARED_CREDENTIALS_FILE:-${XDG_DATA_HOME:-$HOME/.local/share}/aws/credentials}"
}

_apps_aws_login_cache() {
  printf '%s\n' "${AWS_LOGIN_CACHE_DIRECTORY:-${XDG_CACHE_HOME:-$HOME/.cache}/aws/login/cache}"
}

_apps_oci_config() {
  printf '%s\n' "${OCI_CLI_CONFIG_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/oci/config}"
}

_apps_oci_relocate() {
  local old="$HOME/.oci" cfg keys p
  [ -d "$old" ] || return 0
  cfg="$(_apps_oci_config)"
  keys="${XDG_DATA_HOME:-$HOME/.local/share}/oci"
  mkdir -p "$(dirname "$cfg")" "$keys" && chmod 700 "$(dirname "$cfg")" "$keys" || return 0
  if [ -f "$old/config" ] && [ ! -e "$cfg" ]; then mv "$old/config" "$cfg"; fi
  if [ -f "$old/oci_cli_rc" ] && [ ! -e "${OCI_CLI_RC_FILE:-$(dirname "$cfg")/oci_cli_rc}" ]; then
    mv "$old/oci_cli_rc" "${OCI_CLI_RC_FILE:-$(dirname "$cfg")/oci_cli_rc}"
  fi
  for p in "$old"/sessions/*/; do
    [ -d "$p" ] || continue
    p="$(basename "$p")"
    if [ -e "$keys/$p" ]; then
      if [ -f "$cfg" ] \
        && grep -Fq -e "$old/sessions/$p/" -e "~/.oci/sessions/$p/" "$cfg" \
        && ! grep -Fq "$keys/$p/" "$cfg"; then
        rm -rf "$keys/$p"
      else
        log_manual "oci: $keys/$p already exists, so $old/sessions/$p was left in place"
        continue
      fi
    fi
    mv "$old/sessions/$p" "$keys/$p"
    if [ -f "$cfg" ] && grep -Fq -e "$old/sessions/$p/" -e "~/.oci/sessions/$p/" "$cfg"; then
      sed -e "s|$old/sessions/$p/|$keys/$p/|g" -e "s|~/.oci/sessions/$p/|$keys/$p/|g" "$cfg" >"$cfg.tmp" \
        && mv "$cfg.tmp" "$cfg" && chmod 600 "$cfg"
    fi
  done
  rmdir "$old/sessions" 2>/dev/null || true
  if rmdir "$old" 2>/dev/null; then
    log_done "oci: moved ~/.oci to $(dirname "$cfg") and $keys"
  else
    log_manual "oci: $old still holds files that were not moved"
  fi
}

_apps_login() {
  local what="$1"
  shift
  if ! command -v "$1" >/dev/null 2>&1; then
    log_manual "$1: not installed, so not logged in (re-run this script)"
  elif ! _apps_tty; then
    log_manual "$1: not logged in, run '$*' in a terminal"
  else
    log_step "$1: log in to $what in the browser"
    "$@" </dev/tty || log_manual "$1: login failed, run '$*'"
  fi
}

apps_remove() {
  local purge="$1" n
  for n in $(_apps_words "$2"); do
    log_step "Uninstalling optional app: $n$([ "$purge" = 1 ] && printf ' (with data)')"
    apps_set "$n" off
    "_apps_remove_$n" "$purge"
  done
  _apps_clipboard_cleanup
  return 0
}

apps_filter_list() {
  awk -v on="$DOTFILES_APPS" '
    /^[[:space:]]*(#|$)/ { next }
    {
      tag = ""; out = ""
      for (i = 1; i <= NF; i++) {
        if ($i ~ /^@/) tag = substr($i, 2)
        else out = out (out == "" ? "" : " ") $i
      }
      if (tag != "") {
        keep = 0
        n = split(tag, g, ",")
        for (j = 1; j <= n; j++) if (index(on, " " g[j] " ")) keep = 1
        if (!keep) next
      }
      print out
    }' "$1"
}

winget_link_bottom() {
  local appdata="$1" program_files="$2" candidate
  for candidate in \
    "$appdata"/Microsoft/WinGet/Packages/Clement.[Bb]ottom_*/btm.exe \
    "$appdata/Microsoft/WinGet/Links/btm.exe" \
    "$appdata/Apps/bottom/bin/btm.exe" \
    "$program_files/bottom/bin/btm.exe" \
    "$program_files/bottom/btm.exe"; do
    if [[ -f "$candidate" ]]; then
      create_link "$candidate" "$HOME/.local/bin/btm.exe"
      return
    fi
  done
  log_manual "btm.exe not found — check with winget list --id Clement.bottom --exact"
}

winget_install_failed() {
  local pkg="$1" exit_code="$2" hint=""
  shift 2
  if [[ "$exit_code" == 231 ]]; then
    hint="if 0x80072ee7, check Windows DNS/VPN first; "
  fi
  log_manual "winget: $pkg (exit $exit_code) — ${hint}check installation and retry with winget install $*"
}

winget_has_package() {
  case "$1" in
    # Chrome installed outside WinGet can appear as ARP\Machine\X86\Google Chrome.
    Google.Chrome) grep -Eq '(^|[[:space:]])Google\.Chrome[[:space:]]|^Google Chrome[[:space:]]+ARP\\' ;;
    Perplexity.Comet) grep -Eq '(^|[[:space:]])Perplexity\.Comet[[:space:]]' ;;
    *) awk -v id="$1" '{ for (field=1; field<=NF; field++) if ($field == id) found=1 } END { exit !found }' ;;
  esac
}

winget_install_package() {
  local pkg="$1" src="$2" installer_type="$3" output attempt exit_code errors
  local args=(--id "$pkg" --source "$src" --no-upgrade --accept-package-agreements --accept-source-agreements)
  case "$pkg" in Perplexity.Comet|Google.Chrome) args+=(--exact) ;; esac
  [[ -z "$installer_type" ]] || args+=(--installer-type "$installer_type")
  output="$(mktemp)" || return 1
  for attempt in 1 2 3; do
    if winget.exe install "${args[@]}" </dev/null 2>&1 | tee "$output"; then
      rm -- "$output"
      log_done "winget: $pkg"
      if [[ "$pkg" == "Bitwarden.Bitwarden" ]]; then
        add_manual "Bitwarden: in Settings enable Unlock with Windows Hello, Allow browser integration (+ Require verification), short vault timeout, and clipboard clear; then enable Unlock with biometrics in the browser extension"
      fi
      return 0
    else
      exit_code=${PIPESTATUS[0]}
    fi
    # WSL truncates HRESULTs to one byte; retry only explicit network errors.
    errors="$(tr -d '\0' < "$output" | grep -aioE '0x[[:xdigit:]]{8}' || true)"
    if grep -iq '0x8a15005e' <<<"$errors"; then
      log_manual "winget: $pkg (0x8a15005e) — certificate mismatch; check the source with your network administrator"
      rm -- "$output"
      return 0
    fi
    if [[ "$attempt" == 3 ]] || ! grep -iEq '0x80072(ee7|ee2|efd|efe)' <<<"$errors"; then
      break
    fi
    log_step "winget: $pkg temporary network error — retry $attempt/2"
    sleep "$attempt"
  done
  rm -- "$output"
  winget_install_failed "$pkg" "$exit_code" "${args[@]}"
}

winget_install_packages() {
  local installed pkg src installer_type
  # --source winget omits ARP-only installs such as Chrome; --id misses some Store IDs.
  # Interop can drain the package list on stdin and emit embedded NULs.
  if ! installed="$(winget.exe list --accept-source-agreements --disable-interactivity </dev/null | tr -d '\0\r')" ||
     ! awk '/^-----+$/ { table=1; next } table && NF >= 3 { row=1 } END { exit !row }' <<<"$installed"; then
    log_manual "winget: installed list unavailable — package installation deferred; check winget list"
    return 0
  fi
  while read -r pkg src installer_type; do
    [[ -n "$pkg" ]] || continue
    src="${src:-winget}"
    if winget_has_package "$pkg" <<<"$installed"; then
      log_skip "winget: $pkg"
    else
      log_step "winget: installing $pkg (source: $src${installer_type:+, type: $installer_type})"
      winget_install_package "$pkg" "$src" "$installer_type"
    fi
  done < <(apps_filter_list "$1")
}

_apps_orphans() {
  awk -v want="$2" -v on="$DOTFILES_APPS" '
    /^[[:space:]]*(#|$)/ { next }
    {
      for (i = 2; i <= NF; i++) if ($i ~ /^@/) {
        n = split(substr($i, 2), g, ",")
        hit = 0; used = 0
        for (j = 1; j <= n; j++) {
          if (g[j] == want) hit = 1
          if (index(on, " " g[j] " ")) used = 1
        }
        if (hit && !used) print $1
      }
    }' "$1"
}

_apps_apt_remove() {
  local pkgs="" p
  command -v dpkg >/dev/null 2>&1 || return 0
  for p in $(_apps_orphans "$DOTFILES_PATH/apt/packages.txt" "$1"); do
    if dpkg -s "$p" >/dev/null 2>&1; then pkgs="$pkgs $p"; fi
  done
  [ -n "$pkgs" ] || return 0
  sudo apt-get remove --autoremove -y $pkgs || log_manual "apt: could not remove$pkgs"
}

_apps_unlink_managed() {
  [ -d "$1" ] || return 0
  find "$1" -maxdepth 3 -type l -lname "$DOTFILES_PATH/*" -exec rm -f {} + 2>/dev/null || true
}

_apps_brew_bin() {
  local b
  for b in "$(command -v brew 2>/dev/null || true)" /opt/homebrew/bin/brew /home/linuxbrew/.linuxbrew/bin/brew; do
    if [ -n "$b" ] && [ -x "$b" ]; then
      printf '%s' "$b"
      return 0
    fi
  done
  return 1
}

_apps_brew_remove() {
  local kind="$1" pkg="$2" purge="$3" b
  b="$(_apps_brew_bin)" || return 0
  "$b" list "--$kind" "$pkg" >/dev/null 2>&1 || return 0
  if [ "$kind" = cask ] && [ "$purge" = 1 ]; then
    "$b" uninstall --cask --zap "$pkg" || log_manual "brew: could not uninstall $pkg"
  else
    "$b" uninstall "--$kind" "$pkg" || log_manual "brew: could not uninstall $pkg"
  fi
}

_apps_win() {
  [ -n "${WSL_DISTRO_NAME:-}" ] || return 0
  command -v powershell.exe >/dev/null 2>&1 || return 1
  powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass \
    -File "$(wslpath -w "$DOTFILES_PATH/winget/uninstall-app.ps1")" "$@" </dev/null 2>&1 \
    | tr -d '\r' | sed 's/^/    /'
}

_apps_remove_codex() {
  local home="${CODEX_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/codex}"
  rm -f "$HOME/.local/bin/codex" "$HOME/.local/bin/codex-code-mode-host" "$HOME/.local/bin/codex-task"
  if [ "$1" = 1 ]; then
    rm -rf "$home"
    log_done "codex removed with its data: $home"
  else
    rm -rf "$home/packages"
    _apps_unlink_managed "$home"
    log_done "codex removed (kept login, history and config.toml in $home)"
  fi
}

_apps_remove_antigravity() {
  local cfg="${ANTIGRAVITY_CONFIG_DIR:-$HOME/.gemini/config}"
  if [ -d "$HOME/.local/bin" ]; then
    find "$HOME/.local/bin" -maxdepth 1 \( -name agy -o -name 'agy.*.old' \) -exec rm -f {} +
  fi
  rm -rf "${XDG_CACHE_HOME:-$HOME/.cache}/antigravity"
  if [ "$1" = 1 ]; then
    rm -rf "$HOME/.gemini/antigravity-cli" "$cfg"
    rmdir "$HOME/.gemini" 2>/dev/null || true
    log_done "agy removed with its data (~/.gemini/antigravity-cli, $cfg)"
  else
    _apps_unlink_managed "$cfg"
    log_done "agy removed (kept settings and history in ~/.gemini)"
  fi
}

_apps_remove_kiro() {
  if [ "$(detect_os)" = darwin ]; then
    _apps_brew_remove cask kiro-cli "$1"
  else
    rm -f "$HOME/.local/bin/kiro-cli" "$HOME/.local/bin/kiro-cli-chat" "$HOME/.local/bin/kiro-cli-term"
    if [ "$1" = 1 ]; then rm -rf "${XDG_DATA_HOME:-$HOME/.local/share}/kiro-cli"; fi
  fi
  log_done "kiro-cli removed"
}

_apps_remove_telegram() {
  local ids data=""
  if [ "$(detect_os)" = darwin ]; then
    _apps_brew_remove cask telegram "$1"
    launchctl bootout "gui/$(id -u)/com.dotfiles.telegram-bot" 2>/dev/null || true
    launchctl bootout "gui/$(id -u)/com.dotfiles.settings-remind" 2>/dev/null || true
    rm -f "$HOME/Library/LaunchAgents/com.dotfiles.telegram-bot.plist" \
      "$HOME/Library/LaunchAgents/com.dotfiles.settings-remind.plist" \
      "$HOME/.local/bin/tg-notify" "$HOME/.local/bin/settings-remind"
    [ "$1" = 1 ] && rm -rf "${XDG_CONFIG_HOME:-$HOME/.config}/telegram-bot"
    [ "$1" = 1 ] && rm -rf "${XDG_STATE_HOME:-$HOME/.local/state}/telegram-bot"
    log_done "Telegram removed (app, macOS bot, settings reminder)"
    return 0
  fi
  [ -n "${WSL_DISTRO_NAME:-}" ] || return 0
  ids="$(_apps_orphans "$DOTFILES_PATH/winget/packages.txt" telegram | paste -sd, -)"
  if [ "$1" = 1 ]; then
    data='%LOCALAPPDATA%\telegram-bot,%APPDATA%\Telegram Desktop'
    rm -rf "${XDG_RUNTIME_DIR:-/tmp}/telegram-bot"
  fi
  if _apps_win -Tasks 'telegram-bot,telegram-boot-notify' \
      -KillCommandLine 'telegram-bot\\(bot\.py|launch\.ps1)' -KillName Telegram \
      -Packages "$ids" -Remove "$data"; then
    log_done "telegram removed (tasks, bot, $ids)"
  else
    log_manual "telegram: some Windows parts were not removed (see above); re-run from an elevated terminal"
  fi
}

_apps_remove_bitwarden() {
  local ids data=""
  if [ "$1" = 1 ] && [ -x "$HOME/.local/bin/bw-touchid" ]; then
    "$HOME/.local/bin/bw-touchid" delete || true
  fi
  rm -f "$HOME/.local/bin/bwc" "$HOME/.local/bin/bwg" "$HOME/.local/bin/bw-touchid"
  _apps_brew_remove formula bitwarden-cli "$1"
  if [ "$(detect_os)" = darwin ]; then
    _apps_brew_remove cask bitwarden "$1"
  fi
  if [ "$1" = 1 ]; then
    rm -rf "${XDG_CONFIG_HOME:-$HOME/.config}/Bitwarden CLI" "$HOME/Library/Application Support/Bitwarden CLI"
  fi
  if [ -n "${WSL_DISTRO_NAME:-}" ]; then
    ids="$(_apps_orphans "$DOTFILES_PATH/winget/packages.txt" bitwarden | paste -sd, -)"
    if [ "$1" = 1 ]; then
      data='%APPDATA%\Bitwarden,%LOCALAPPDATA%\bitwarden-updater'
    fi
    if _apps_win -KillName Bitwarden -Packages "$ids" -Remove "$data"; then
      log_done "bitwarden removed (CLI, $ids)"
    else
      log_manual "bitwarden: some Windows parts were not removed (see above); re-run from an elevated terminal"
    fi
    return 0
  fi
  log_done "bitwarden removed"
}

_apps_remove_gcloud() {
  _apps_brew_remove cask gcloud-cli "$1"
  if [ "$1" = 1 ]; then rm -rf "${CLOUDSDK_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/gcloud}"; fi
  log_done "gcloud removed"
}

_apps_remove_wrangler() {
  if [ "$1" = 1 ] && command -v wrangler >/dev/null 2>&1; then wrangler logout </dev/null || true; fi
  _apps_brew_remove formula wrangler "$1"
  if [ "$1" = 1 ]; then rm -rf "${XDG_CONFIG_HOME:-$HOME/.config}/.wrangler" "${XDG_STATE_HOME:-$HOME/.local/state}/wrangler"; fi
  log_done "wrangler removed"
}

_apps_remove_oci() {
  _apps_brew_remove formula oci-cli "$1"
  if [ "$1" = 1 ]; then
    rm -rf "$HOME/.oci" "$(dirname "$(_apps_oci_config)")" "${XDG_DATA_HOME:-$HOME/.local/share}/oci"
  fi
  log_done "oci removed$([ "$1" = 1 ] && printf ' (its API key stays registered in the Oracle Cloud console)')"
}

_apps_remove_aws() {
  if [ "$1" = 1 ] && command -v aws >/dev/null 2>&1; then
    AWS_CONFIG_FILE="$(_apps_aws_config)" \
    AWS_SHARED_CREDENTIALS_FILE="$(_apps_aws_credentials)" \
    AWS_LOGIN_CACHE_DIRECTORY="$(_apps_aws_login_cache)" \
      aws logout --all </dev/null || true
  fi
  _apps_brew_remove formula awscli "$1"
  if [ "$1" = 1 ]; then
    rm -rf "$HOME/.aws" \
      "$(dirname "$(_apps_aws_config)")" \
      "$(dirname "$(_apps_aws_credentials)")" \
      "$(_apps_aws_login_cache)" \
      "${XDG_CACHE_HOME:-$HOME/.cache}/aws"
  fi
  log_done "aws removed"
}

_apps_remove_ai-bar() {
  local win
  if [ "$(detect_os)" = darwin ]; then
    if [ -f "$DOTFILES_PATH/ai-bar/setup.sh" ]; then
      sh "$DOTFILES_PATH/ai-bar/setup.sh" uninstall \
        || log_manual "ai bar: uninstall failed; run sh \"$DOTFILES_PATH/ai-bar/setup.sh\" uninstall"
    fi
    _apps_brew_remove cask codexbar "$1"
    if [ "$1" = 1 ]; then
      rm -rf "${XDG_CONFIG_HOME:-$HOME/.config}/ai-bar" "${XDG_CACHE_HOME:-$HOME/.cache}/ai-bar"
    fi
    log_done "ai-bar removed (menu bar app, CodexBar)"
    return 0
  fi
  rm -f "$HOME/.local/bin/codexbar"
  rm -rf "${XDG_DATA_HOME:-$HOME/.local/share}/codexbar"
  if [ "$1" = 1 ]; then
    rm -rf "${XDG_CACHE_HOME:-$HOME/.cache}/ai-bar"
    if win="$(_apps_win_home)"; then
      rm -rf "$win/AppData/Local/ai-bar"
    fi
  fi
  if [ -f "$DOTFILES_PATH/wsl/sync-mirror.sh" ]; then
    bash "$DOTFILES_PATH/wsl/sync-mirror.sh" || true
  fi
  log_done "ai-bar removed (CodexBarCLI, zebar widget disabled)"
}

_apps_remove_market() {
  if [ -f "$DOTFILES_PATH/market-gauge/disable.sh" ]; then
    bash "$DOTFILES_PATH/market-gauge/disable.sh" --yes </dev/null \
      || log_manual "market gauge: disable.sh failed (see above)"
  fi
  rm -rf "${XDG_DATA_HOME:-$HOME/.local/share}/market-gauge" "${XDG_STATE_HOME:-$HOME/.local/state}/market-gauge"
  _apps_apt_remove market
  log_done "market gauge removed"
}

_apps_remove_maccare() {
  local c
  rm -f "$HOME/.local/bin/mac-care"
  _apps_brew_remove formula mole "$1"
  if ! app_enabled guard; then
    for c in knockknock blockblock; do _apps_brew_remove cask "$c" "$1"; done
  fi
  if [ "$1" = 1 ]; then
    rm -rf "$HOME/.config/mole" "$HOME/.cache/mole" \
      "$HOME/Library/Logs/mole" "${XDG_STATE_HOME:-$HOME/.local/state}/mac-care"
  fi
  log_done "mac-care removed (Mole, KnockKnock, BlockBlock)"
}

_apps_remove_rustdesk-lid() {
  sh "$DOTFILES_PATH/rustdesk-lid/setup-displays.sh" uninstall || return 1
  rm -f "${XDG_CONFIG_HOME:-$HOME/.config}/raycast/scripts/rustdesk-second-display.sh"
  sh "$DOTFILES_PATH/rustdesk-lid/setup.sh" uninstall \
    || log_manual "RustDesk lid service: removal failed; run sh \"$DOTFILES_PATH/rustdesk-lid/setup.sh\" uninstall"
}

_apps_remove_guard_wsl() {
  local ids purge=() flag=()
  if [ "$1" = 1 ]; then purge=(-Purge) flag=(--purge); fi
  systemctl --user disable --now dotfiles-guard.service >/dev/null 2>&1 || true
  rm -f "${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/dotfiles-guard.service" "$HOME/.local/bin/guard"
  systemctl --user daemon-reload >/dev/null 2>&1 || true
  sh "$DOTFILES_PATH/guard/winos/setup.sh" uninstall "${flag[@]}" \
    || log_manual "guard: capture service removal failed; run sh \"$DOTFILES_PATH/guard/winos/setup.sh\" uninstall"
  if command -v powershell.exe >/dev/null 2>&1; then
    powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass \
      -File "$(wslpath -w "$DOTFILES_PATH/guard/winos/setup.ps1")" uninstall "${purge[@]}" </dev/null 2>&1 \
      | tr -d '\r' | sed 's/^/    /'
    if [ "${PIPESTATUS[0]}" != 0 ]; then
      log_manual "guard: the Windows side was not removed; re-run from an elevated terminal"
    fi
  fi
  ids="$(_apps_orphans "$DOTFILES_PATH/winget/packages.txt" guard | paste -sd, -)"
  if [ -n "$ids" ]; then _apps_win -Packages "$ids" || log_manual "guard: winget could not remove $ids"; fi
  _apps_brew_remove formula osv-scanner "$1"
  _apps_apt_remove guard
  if [ "$1" = 1 ]; then
    rm -rf "${XDG_STATE_HOME:-$HOME/.local/state}/guard" "${XDG_CACHE_HOME:-$HOME/.cache}/guard-osv" \
      "$HOME/Documents/aaa-records"
  fi
  log_done "guard removed (WSL capture services and analyzer, Windows analyzer, Sysmon, firewall block list)"
}

_apps_remove_guard() {
  local c
  if [ -n "${WSL_DISTRO_NAME:-}" ]; then
    _apps_remove_guard_wsl "$1"
    return 0
  fi
  sh "$DOTFILES_PATH/guard/setup-agent.sh" uninstall || true
  if [ "$1" = 1 ]; then
    sh "$DOTFILES_PATH/guard/setup.sh" uninstall --purge
  else
    sh "$DOTFILES_PATH/guard/setup.sh" uninstall
  fi || log_manual "guard: capture service removal failed; run sh \"$DOTFILES_PATH/guard/setup.sh\" uninstall"
  rm -f "$HOME/.local/bin/guard"
  _apps_brew_remove formula osv-scanner "$1"
  for c in lulu ransomwhere; do _apps_brew_remove cask "$c" "$1"; done
  if ! app_enabled maccare; then
    for c in knockknock blockblock; do _apps_brew_remove cask "$c" "$1"; done
  fi
  if [ "$1" = 1 ]; then
    rm -rf "${XDG_STATE_HOME:-$HOME/.local/state}/guard" "${XDG_CACHE_HOME:-$HOME/.cache}/guard-osv" \
      "$HOME/Documents/aaa-records"
  fi
  log_done "guard removed (capture service, analyzer, LuLu, RansomWhere, osv-scanner)"
}

_apps_clipboard_cleanup() {
  [ -n "${WSL_DISTRO_NAME:-}" ] || return 0
  if app_enabled kiro || app_enabled antigravity; then return 0; fi
  rm -f "$HOME/.local/bin/wsl-clipboard-paste"
  if [ -d /run/systemd/system ]; then
    systemctl --user disable --now kiro-clipboard-xvfb.service >/dev/null 2>&1 || true
    rm -f "${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/kiro-clipboard-xvfb.service"
    systemctl --user daemon-reload >/dev/null 2>&1 || true
  fi
  _apps_apt_remove kiro
  return 0
}
