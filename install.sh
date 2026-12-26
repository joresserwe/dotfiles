#!/bin/zsh
# install.sh — macOS installer for the dotfiles repo.
# Counterpart to install.linux.sh (WSL/Ubuntu). Idempotent — safe to re-run;
# a re-run pulls the repo and re-applies whatever changed.

export XDG_CACHE_HOME="${XDG_CACHE_HOME:-$HOME/.cache}"
export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
export XDG_DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
export XDG_STATE_HOME="${XDG_STATE_HOME:-$HOME/.local/state}"
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-$HOME/Library/Caches/Runtime}"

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

# -----------------------------------------------------------------------------------------------

echo "Installing Homebrew..."
brew_path=/opt/homebrew/bin
if [[ ":$PATH:" != *":$brew_path:"* ]]; then
	export PATH="$PATH:$brew_path"
fi
if command -v brew >/dev/null 2>&1; then
	echo "Homebrew already installed."
else
	# Under `curl ... | zsh` stdin is the script itself, so the Homebrew installer
	# would run non-interactively and fail its sudo check. Hand it the terminal.
	if { : </dev/tty; } 2>/dev/null; then
		/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)" </dev/tty
	else
		/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
	fi
fi
if ! command -v brew >/dev/null 2>&1; then
	echo "Homebrew install failed — fix that first, then re-run this script." >&2
	exit 1
fi
brew analytics off

# -----------------------------------------------------------------------------------------------

echo "dotfiles clone / update..."
command -v git >/dev/null 2>&1 || brew install git
if [ -d "$DOTFILES_PATH/.git" ]; then
	before_head="$(git -C "$DOTFILES_PATH" rev-parse HEAD 2>/dev/null)"
	git -C "$DOTFILES_PATH" pull --ff-only || echo "dotfiles pull skipped (offline/dirty/diverged)"
	after_head="$(git -C "$DOTFILES_PATH" rev-parse HEAD 2>/dev/null)"
	# Re-exec once when HEAD moved: zsh reads scripts incrementally, so if the
	# pull rewrote this file mid-run, execution would continue from mismatched
	# byte offsets in the new content.
	if [ "$before_head" != "$after_head" ] && [ -z "${DOTFILES_REEXEC:-}" ]; then
		echo "dotfiles updated — re-executing installer..."
		DOTFILES_REEXEC=1 exec zsh "$DOTFILES_PATH/install.sh" "$@"
	fi
else
	mkdir -p "$XDG_CONFIG_HOME"
	git clone https://github.com/joresserwe/dotfiles "$DOTFILES_PATH"
fi

source "$DOTFILES_PATH/lib/common.sh"
source "$DOTFILES_PATH/lib/apps.sh"
source "$DOTFILES_PATH/lib/menubar-app.sh"
for arg in "$@"; do
	if ! apps_parse_arg "$arg"; then
		echo "Usage: install.sh [--select]" >&2
		apps_usage >&2
		exit 1
	fi
done
apps_setup

# -----------------------------------------------------------------------------------------------

echo "Creating required directories..."
ensure_dir \
	"$XDG_CACHE_HOME" \
	"$XDG_CONFIG_HOME" \
	"$XDG_CONFIG_HOME/karabiner" \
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
	"$XDG_DATA_HOME" \
	"$XDG_STATE_HOME" \
	"$XDG_RUNTIME_DIR" \
	"$XDG_STATE_HOME/atuin/logs" \
	"$XDG_STATE_HOME/zsh" \
	"$XDG_DATA_HOME/gnupg"
chmod 700 "$XDG_RUNTIME_DIR" # XDG basedir spec requires mode 700 on the runtime dir
chmod 700 "$XDG_DATA_HOME/gnupg"
if [[ ! -e "$HOME/.atuin/data" && ! -L "$HOME/.atuin/data" ]]; then
	mkdir -p -m 700 "$XDG_DATA_HOME/atuin"
fi

# -----------------------------------------------------------------------------------------------

echo "Applying XDG environment variables..."
source "$DOTFILES_PATH/zsh/.zshenv"

# -----------------------------------------------------------------------------------------------

echo "brew install..."
# Homebrew >=6 requires explicit trust for non-official formulae before bundle
# evaluates their taps. Trust only the third-party entries this Brewfile installs.
brew trust --formula arl/arl/gitmux 2>/dev/null || true
brew trust --formula felixkratz/formulae/borders 2>/dev/null || true
brew trust --cask nikitabobko/tap/aerospace 2>/dev/null || true
launch_apps=(Karabiner-Elements AeroSpace AltTab Comet "Google Chrome" Raycast "Scroll Reverser" "Hidden Bar" macshot RustDesk Bitwarden)
new_apps=()
for app in "${launch_apps[@]}"; do
	[[ -d "/Applications/$app.app" ]] || new_apps+=("$app")
done
brew bundle install --verbose --file "$DOTFILES_PATH/brew/Brewfile"
brew bundle cleanup --file "$DOTFILES_PATH/brew/Brewfile" </dev/null || true
apps_logins

# -----------------------------------------------------------------------------------------------

echo "Installing node / java (via mise)..."
eval "$(mise activate zsh)"
mise use -g node@lts
mise use -g java@temurin-21 java@temurin-25
# mise activate hooks fire on prompt; in a non-interactive run we must add shims to PATH manually
export PATH="$XDG_DATA_HOME/mise/shims:$PATH"

export PNPM_HOME="${PNPM_HOME:-$XDG_DATA_HOME/pnpm}"
# $PNPM_HOME/bin too: pnpm >=10 places the global bin dir there and refuses
# `install -g` when it's not in PATH.
export PATH="$PNPM_HOME/bin:$PNPM_HOME:$PATH"

pnpm_global="$(pnpm list -g --depth=0 2>/dev/null || true)"
missing_pkgs=()
for package in yarn npm-check-updates @playwright/cli; do
	if grep -Fq "${package}@" <<<"$pnpm_global" || grep -Fq "$package " <<<"$pnpm_global"; then
		echo "$package is already installed."
	else
		missing_pkgs+=("$package")
	fi
done
if (( ${#missing_pkgs[@]} )); then
	echo "Installing ${missing_pkgs[*]}..."
	# </dev/null: pnpm >=10 blocks on an interactive build-approval picker
	# when a TTY is attached (see install.linux.sh Phase 3).
	CI=1 pnpm add -g "${missing_pkgs[@]}" </dev/null
	pnpm_global="$(pnpm list -g --depth=0 2>/dev/null || true)"
fi
if command -v playwright-cli >/dev/null 2>&1; then
	PLAYWRIGHT_BROWSERS_PATH="$XDG_CACHE_HOME/ms-playwright" playwright-cli install-browser chromium </dev/null
fi

# -----------------------------------------------------------------------------------------------

echo "Configuring karabiner..."
# copied (not symlinked) — the app overwrites symlinks on save.
cp "$DOTFILES_PATH/karabiner/karabiner.json" "$XDG_CONFIG_HOME/karabiner/karabiner.json"
grab_label=com.dotfiles.rustdesk-grab
grab_plist="$HOME/Library/LaunchAgents/$grab_label.plist"
mkdir -p "$HOME/Library/LaunchAgents"
if ! cmp -s "$DOTFILES_PATH/karabiner/$grab_label.plist" "$grab_plist"; then
	launchctl bootout "gui/$(id -u)/$grab_label" 2>/dev/null || true
	install -m 644 "$DOTFILES_PATH/karabiner/$grab_label.plist" "$grab_plist"
fi
if ! launchctl print "gui/$(id -u)/$grab_label" >/dev/null 2>&1; then
	launchctl bootstrap "gui/$(id -u)" "$grab_plist" \
		|| log_manual "karabiner: RustDesk key agent failed to load — re-run this script"
fi

# -----------------------------------------------------------------------------------------------

echo "Installing oh-my-zsh / powerlevel10k..."
if [ ! -d "$XDG_CONFIG_HOME/zsh/oh-my-zsh" ]; then
	# CHSH=no: macOS default shell is already zsh, and without it the installer
	# can block on an interactive [Y/n] prompt in non-interactive runs.
	ZSH="$XDG_CONFIG_HOME/zsh/oh-my-zsh" RUNZSH="no" KEEP_ZSHRC="yes" CHSH="no" \
		sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)"
else
	update_repo "$XDG_CONFIG_HOME/zsh/oh-my-zsh"
fi
create_link "$DOTFILES_PATH/zsh/.p10k.zsh" "$XDG_CONFIG_HOME/zsh/.p10k.zsh"

P10K_DIR="$XDG_CONFIG_HOME/zsh/oh-my-zsh/custom/themes/powerlevel10k"
if [ ! -d "$P10K_DIR" ]; then
	git clone --depth=1 https://github.com/joresserwe/powerlevel10k.git "$P10K_DIR"
else
	update_repo "$P10K_DIR"
fi
ZSH_AUTOSUG_DIR="$XDG_CONFIG_HOME/zsh/oh-my-zsh/custom/plugins/zsh-autosuggestions"
if [ ! -d "$ZSH_AUTOSUG_DIR" ]; then
	git clone --depth=1 https://github.com/zsh-users/zsh-autosuggestions "$ZSH_AUTOSUG_DIR"
else
	update_repo "$ZSH_AUTOSUG_DIR"
fi

# -----------------------------------------------------------------------------------------------

echo "Installing nvim config..."
NVIM_DIR="$XDG_CONFIG_HOME/nvim"
NVIM_REPO="https://github.com/joresserwe/nvim-config"
NVIM_REPO_OLD="https://github.com/joresserwe/astronvim_config"

if [ -d "$NVIM_DIR/.git" ]; then
	NVIM_REMOTE="$(git -C "$NVIM_DIR" config --get remote.origin.url 2>/dev/null || echo)"
	if [ "$NVIM_REMOTE" = "$NVIM_REPO" ] || [ "$NVIM_REMOTE" = "${NVIM_REPO}.git" ]; then
		update_repo "$NVIM_DIR"
	elif [ "$NVIM_REMOTE" = "$NVIM_REPO_OLD" ] || [ "$NVIM_REMOTE" = "${NVIM_REPO_OLD}.git" ]; then
		git -C "$NVIM_DIR" remote set-url origin "$NVIM_REPO"
		update_repo "$NVIM_DIR"
	else
		mv "$NVIM_DIR" "${NVIM_DIR}_backup_$(date +%s)"
		git clone "$NVIM_REPO" "$NVIM_DIR"
	fi
elif [ -d "$NVIM_DIR" ]; then
	mv "$NVIM_DIR" "${NVIM_DIR}_backup_$(date +%s)"
	git clone "$NVIM_REPO" "$NVIM_DIR"
else
	git clone "$NVIM_REPO" "$NVIM_DIR"
fi
git -C "$NVIM_DIR" config --local core.hooksPath "$DOTFILES_PATH/git/hooks"

# -----------------------------------------------------------------------------------------------

echo "Applying macOS defaults..."
defaults write -g ApplePressAndHoldEnabled -bool false
defaults write -g InitialKeyRepeat -int 15
defaults write -g KeyRepeat -int 2
defaults write -g "com.apple.swipescrolldirection" -int 0
defaults write -g "com.apple.trackpad.scaling" -int 2
defaults write -g AppleICUForce24HourTime -bool true
defaults write -g NSAutomaticWindowAnimationsEnabled -bool false
defaults write -g NSWindowResizeTime -float 0.001
defaults write -g QLPanelAnimationDuration -float 0
defaults write com.apple.inputmethod.Korean DeleteBy -int 1
defaults write com.apple.inputmethod.Korean InputFormat -int 3
defaults write com.apple.symbolichotkeys AppleSymbolicHotKeys -dict-add 60 \
	'<dict><key>enabled</key><true/><key>value</key><dict><key>parameters</key><array><integer>65535</integer><integer>79</integer><integer>8388608</integer></array><key>type</key><string>standard</string></dict></dict>'
# id:ascii:keycode:modifier-mask (1179648 = cmd+shift, 1441792 = ctrl+cmd+shift)
for hotkey in 28:51:20:1179648 29:51:20:1441792 30:52:21:1179648 31:52:21:1441792 184:53:23:1179648 64:65535:49:1048576 65:65535:49:1572864 233:109:46:1048576; do
	IFS=: read -r id char code mods <<<"$hotkey"
	defaults write com.apple.symbolichotkeys AppleSymbolicHotKeys -dict-add "$id" \
		"<dict><key>enabled</key><false/><key>value</key><dict><key>parameters</key><array><integer>$char</integer><integer>$code</integer><integer>$mods</integer></array><key>type</key><string>standard</string></dict></dict>"
done
/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings -u

defaults write com.apple.Accessibility ReduceMotionEnabled -int 0
defaults write com.apple.universalaccess cursorIsCustomized -bool true
defaults write com.apple.universalaccess cursorFill \
	'<dict><key>alpha</key><real>1</real><key>red</key><real>0.5818830132</real><key>green</key><real>0.2156915367</real><key>blue</key><real>1</real></dict>'
defaults write com.apple.universalaccess cursorOutline \
	'<dict><key>alpha</key><real>1</real><key>red</key><real>0.921431005</real><key>green</key><real>0.9214526415</real><key>blue</key><real>0.9214410186</real></dict>'

defaults write com.apple.dock autohide -int 1
defaults write com.apple.dock autohide-delay -float 0
defaults write com.apple.dock autohide-time-modifier -float 0.12
defaults write com.apple.dock launchanim -bool false
defaults write com.apple.dock expose-animation-duration -float 0.1
defaults write com.apple.dock tilesize -int 53
defaults write com.apple.dock mineffect -string "scale"
defaults write com.apple.dock "minimize-to-application" -int 1
defaults write com.apple.dock "mode-count" -int 36
defaults write com.apple.dock "mru-spaces" -int 0
defaults write com.apple.dock "show-recents" -int 1
defaults write com.apple.dock "wvous-br-corner" -int 4
defaults write com.apple.dock "wvous-br-modifier" -int 0
defaults write com.apple.dock "showAppExposeGestureEnabled" -int 1

# First setup only: strip every pinned app and folder (Downloads) from the Dock
# (Finder and Trash are built in and stay). The marker keeps later runs from
# undoing items pinned since.
dock_init_marker="$XDG_STATE_HOME/dotfiles/dock-initialized"
if [ ! -e "$dock_init_marker" ]; then
	defaults write com.apple.dock persistent-apps -array
	defaults write com.apple.dock persistent-others -array
	mkdir -p "$(dirname "$dock_init_marker")" && touch "$dock_init_marker"
	echo "    ok cleared pinned Dock apps and folders (first setup)"
fi
killall Dock 2>/dev/null || true

defaults write com.apple.desktopservices DSDontWriteNetworkStores true

defaults write com.apple.finder AppleShowAllFiles -bool true
defaults write com.apple.finder FXPreferredViewStyle -string clmv
defaults write com.apple.finder DisableAllAnimations -bool true
defaults write com.apple.WindowManager EnableTiledWindowMargins -bool false
defaults write com.apple.WindowManager HideDesktop -bool true
defaults write com.apple.WindowManager EnableStandardClickToShowDesktop -bool false

hiddenbar_prefs="$HOME/Library/Preferences/com.dwarvesv.minimalbar"
# pinnedSections: 1 = hidden behind the arrow, 0 = always shown
hiddenbar_pins=()
for pin in \
	app.simpledisplay:1 bobko.aerospace:0 com.apple.TextInputMenuAgent:1 com.apple.UIKitSystemApp:0 \
	com.apple.chronod:0 com.apple.controlcenter:1 com.apple.photolibraryd:0 com.apple.sharingd:0 \
	com.apple.universalcontrol:0 com.bitwarden.desktop:1 com.carriez.rustdesk:0 com.dotfiles.ai-bar:0 com.dotfiles.market-bar:0 \
	com.dotfiles.runner-bar:0 com.dotfiles.usage-bar:0 com.lwouis.alt-tab-macos:1 com.macpaw.CleanMyMac5.Menu:1 \
	com.microsoft.OneDrive-mac:1 com.objective-see.lulu.app:1 com.p5sys.jump.connect:1 \
	com.pilotmoon.scroll-reverser:1 com.raycast.macos:1 com.sw33tlie.macshot.macshot:1 \
	ru.keepcoder.Telegram:1 sandimax.Wallper:1; do
	hiddenbar_pins+=("${pin%:*}" -int "${pin##*:}")
done
if ! {
	defaults write "$hiddenbar_prefs" isAutoStart -int 1 &&
		defaults write "$hiddenbar_prefs" isShowPreferences -int 0 &&
		defaults write "$hiddenbar_prefs" numberOfSecondForAutoHide -int 10 &&
		defaults write "$hiddenbar_prefs" pinnedSections -dict-add "${hiddenbar_pins[@]}"
} 2>/dev/null && (( ${new_apps[(Ie)Hidden Bar]} )); then
	add_manual "Hidden Bar: in Preferences, turn on launch at login, set auto-hide to 10s, and hide the icons pinned in install.sh"
fi

defaults write com.pilotmoon.scroll-reverser InvertScrollingOn -int 1

sh "$DOTFILES_PATH/usage-bar/setup.sh" install \
	|| log_manual "usage bar: install failed; run sh \"$DOTFILES_PATH/usage-bar/setup.sh\" install"
if app_enabled ai-bar; then
	sh "$DOTFILES_PATH/ai-bar/setup.sh" install \
		|| log_manual "ai bar: install failed; run sh \"$DOTFILES_PATH/ai-bar/setup.sh\" install"
else
	sh "$DOTFILES_PATH/ai-bar/setup.sh" uninstall >/dev/null 2>&1 || true
fi
sh "$DOTFILES_PATH/runner-bar/setup.sh" install \
	|| log_manual "runner bar: install failed; run sh \"$DOTFILES_PATH/runner-bar/setup.sh\" install"

defaults write com.apple.assistant.support "Assistant Enabled" -bool false
defaults write com.apple.Siri VoiceTriggerUserEnabled -bool false
defaults write com.apple.Siri StatusMenuVisible -bool false
defaults write com.apple.TextInputMenu visible -bool false
defaults -currentHost write -globalDomain NSStatusItemSpacing -int 6
defaults -currentHost write -globalDomain NSStatusItemSelectionPadding -int 4
defaults -currentHost write com.apple.Spotlight MenuItemHidden -bool true
defaults -currentHost write com.apple.controlcenter Siri -int 8
defaults -currentHost write com.apple.controlcenter Spotlight -int 8
defaults -currentHost write com.apple.controlcenter Weather -int 8
defaults write com.apple.menuextra.clock IsAnalog -bool false
defaults write com.apple.menuextra.clock ShowAMPM -bool false
defaults write com.lwouis.alt-tab-macos menubarIconShown -string false
defaults write com.lwouis.alt-tab-macos holdShortcut \
	'<dict><key>secureData</key><data>YnBsaXN0MDDUAQIDBAUGBwpYJHZlcnNpb25ZJGFyY2hpdmVyVCR0b3BYJG9iamVjdHMSAAGGoF8QD05TS2V5ZWRBcmNoaXZlctEICVRyb290gAGlCwwZGhtVJG51bGzWDQ4PEBESExQVFBcUXW1vZGlmaWVyRmxhZ3NfEBtjaGFyYWN0ZXJzSWdub3JpbmdNb2RpZmllcnNWJGNsYXNzWmNoYXJhY3RlcnNXa2V5Q29kZVd2ZXJzaW9ugAOAAIAEgACAAoAAEf//EgAQAADSHB0eH1okY2xhc3NuYW1lWCRjbGFzc2VzWlNSU2hvcnRjdXSiHiBYTlNPYmplY3QIERokKTI3SUxRU1lfbHqYn6qyury+wMLExsnO097n8vUAAAAAAAABAQAAAAAAAAAhAAAAAAAAAAAAAAAAAAAA/g==</data><key>string</key><string>⌘</string></dict>'
defaults write bobko.aerospace displayStyle -string squares
# MenuBarAgent and ControlCenter keep showing hidden items until restarted.
killall ControlCenter MenuBarAgent TextInputMenuAgent 2>/dev/null || true
if (( ${new_apps[(Ie)RustDesk]} )); then
	add_manual "RustDesk: System Settings > Menu Bar > turn off RustDesk under Allow in the Menu Bar"
fi
if pmset -g ps | grep -q InternalBattery; then
	if ! pmset -g battlimit | grep -q 'chargeSocLimitSoc = 80;'; then
		add_manual "Battery: System Settings > Battery > Charge Limit > 80%"
	fi
	if [[ "$(pmset -g custom | awk '/^Battery Power/ { b = 1 } /^AC Power/ { b = 0 } b && $1 == "displaysleep" { print $2 }')" != 10 ]]; then
		sudo pmset -b displaysleep 10 \
			|| add_manual "Battery: System Settings > Battery > Options > turn display off on battery after 10 minutes"
	fi
	if [[ "$(pmset -g custom | awk '/^AC Power/ { a = 1 } a && $1 == "sleep" { print $2 }')" != 0 ]]; then
		sudo pmset -c sleep 0 \
			|| add_manual "Battery: System Settings > Battery > Options > turn on Prevent automatic sleeping on power adapter when the display is off"
	fi
fi
if app_enabled market && [[ -f "$XDG_CONFIG_HOME/market-gauge/key" ]]; then
	bash "$DOTFILES_PATH/market-gauge/unlock.sh" </dev/null \
		|| log_manual "market gauge: update failed (retry with $DOTFILES_PATH/market-gauge/unlock.sh)"
fi
if app_enabled rustdesk-lid; then
	if sh "$DOTFILES_PATH/rustdesk-lid/setup.sh" install; then
		sh "$DOTFILES_PATH/rustdesk-lid/setup-displays.sh" install \
			|| log_manual "RustDesk display agent: run sh \"$DOTFILES_PATH/rustdesk-lid/setup-displays.sh\" install"
	else
		log_manual "RustDesk lid service: installation failed; run sh \"$DOTFILES_PATH/rustdesk-lid/setup.sh\" install"
	fi
fi

# -----------------------------------------------------------------------------------------------

echo "Linking config files..."

# zsh
create_link "$DOTFILES_PATH/zsh/.zshenv" ~/.zshenv
create_link "$DOTFILES_PATH/zsh/.zshenv" "$XDG_CONFIG_HOME/zsh/.zshenv"
create_link "$DOTFILES_PATH/zsh/.zshrc" "$XDG_CONFIG_HOME/zsh/.zshrc"
create_link "$DOTFILES_PATH/zsh/.zprofile" "$XDG_CONFIG_HOME/zsh/.zprofile"
create_link "$DOTFILES_PATH/zsh/.aliases" "$XDG_CONFIG_HOME/zsh/.aliases"
if [ -L "$XDG_CONFIG_HOME/zsh/zfunc" ] && [ ! -e "$XDG_CONFIG_HOME/zsh/zfunc" ]; then
	rm "$XDG_CONFIG_HOME/zsh/zfunc"
fi
# ideavim
create_link "$DOTFILES_PATH/ideavim/mac/.ideavimrc" "$XDG_CONFIG_HOME/ideavim/ideavimrc"
create_link "$DOTFILES_PATH/vim/vimrc" "$XDG_CONFIG_HOME/vim/vimrc"
# git
create_link "$DOTFILES_PATH/git/config" "$XDG_CONFIG_HOME/git/config"
create_link "$DOTFILES_PATH/git/ignore" "$XDG_CONFIG_HOME/git/ignore"
git -C "$DOTFILES_PATH" config --local core.hooksPath git/hooks
# npm
create_link "$DOTFILES_PATH/npm/npmrc" "$XDG_CONFIG_HOME/npm/npmrc"
create_link "$DOTFILES_PATH/npm/npmrc" "$(brew --prefix)/etc/npmrc"
create_link "$DOTFILES_PATH/pnpm/config.yaml" "$XDG_CONFIG_HOME/pnpm/config.yaml"
create_link "$DOTFILES_PATH/playwright/cli.config.json" "$XDG_CONFIG_HOME/playwright/cli.config.json"
# aerospace
create_link "$DOTFILES_PATH/aerospace/aerospace.toml" "$XDG_CONFIG_HOME/aerospace/aerospace.toml"
aerospace_label=com.dotfiles.aerospace
aerospace_plist="$HOME/Library/LaunchAgents/$aerospace_label.plist"
mkdir -p "$HOME/Library/LaunchAgents"
if ! cmp -s "$DOTFILES_PATH/aerospace/$aerospace_label.plist" "$aerospace_plist"; then
	launchctl bootout "gui/$(id -u)/$aerospace_label" 2>/dev/null || true
	install -m 644 "$DOTFILES_PATH/aerospace/$aerospace_label.plist" "$aerospace_plist"
fi
if ! launchctl print "gui/$(id -u)/$aerospace_label" >/dev/null 2>&1; then
	osascript -e 'quit app "AeroSpace"' 2>/dev/null || true
	launchctl bootstrap "gui/$(id -u)" "$aerospace_plist" \
		|| log_manual "aerospace: launchd agent failed to load — re-run this script"
fi
# yazi
create_link "$DOTFILES_PATH/yazi/theme.toml" "$XDG_CONFIG_HOME/yazi/theme.toml"
yazi_config="$XDG_CONFIG_HOME/yazi/yazi.toml"
if yazi_tmp=$(mktemp "${yazi_config}.XXXXXX") &&
	sed '/^\[preview\]$/,/^\[/ {
		s/^max_width[[:space:]]*=.*/max_width       = 1920/
		s/^max_height[[:space:]]*=.*/max_height      = 1440/
	}' "$DOTFILES_PATH/yazi/yazi.toml" > "$yazi_tmp" &&
	mv -f "$yazi_tmp" "$yazi_config"; then
	log_done "yazi config: $yazi_config"
else
	[[ -z "$yazi_tmp" ]] || rm -f "$yazi_tmp"
	log_manual "yazi config setup failed: $yazi_config"
fi
create_link "$DOTFILES_PATH/yazi/keymap.toml" "$XDG_CONFIG_HOME/yazi/keymap.toml"
create_link "$DOTFILES_PATH/yazi/init.lua" "$XDG_CONFIG_HOME/yazi/init.lua"
create_link "$DOTFILES_PATH/yazi/plugins/svg-code.yazi/main.lua" "$XDG_CONFIG_HOME/yazi/plugins/svg-code.yazi/main.lua"
create_link "$DOTFILES_PATH/yazi/plugins/gdu-size.yazi/main.lua" "$XDG_CONFIG_HOME/yazi/plugins/gdu-size.yazi/main.lua"
create_link "$DOTFILES_PATH/yazi/plugins/mac-paste.yazi/main.lua" "$XDG_CONFIG_HOME/yazi/plugins/mac-paste.yazi/main.lua"
create_link "$DOTFILES_PATH/yazi/plugins/mac-copy.yazi/main.lua" "$XDG_CONFIG_HOME/yazi/plugins/mac-copy.yazi/main.lua"
for stale_yazi_plugin in win-copy.yazi win-paste.yazi win-trash.yazi; do
	rm -rf "$XDG_CONFIG_HOME/yazi/plugins/$stale_yazi_plugin"
done
ya_present=0
ya_missing=()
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
	else
		ya_missing+=("$pkg")
	fi
done
if (( ${#ya_missing[@]} )); then
	if ya pkg add "${ya_missing[@]}"; then
		log_done "yazi packages: ${ya_missing[*]}"
	else
		for pkg in "${ya_missing[@]}"; do
			if ya pkg add "$pkg"; then
				log_done "yazi package: $pkg"
			else
				log_manual "yazi package NOT installed: $pkg"
			fi
		done
	fi
fi
log_skip "yazi packages: $ya_present already in package.toml"
# atuin
create_link "$DOTFILES_PATH/atuin/config.toml" "$XDG_CONFIG_HOME/atuin/config.toml"
create_link "$DOTFILES_PATH/atuin/themes/catppuccin-mocha-mauve.toml" "$XDG_CONFIG_HOME/atuin/themes/catppuccin-mocha-mauve.toml"
# mise
create_link "$DOTFILES_PATH/mise/config.toml" "$XDG_CONFIG_HOME/mise/config.toml"
create_link "$DOTFILES_PATH/wget/wgetrc" "$XDG_CONFIG_HOME/wget/wgetrc"
# kitty
for kitty_file in "$DOTFILES_PATH"/kitty/*; do
	[ -f "$kitty_file" ] || continue
	create_link "$kitty_file" "$XDG_CONFIG_HOME/kitty/$(basename "$kitty_file")"
done
for helper in neighboring_window.py relative_resize.py split_window.py; do
	create_link "$XDG_DATA_HOME/nvim/lazy/smart-splits.nvim/kitty/$helper" "$XDG_CONFIG_HOME/kitty/$helper"
done
kitty_sessions="$XDG_STATE_HOME/kitty/sessions"
(umask 077; mkdir -p "$kitty_sessions")
if [ ! -e "$XDG_CONFIG_HOME/kitty/sessions" ]; then
	ln -s "$kitty_sessions" "$XDG_CONFIG_HOME/kitty/sessions"
fi
if [ ! -e "$XDG_CONFIG_HOME/kitty/sessions/default.kitty-session" ]; then
	(umask 077; set -C; echo launch > "$XDG_CONFIG_HOME/kitty/sessions/default.kitty-session")
fi
for raycast_script in "$DOTFILES_PATH"/raycast/scripts/*.sh; do
	raycast_name="$(basename "$raycast_script")"
	if [[ "$raycast_name" == "rustdesk-second-display.sh" ]] && ! app_enabled rustdesk-lid; then
		continue
	fi
	create_link "$raycast_script" "$XDG_CONFIG_HOME/raycast/scripts/$raycast_name"
done
ensure_dir "$HOME/Pictures/MacShot/Recording"
if (( ${new_apps[(Ie)macshot]} )); then
	add_manual "macshot: Settings > General > Settings Backup > Import Settings: $DOTFILES_PATH/macshot/settings.json, then relaunch"
	add_manual "macshot: allow Screen Recording, then in Settings turn on the macshot:// URL scheme"
	add_manual "macshot: in Settings > Capture select $HOME/Pictures/MacShot as the save folder; in Settings > Recording select $HOME/Pictures/MacShot/Recording"
	add_manual "Raycast: Settings > Extensions > Script Commands > Add Directory > $XDG_CONFIG_HOME/raycast/scripts"
fi
ensure_dir "$HOME/Library/Fonts"
cp "$DOTFILES_PATH/fonts/DotfilesSymbols.ttf" "$HOME/Library/Fonts/"
if ! grep -qs '^auth.*pam_tid\.so' /etc/pam.d/sudo_local; then
	if echo 'auth       sufficient     pam_tid.so' | sudo tee -a /etc/pam.d/sudo_local >/dev/null; then
		echo "sudo: Touch ID enabled"
	else
		add_manual "sudo Touch ID: echo 'auth sufficient pam_tid.so' | sudo tee -a /etc/pam.d/sudo_local"
	fi
fi
ensure_dir "$HOME/.local/bin"
if [ ! -x "$HOME/.local/bin/aerospace-cycle" ] \
	|| [ "$DOTFILES_PATH/aerospace/cycle.swift" -nt "$HOME/.local/bin/aerospace-cycle" ]; then
	/usr/bin/swiftc -O "$DOTFILES_PATH/aerospace/cycle.swift" -o "$HOME/.local/bin/aerospace-cycle.tmp" || exit 1
	mv -f "$HOME/.local/bin/aerospace-cycle.tmp" "$HOME/.local/bin/aerospace-cycle"
fi
monitors_label=com.dotfiles.aerospace-monitors
monitors_plist="$HOME/Library/LaunchAgents/$monitors_label.plist"
monitors_rebuilt=0
if [ ! -x "$HOME/.local/bin/aerospace-monitors" ] \
	|| [ "$DOTFILES_PATH/aerospace/monitors.swift" -nt "$HOME/.local/bin/aerospace-monitors" ]; then
	/usr/bin/swiftc -O "$DOTFILES_PATH/aerospace/monitors.swift" -o "$HOME/.local/bin/aerospace-monitors.tmp" || exit 1
	mv -f "$HOME/.local/bin/aerospace-monitors.tmp" "$HOME/.local/bin/aerospace-monitors"
	monitors_rebuilt=1
fi
if ! cmp -s "$DOTFILES_PATH/aerospace/$monitors_label.plist" "$monitors_plist"; then
	launchctl bootout "gui/$(id -u)/$monitors_label" 2>/dev/null || true
	launchd_wait_gone "gui/$(id -u)/$monitors_label"
	install -m 644 "$DOTFILES_PATH/aerospace/$monitors_label.plist" "$monitors_plist"
fi
if launchctl print "gui/$(id -u)/$monitors_label" >/dev/null 2>&1; then
	if [ "$monitors_rebuilt" = 1 ]; then
		launchctl kickstart -k "gui/$(id -u)/$monitors_label"
	fi
else
	launchctl bootstrap "gui/$(id -u)" "$monitors_plist" \
		|| log_manual "aerospace: monitor agent failed to load — re-run this script"
fi
sessions_label=com.dotfiles.aerospace-sessions
sessions_plist="$HOME/Library/LaunchAgents/$sessions_label.plist"
menubar_app_build AeroSpaceSessions "$sessions_label" "$DOTFILES_PATH/aerospace/sessions.swift" || exit 1
rm -f "$HOME/.local/bin/aerospace-sessions"
if [ "$menubar_app_rebuilt" = 1 ]; then
	tccutil reset ScreenCapture "$sessions_label" >/dev/null 2>&1 || true
fi
if ! cmp -s "$DOTFILES_PATH/aerospace/$sessions_label.plist" "$sessions_plist"; then
	launchctl bootout "gui/$(id -u)/$sessions_label" 2>/dev/null || true
	launchd_wait_gone "gui/$(id -u)/$sessions_label"
	install -m 644 "$DOTFILES_PATH/aerospace/$sessions_label.plist" "$sessions_plist"
fi
if launchctl print "gui/$(id -u)/$sessions_label" >/dev/null 2>&1; then
	if [ "$menubar_app_rebuilt" = 1 ]; then
		launchctl kickstart -k "gui/$(id -u)/$sessions_label"
	fi
else
	launchctl bootstrap "gui/$(id -u)" "$sessions_plist" \
		|| log_manual "aerospace: session picker agent failed to load — re-run this script"
fi
rd_clip_rebuilt=0
if [ ! -x "$HOME/.local/bin/rustdesk-clipboard" ] \
	|| [ "$DOTFILES_PATH/rustdesk-clipboard/clipboard.swift" -nt "$HOME/.local/bin/rustdesk-clipboard" ]; then
	/usr/bin/swiftc -O "$DOTFILES_PATH/rustdesk-clipboard/clipboard.swift" -o "$HOME/.local/bin/rustdesk-clipboard.tmp" || exit 1
	mv -f "$HOME/.local/bin/rustdesk-clipboard.tmp" "$HOME/.local/bin/rustdesk-clipboard"
	rd_clip_rebuilt=1
	add_manual "rustdesk-clipboard: to paste iPhone photos, remove any old rustdesk-clipboard entry in System Settings > Privacy & Security > Full Disk Access, add $HOME/.local/bin/rustdesk-clipboard, then run: launchctl kickstart -k gui/$(id -u)/com.dotfiles.rustdesk-clipboard"
fi
rd_clip_label=com.dotfiles.rustdesk-clipboard
rd_clip_plist="$HOME/Library/LaunchAgents/$rd_clip_label.plist"
if ! cmp -s "$DOTFILES_PATH/rustdesk-clipboard/$rd_clip_label.plist" "$rd_clip_plist"; then
	launchctl bootout "gui/$(id -u)/$rd_clip_label" 2>/dev/null || true
	install -m 644 "$DOTFILES_PATH/rustdesk-clipboard/$rd_clip_label.plist" "$rd_clip_plist"
fi
if launchctl print "gui/$(id -u)/$rd_clip_label" >/dev/null 2>&1; then
	if [ "$rd_clip_rebuilt" = 1 ]; then
		launchctl kickstart -k "gui/$(id -u)/$rd_clip_label"
	fi
else
	launchctl bootstrap "gui/$(id -u)" "$rd_clip_plist" \
		|| log_manual "rustdesk-clipboard: agent failed to load — re-run this script"
fi
create_link "$DOTFILES_PATH/aerospace/yazi-pick/yazi-pick" "$HOME/.local/bin/yazi-pick"
if [ ! -x "$HOME/.local/bin/yazi-pick-open-item" ] \
	|| [ "$DOTFILES_PATH/aerospace/yazi-pick/open-item.swift" -nt "$HOME/.local/bin/yazi-pick-open-item" ]; then
	/usr/bin/swiftc -O "$DOTFILES_PATH/aerospace/yazi-pick/open-item.swift" -o "$HOME/.local/bin/yazi-pick-open-item.tmp" || exit 1
	mv -f "$HOME/.local/bin/yazi-pick-open-item.tmp" "$HOME/.local/bin/yazi-pick-open-item"
fi
create_link "$DOTFILES_PATH/bin/term-spawn" "$HOME/.local/bin/term-spawn"
create_link "$DOTFILES_PATH/bin/diskhogs" "$HOME/.local/bin/diskhogs"
create_link "$DOTFILES_PATH/bin/memhogs" "$HOME/.local/bin/memhogs"
create_link "$DOTFILES_PATH/bin/update" "$HOME/.local/bin/update"
create_link "$DOTFILES_PATH/bin/duckdb" "$HOME/.local/bin/duckdb"
create_link "$DOTFILES_PATH/bin/jshell" "$HOME/.local/bin/jshell"
create_link "$DOTFILES_PATH/bin/playwright-cli" "$HOME/.local/bin/playwright-cli"
create_link "$DOTFILES_PATH/bin/defaults-diff" "$HOME/.local/bin/defaults-diff"
create_link "$DOTFILES_PATH/bin/tether-proxy" "$HOME/.local/bin/tether-proxy"
create_link "$DOTFILES_PATH/bin/tether-proxy-bridge" "$HOME/.local/bin/tether-proxy-bridge"
for tether_label in com.dotfiles.tether-proxy com.dotfiles.tether-proxy-router; do
	tether_plist="$HOME/Library/LaunchAgents/$tether_label.plist"
	if ! cmp -s "$DOTFILES_PATH/tether-proxy/$tether_label.plist" "$tether_plist"; then
		launchctl bootout "gui/$(id -u)/$tether_label" 2>/dev/null || true
		install -m 644 "$DOTFILES_PATH/tether-proxy/$tether_label.plist" "$tether_plist"
	fi
	if ! launchctl print "gui/$(id -u)/$tether_label" >/dev/null 2>&1; then
		launchctl bootstrap "gui/$(id -u)" "$tether_plist" \
			|| log_manual "$tether_label: agent failed to load — re-run this script"
	fi
done
if [ -x /Applications/RustDesk.app/Contents/MacOS/RustDesk ]; then
	sh "$DOTFILES_PATH/tether-proxy/setup-rustdesk.sh" install \
		|| log_manual "RustDesk tether proxy: run sh \"$DOTFILES_PATH/tether-proxy/setup-rustdesk.sh\" install"
fi
if app_enabled bitwarden; then
	create_link "$DOTFILES_PATH/bin/bwc" "$HOME/.local/bin/bwc"
	create_link "$DOTFILES_PATH/bin/bwg" "$HOME/.local/bin/bwg"
	if [ ! -x "$HOME/.local/bin/bw-touchid" ] \
		|| [ "$DOTFILES_PATH/bitwarden/touchid.swift" -nt "$HOME/.local/bin/bw-touchid" ]; then
		/usr/bin/swiftc -O "$DOTFILES_PATH/bitwarden/touchid.swift" -o "$HOME/.local/bin/bw-touchid.tmp" || exit 1
		mv -f "$HOME/.local/bin/bw-touchid.tmp" "$HOME/.local/bin/bw-touchid"
	fi
	if (( ${new_apps[(Ie)Bitwarden]} )); then
		add_manual "Bitwarden: in the app's Settings turn on Touch ID and browser integration, then Unlock with biometrics in the browser extension"
	fi
fi
rm -f "$HOME/.local/bin/bw-type"
create_link "$DOTFILES_PATH/bin/secret-type" "$HOME/.local/bin/secret-type"
create_link "$DOTFILES_PATH/bin/agent-mail" "$HOME/.local/bin/agent-mail"
create_link "$DOTFILES_PATH/bin/term-mcp" "$HOME/.local/bin/term-mcp"
create_link "$DOTFILES_PATH/bin/hangul-pty" "$HOME/.local/bin/hangul-pty"
if app_enabled codex; then
	create_link "$DOTFILES_PATH/bin/codex-task" "$HOME/.local/bin/codex-task"
fi
if app_enabled maccare; then
	create_link "$DOTFILES_PATH/bin/mac-care" "$HOME/.local/bin/mac-care"
fi
if app_enabled maccare || app_enabled guard; then
	defaults write com.objective-see.KnockKnock disableVTQueries -bool true
	defaults write com.objective-see.KnockKnock alwaysRunAsRoot -bool true
	defaults write com.objective-see.KnockKnock showTrustedItems -bool false
	defaults write com.objective-see.KnockKnock startAtLogin -bool false
	defaults write com.objective-see.KnockKnock noUpdateCheck -bool false
fi
if app_enabled guard; then
	create_link "$DOTFILES_PATH/bin/guard" "$HOME/.local/bin/guard"
	if sh "$DOTFILES_PATH/guard/setup.sh" install; then
		sh "$DOTFILES_PATH/guard/setup-agent.sh" install \
			|| log_manual "guard: analyzer failed to load; run sh \"$DOTFILES_PATH/guard/setup-agent.sh\" install"
	else
		log_manual "guard: capture service installation failed; run sh \"$DOTFILES_PATH/guard/setup.sh\" install"
	fi
	if guard_steps=$("$HOME/.local/bin/guard" steps); then
		while IFS= read -r guard_step; do
			[[ -z "$guard_step" ]] || add_manual "$guard_step"
		done <<<"$guard_steps"
	else
		log_manual "guard: could not list the remaining setup steps; run guard status"
	fi
fi

# Telegram: the macOS command bot and a settings-sync reminder.
if app_enabled telegram; then
	create_link "$DOTFILES_PATH/bin/tg-notify" "$HOME/.local/bin/tg-notify"
	create_link "$DOTFILES_PATH/bin/settings-remind" "$HOME/.local/bin/settings-remind"
	remind_label=com.dotfiles.settings-remind
	remind_plist="$HOME/Library/LaunchAgents/$remind_label.plist"
	mkdir -p "$HOME/Library/LaunchAgents" "$XDG_STATE_HOME/dotfiles"
	cat >"$remind_plist.tmp" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key><string>$remind_label</string>
	<key>ProgramArguments</key>
	<array><string>$DOTFILES_PATH/bin/settings-remind</string></array>
	<key>EnvironmentVariables</key>
	<dict>
		<key>PATH</key><string>/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
		<key>XDG_CONFIG_HOME</key><string>$XDG_CONFIG_HOME</string>
		<key>XDG_STATE_HOME</key><string>$XDG_STATE_HOME</string>
	</dict>
	<key>ProcessType</key><string>Background</string>
	<key>RunAtLoad</key><true/>
	<key>StartInterval</key><integer>21600</integer>
	<key>StandardOutPath</key><string>$XDG_STATE_HOME/dotfiles/settings-remind.log</string>
	<key>StandardErrorPath</key><string>$XDG_STATE_HOME/dotfiles/settings-remind.log</string>
</dict>
</plist>
PLIST
	if ! cmp -s "$remind_plist.tmp" "$remind_plist"; then
		launchctl bootout "gui/$(id -u)/$remind_label" 2>/dev/null || true
		chmod 644 "$remind_plist.tmp"
		mv -f "$remind_plist.tmp" "$remind_plist"
	else
		rm -f "$remind_plist.tmp"
	fi
	if ! launchctl print "gui/$(id -u)/$remind_label" >/dev/null 2>&1; then
		launchctl bootstrap "gui/$(id -u)" "$remind_plist" \
			&& echo "    ok loaded: $remind_label (monthly settings reminder)" \
			|| log_manual "settings-remind: launchd agent failed to load — re-run this script"
	fi
	if [ -f "$HOME/Library/LaunchAgents/com.dotfiles.telegram-bot.plist" ] ||
		jq -e '.mac_command_bot == true' "$XDG_CONFIG_HOME/telegram-bot/config.json" >/dev/null 2>&1; then
		python3 "$DOTFILES_PATH/telegram-bot/install-macos-agent.py" \
			|| log_manual "telegram-bot: launchd agent failed to load — re-run $DOTFILES_PATH/telegram-bot/setup.sh"
	else
		add_manual "Telegram commands: run $DOTFILES_PATH/telegram-bot/setup.sh with a dedicated Mac bot token"
	fi
fi

# -----------------------------------------------------------------------------------------------

if app_enabled codex; then
	echo "Installing / updating Codex CLI (standalone)..."
	ensure_dir "$XDG_DATA_HOME/codex"
	if grep -Fq '@openai/codex@' <<<"$pnpm_global"; then
		echo "Removing legacy pnpm Codex installation..."
		pnpm remove -g @openai/codex
		hash -r
	fi
	if command -v codex >/dev/null 2>&1 || [ -x "$HOME/.local/bin/codex" ]; then
		echo "codex CLI already installed."
	else
		curl -fsSL https://chatgpt.com/codex/install.sh | CODEX_NON_INTERACTIVE=1 sh
	fi

	echo "Configuring Codex..."
	bash "$DOTFILES_PATH/codex/install.sh"
	install_codex_web_guidance \
		|| log_manual "codex: modern-web-guidance plugin NOT installed — run 'codex login', then re-run this script"
fi

# -----------------------------------------------------------------------------------------------

echo "Configuring Claude Code..."
ensure_dir "$XDG_DATA_HOME/claude"
install_claude_settings
install_claude_mcp
configure_git_filters
create_link "$DOTFILES_PATH/claude/CLAUDE.md" "$XDG_DATA_HOME/claude/CLAUDE.md"
if [ -L "$XDG_DATA_HOME/claude/skills" ] || [ ! -e "$XDG_DATA_HOME/claude/skills" ]; then
	ln -sfn "$DOTFILES_PATH/claude/skills" "$XDG_DATA_HOME/claude/skills"
fi
# Legacy (pre-2026-07): ~/.claude was a symlink to $XDG_DATA_HOME/claude —
# through it the create_link below would clobber the XDG settings.json.
# CLAUDE_CONFIG_DIR (.zshenv) made the link obsolete; see install.linux.sh Phase 5.
if [ -L "$HOME/.claude" ]; then
	rm "$HOME/.claude"
fi
create_link "$DOTFILES_PATH/claude/settings.home.json" "$HOME/.claude/settings.json"

# Claude Code CLI — native installer (~/.local/bin/claude), self-updates afterwards.
if command -v claude >/dev/null 2>&1 || [ -x "$HOME/.local/bin/claude" ]; then
	echo "claude CLI already installed."
else
	curl -fsSL https://claude.ai/install.sh | bash
fi

# -----------------------------------------------------------------------------------------------

if app_enabled antigravity; then
	echo "Configuring Antigravity CLI (agy)..."
	install_antigravity \
		|| log_manual "agy: install or settings merge failed — re-run this script"
	create_link "$DOTFILES_PATH/antigravity/keybindings.macos.json" "$HOME/.gemini/antigravity-cli/keybindings.json"
fi
install_detected_term_mcp || true

# -----------------------------------------------------------------------------------------------

"$DOTFILES_PATH/bin/register-browser-extensions" \
	|| log_manual "Allow your terminal to access browser data, then run $DOTFILES_PATH/bin/register-browser-extensions"

for app in "${new_apps[@]}"; do
	[[ -d "/Applications/$app.app" ]] || continue
	echo "Launching $app..."
	if [[ $app == Comet ]]; then
		open -a "$app" --args --make-default-browser
	else
		open -a "$app"
	fi
done

add_manual "Surfingkeys (once per browser): set 'Load settings from' to https://raw.githubusercontent.com/joresserwe/dotfiles/master/surfingkeys/config.js"

print_manual_steps
