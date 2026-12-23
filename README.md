<h1 align="center">~/.dotfiles</h1>

<p align="center">
  <em>macOS + WSL2 dev environment &mdash; XDG layout, one-command bootstrap</em>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-Apple%20Silicon-black?logo=apple&logoColor=white" alt="macOS">
  <img src="https://img.shields.io/badge/WSL2-Ubuntu-E95420?logo=ubuntu&logoColor=white" alt="WSL2 Ubuntu">
  <img src="https://img.shields.io/badge/Shell-Zsh-informational?logo=gnubash&logoColor=white" alt="Zsh">
  <img src="https://img.shields.io/badge/Editor-Neovim-green?logo=neovim&logoColor=white" alt="Neovim">
  <img src="https://img.shields.io/badge/Theme-Catppuccin%20Mocha-cba6f7?logo=catppuccin&logoColor=white" alt="Catppuccin Mocha">
</p>

<p align="center">
  <a href="#stack">Stack</a> &middot;
  <a href="#setup">Setup</a> &middot;
  <a href="#layout">Layout</a> &middot;
  <a href="#ai-agents">AI agents</a> &middot;
  <a href="#extras">Extras</a> &middot;
  <a href="#notes">Notes</a>
</p>

---

## Stack

| Category | Tools |
|:--|:--|
| **Shell** | `zsh` `oh-my-zsh` `powerlevel10k` `fzf` `ripgrep` `fd` `zoxide` `atuin` `eza` `bat` |
| **Terminal** | macOS: `kitty` (workspaces, splits, Git status bar) &middot; WinOS: `Windows Terminal` + `tmux` |
| **Editor** | `neovim` (AstroNvim) &middot; `ideavim` |
| **Browsers** | Both macOS and Windows install Perplexity Comet and Google Chrome regardless of optional app choices. |
| **Files** | `yazi` &mdash; smart-enter, archive extract/compress, WSL `winopen` openers |
| **Window manager** | macOS: `aerospace` &middot; WinOS: `glazewm` + `zebar` + `tacky-borders` |
| **Menu bar** | macOS: `usage-bar` (CPU/RAM/GPU; click for the zebar system activity and process panel) &middot; optional: `market-bar` (market gauge) |
| **Keyboard** | macOS: `karabiner` (Right Option &rarr; Hyper, Caps Lock &rarr; Ctrl) &middot; WinOS: `AutoHotkey` (`winkey.ahk`: Hyper layer, window jump) |
| **Dev** | `git` `lazygit` `mise` `pnpm` `claude code` &middot; optional: `codex` `antigravity cli` `kiro cli` `bitwarden` (app + CLI) `gcloud` `wrangler` `oci` `aws` |
| **Utility** | macOS: `raycast` `macshot` (`Alt+Shift+S` region capture, `Alt+Shift+R` screen recording; built-in `Cmd+Shift+3/4/5` turned off) `wallpaperkiller` &middot; optional: `mac-care` (Mole, KnockKnock, BlockBlock; `clean` also drops dead startup items and the privacy permissions of removed apps), `guard` (per-process connection capture with threat-list, beacon and decoy-file alerts, watches its own tools and the startup items, weekly Telegram summary and `/guard` bot command; LuLu, RansomWhere, KnockKnock, BlockBlock, osv-scanner) &middot; WinOS: `Flow Launcher` `ShareX` &middot; optional: `guard` (same alerts as macOS for both halves of the PC. WSL: eBPF connection tracer, DNS capture, nftables block list, osv-scanner. Windows: built-in Sysmon, firewall block list, five Defender attack-surface-reduction rules. Alerts arrive as Windows toasts, and on Telegram with `/guard` where the bot is on) |
| **Browser** | `surfingkeys` |

<details>
<summary><b>Inactive</b> &mdash; configs kept, not in use</summary>

| Tool | Note |
|:--|:--|
| `yabai` / `skhd` | Replaced by aerospace |

</details>

### Highlights

- **RustDesk closed-lid sessions on macOS** &mdash; Select `rustdesk-lid` in `zsh install.sh --select` to install the service. Deselect it in the same menu to remove it. While an incoming desktop session is active, the Mac can stay awake with the lid closed. Normal sleep returns five minutes after the last disconnect, so a dropped session can reconnect in that window. Keep RustDesk’s incoming-session keep-awake setting enabled. If you already set `pmset disablesleep 1` manually, run `sh rustdesk-lid/setup.sh install --adopt` during a connection to hand that override to the service. To reach a sleeping Mac, send magic packets to its IP on UDP port 9: the service wakes the Mac fully and keeps it awake for three minutes, lid closed included, so RustDesk can connect. A Mac on Wi-Fi ignores broadcast magic packets while asleep, so a router's WOL menu does not work; send them unicast instead. Set the Mac's Private Wi-Fi Address to Fixed or Off and reserve its IP in the router. To wake it from outside, forward a UDP port on the router to the Mac's port 9 and point a phone WOL app at it.
- **RustDesk on a 16:9 monitor** &mdash; Enabling `rustdesk-lid` also installs [SimpleDisplay](https://github.com/SamuelRioTz/SimpleDisplay/releases) and a per-user display agent. If the lid service is already installed, run `sh rustdesk-lid/setup-displays.sh install`. Leave SimpleDisplay’s launch-at-login setting off. An incoming desktop session activates `RustDesk 16x9` as the primary display. Select that display in the client. Opening the lid adds the built-in screen as an extended desktop. Raycast’s **Toggle RustDesk Second Display** adds a second virtual desktop on demand and keeps its preset when switched off. After the last disconnect, the agent turns off the remote desktops and restores the previous local main display when available: at once with the lid open, five minutes later with it closed so a dropped session reconnects to the same desktops. If the closed Mac sleeps first, cleanup resumes after wake. SimpleDisplay can disable a virtual display while another display is active. If the last virtual display must be removed on a closed Mac, the agent remembers its resolution and Retina scale for the next connection. A first-time display defaults to a 1920×1080 workspace at 3840×2160 Retina resolution.
- **MacShot on macOS** &mdash; To update [the saved settings](macshot/settings.json), use Settings → General → Settings Backup → Export Settings and overwrite that file. On a new Mac, import it from the same panel and relaunch. Select `~/Pictures/MacShot` in Capture and `~/Pictures/MacShot/Recording` in Recording. The installer creates both folders.
- **kitty on macOS** &mdash; `Ctrl+A ?` shows the keys, `Ctrl+A p` selects a workspace, and `Ctrl+A a` opens the Claude shortcuts.
- **Fuzzy finders** &mdash; `ff` files &middot; `f/` grep &middot; `fz` dirs &middot; `fh` history &middot; `fa` aliases
- **Catppuccin Mocha** across terminal, editor, and tools

## Setup

### macOS

```bash
curl -fsSL https://raw.githubusercontent.com/joresserwe/dotfiles/master/install.sh | zsh
```

Creates XDG directories, installs Homebrew and the `Brewfile`, sets up Node (mise + pnpm), clones oh-my-zsh / powerlevel10k / AstroNvim, then applies symlinks and macOS defaults.

#### Tethering proxy on macOS

Run `tp status` to check Wi-Fi, RustDesk and automatic detection. The user LaunchAgent checks the Wi-Fi router every 10 seconds. On the iPhone hotspot (`172.20.10.1`) it looks for the shared SOCKS and HTTP ports, normally `9876` and `9877`. When the hotspot or proxy disappears, it restores the settings it owns. Existing proxies and subsequent manual edits are preserved.

If `tp status` shows `Tether: CONNECTED` and a phone port is `UNREACHABLE`, check the proxy app on the phone or reconnect to the hotspot. Status tests TCP reachability on the selected ports (the defaults when idle) without changing settings. It skips these checks on other Wi-Fi networks and while paused.

| Command | Effect |
| --- | --- |
| `tp off` | Restore direct use and pause automatic detection across reconnects and logins. Use this when you have enough hotspot data. |
| `tp auto` | Resume detection and check the current network now. The Mac cannot read your carrier's remaining allowance. |
| `tp on` | Resume detection. Enable the proxy only when the hotspot and its ports are available. An explicit `tp on HOST SOCKS_PORT HTTP_PORT` overrides detection. |
| `tp` | Toggle between on and paused. |

The installer links the commands in `~/.local/bin` and loads `com.dotfiles.tether-proxy`. The shell reads its endpoint from `$XDG_STATE_HOME/dotfiles/tether-proxy`. If RustDesk is installed, `sh tether-proxy/setup-rustdesk.sh install` installs or updates a socket-activated helper with administrator authorization. It only handles the installing user's RustDesk proxy and checks the requested endpoint against the active gateway and macOS proxy settings. It leaves existing RustDesk proxies alone. With RustDesk running, use `tp off` before `sh tether-proxy/setup-rustdesk.sh uninstall` to remove the helper.

An open RustDesk client can retain the previous proxy. After a change, the user agent waits for an idle background window with no active network sockets before asking it to quit and reopening it in the background. It leaves the server running. `tp status` shows when a window refresh is pending. If you close the window yourself, it stays closed.

##### Claude Code across network switches

A running process keeps the proxy variables it started with. On macOS the `claude` shell function therefore sets `HTTPS_PROXY` to a fixed local router, `127.0.0.1:10819`, run by the LaunchAgent `com.dotfiles.tether-proxy-router`. The router reads the `tp` state for every connection and uses the phone proxy or connects directly. When the state or the Mac's address changes, it closes the old connections so that Claude reconnects on the new network. A request in progress during a switch can be interrupted and retried.

A custom `HTTPS_PROXY` is kept. If the router is not running, `claude` starts with the shell's current proxy settings. Sessions started before the router was installed need one last restart.

##### Keeping the iPhone proxy running in iSH

If you use iSH with a foreground Python proxy in `~/tether.sh`, run `tp ish | pbcopy` on the Mac. Paste the copied installer into iSH once. It creates `~/tether-guard.py` without replacing an existing file or starting the proxy. Stop the original proxy with Ctrl+C before starting the guard.

Run `python3 ~/tether-guard.py --location` in iSH, grant location access, and wait for `iSH location active` before switching apps. This uses [iSH background location updates](https://github.com/ish-app/ish/wiki/Running-in-background) and discards the coordinates. It can increase battery use. Ctrl+C stops the guard, the proxy it started, and its location reader.

With `--location`, the guard keeps one reader across proxy restarts. It skips the original three-line `cat /dev/location`, `loc=$!`, and `trap` block in memory and leaves the rest of `~/tether.sh` unchanged. For other location setups, omit `--location` to run the entire original script. The guard restarts the proxy only when Python logs a bad file descriptor while accepting connections on stderr. It stops after three rapid retries. It cannot run while iOS suspends or terminates iSH. Check `tp status` on the Mac after switching apps.

##### Updating an existing iSH shortcut

Use this update if your iSH login profile starts `~/tp-button.py` and your shortcut sends a POST to `http://127.0.0.1:19876/<key>`. [Long terminal pastes can be truncated in iSH](https://github.com/ish-app/ish/issues/2092). Read the installer from the clipboard as a file instead.

1. Cancel any partial paste with Ctrl+C in iSH. On the Mac, run `tp ish-button | pbcopy` and then `tp ish-button | shasum -a 256`.
2. In iSH, **type** `cat /dev/clipboard > ~/tp.i && sha256sum ~/tp.i` and allow clipboard access. Copying the command would replace the installer. If Universal Clipboard is unavailable, save `tp ish-button > ~/Downloads/tp-ish-update.txt` on the Mac and transfer that file to the iSH home directory as `tp.i` instead.
3. When the hashes match, run `sh ~/tp.i`. Wait for `Installed`. The installer updates `~/tether-guard.py` and `~/tp-button.py`, saving a `.bak` copy of each changed file. It leaves `~/tether.sh`, `~/.tp-key`, the shortcut URL, the profile and the running proxy unchanged.
4. When ready to interrupt the connection, force-quit iSH once and run the same shortcut. Keep the shortcut's **Open iSH → Wait 3 seconds → POST** sequence.

The button reopens its local listener after a failed accept or a long pause. On a tap, it checks HTTP CONNECT on port 9877 and a SOCKS5 greeting on port 9876 entirely within the phone. It stops a healthy proxy it started, restarts an unresponsive one, or starts a new one if idle. A start or recovery notification confirms both local protocols.

While the shortcut's proxy runs, `--renew-location` replaces only its own `/dev/location` reader every ten minutes. Coordinates go to `/dev/null`. This is an experiment for repeated disconnects near fifteen minutes. [iOS may pause location updates](https://developer.apple.com/documentation/corelocation/cllocationmanager/pauseslocationupdatesautomatically) and can still suspend iSH. Renewing may increase battery use. If the shortcut cannot connect, open iSH and retry. To roll back, restore each saved file with `cp ~/tp-button.py.bak ~/tp-button.py` and, if present, `cp ~/tether-guard.py.bak ~/tether-guard.py`, then restart iSH.

### WSL2 / Ubuntu

```bash
git clone https://github.com/joresserwe/dotfiles ~/.config/.dotfiles
~/.config/.dotfiles/install.linux.sh            # --full (default) or --light, --select
```

Reproduces the macOS CLI environment with **apt + Homebrew on Linux**; macOS-only entries are skipped by `if OS.mac?` guards in the shared `Brewfile`. Every phase is idempotent.

| Phase | What |
|:--|:--|
| **0** | XDG dirs, apt base packages, Homebrew on Linux |
| **1** | zsh + oh-my-zsh + powerlevel10k + zsh-autosuggestions, `chsh` |
| **2** | `brew bundle` (Linux subset) + tmux / git / atuin / yazi configs |
| **3** | mise + Node LTS + global pnpm packages |
| **4** | AstroNvim |
| **5** | Claude Code, plus Codex, Antigravity CLI (`agy`) and Kiro CLI when selected: settings, rules, hooks, and skills |

**Profiles** &mdash; `--full` keeps hardware-rendered Zebar effects and CLI animations. `--light` is for GPU-less PCs, VMs, and RDP hosts: reduced Zebar / Windows Terminal effects, no tacky-borders, and animations off in `agy`, `codex`, and `claude`. The choice is stored in `$XDG_STATE_HOME/dotfiles/profile` and reused on flagless runs.

**Optional apps** &mdash; `codex`, `antigravity`, `kiro`, `telegram` (app + macOS command bot / WSL bot; use separate BotFather tokens), `bitwarden`, `gcloud`, `wrangler`, `oci`, `aws`, on macOS `maccare` and `rustdesk-lid`, and on WSL and macOS `ai-bar` (on by default), `market`, and `guard`. Both installers ask once on the first run (`ai-bar` and apps already on the PC start checked, the rest off) and store the answer in `$XDG_STATE_HOME/dotfiles/apps`. Re-run with `--select` to change it: an app switched on is installed in that run, one switched off is uninstalled (you are asked whether its logins/history go too). `market` asks for its password right after the menu; `wrangler`, `oci`, and `aws` run their browser login (`wrangler login`, `oci setup bootstrap`, `aws login`) right after `brew bundle` when they are not logged in yet. Package lists tag optional entries with `@app` (`apt/packages.txt`, `winget/packages.txt`); the `Brewfile` reads the same file.

### Windows host

Run once on a fresh PC, **before** WSL exists (self-elevates via UAC):

```powershell
irm https://raw.githubusercontent.com/joresserwe/dotfiles/master/bootstrap.windows.ps1 | iex
```

| Step | What |
|:--|:--|
| **WSL platform** | Enables `Microsoft-Windows-Subsystem-Linux` + `VirtualMachinePlatform`, installs WSL from the Store, queues Ubuntu. Reboot afterwards. |
| **Fonts** | Per-user install of [0xProto Nerd Font](https://github.com/ryanoasis/nerd-fonts/releases) (primary), [Sarasa Term K](https://github.com/be5invis/Sarasa-Gothic/releases) (Korean fallback, OFL-1.1), and [codicon](https://unpkg.com/@vscode/codicons/dist/codicon.ttf) (Claude Code TUI glyphs). Installed families are skipped; `-RefreshFonts` forces an update. |
| **Registry** | Runs `winget/registry.ps1` elevated so the HKLM Scancode Map (CapsLock &rarr; Ctrl, LWin &rarr; F13) lands. `winkey.ahk` and the glazewm Hyper chain depend on it. |

After the reboot, `wsl --install -d Ubuntu`, then run `install.linux.sh` from a terminal started **as Administrator**: the RunLevel=Highest scheduled tasks (glazewm, winkey, tacky-borders) are registered through WSL interop and inherit that token.

Selecting `bitwarden` in `install.linux.sh --select` installs the Windows desktop app through WinGet and the `bw` CLI in WSL through Homebrew.

Windows setup checks the installed WinGet list once and defers package installs if that lookup fails. It uses `--no-upgrade`, retries transient network errors at most twice, and reports certificate failures without retrying. Use `update winget` for upgrades.

On WSL, setup installs [1Remote](https://github.com/1Remote/1Remote/releases) from the stable self-contained x64 ZIP after verifying its SHA-256 digest. Existing Store and other detected installations are left alone. To install just 1Remote from the repo root, run `bash winget/1remote.sh`. It prefers an existing GitHub CLI login for release metadata. Close 1Remote before running `update` or `update 1remote`; only the dotfiles-managed executable in `%LOCALAPPDATA%\Programs\1Remote` is replaced, not profiles or databases.

Windows setup hides all desktop icons, including the Recycle Bin. `winkey.ahk` keeps them hidden across display changes, session reconnects, unlocks, and Explorer restarts. Desktop files and shortcuts remain available in File Explorer.

Still manual: set the Windows Terminal default profile to `wsl.exe -d Ubuntu`. The clipboard needs no setup: tmux uses OSC 52, and `_dotfiles_copy` falls back to `win32yank.exe`, then `clip.exe`.

`fonts/DotfilesSymbols.ttf` is installed by `install.sh` / `install.linux.sh`. Its glyphs overflow the right cell edge, so follow each with a space: U+10F100 check, U+10F101 ellipsis, U+10F102 dot. Rebuild with `fonts/build.py`.

## Layout

- **One repo for both OSes.** Differences are inline branches (`case $OSTYPE`, `if OS.mac?`), not `darwin/` / `linux/` folders.
- **Git hooks.** `git/hooks` is `core.hooksPath` for this repo and the nvim config: `pre-commit` runs gitleaks, `commit-msg` enforces the one-line verb convention in `skills/commit/SKILL.md` (`--no-verify` skips both).
- **Links are owned by the installers.** Every symlink is a `create_link` call in `install.sh` / `install.linux.sh`; `lib/common.sh` (sourced, mode 644) holds the shared helpers.
- **Windows-local mirror.** Windows-side consumers (glazewm, zebar, tacky-borders, `winkey.ahk`) read `%USERPROFILE%\.dotfiles` (`DOTFILES_WIN`), never `\\wsl.localhost`, because WSL is not up at logon. A systemd user watcher (`wsl/mirror-watch.sh` &rarr; `wsl/sync-mirror.sh`, manual: `dsync`) keeps it current; `winget/sync-windows.ps1` (first step of Hyper+C) and `install.linux.sh` also refresh it. Runtime state such as `tacky-borders/config.yaml` is excluded from sync.

## AI agents

| Tool | Rules | Skills |
|:--|:--|:--|
| Claude Code | `claude/CLAUDE.md` | `claude/skills/` |
| Codex | `codex/AGENTS.md` &middot; [details](codex/README.md) | `codex/skills/` |
| Antigravity | `antigravity/AGENTS.md` | `antigravity/skills/` |

Shared skills live in `skills/<name>/`. Each tool's `skills/<name>` is a relative symlink to `../../skills/<name>`, so one edit reaches all three. A change to a shared rule or skill updates all three rule files and their global links in the same change; see [`skills/shared-skills`](skills/shared-skills/SKILL.md).

## Extras

<details>
<summary><b>Market gauge</b> &mdash; encrypted stock widget for the zebar bar and the macOS menu bar</summary>

The app is stored encrypted in `market-gauge/app.tar.age`. Run `market-gauge/unlock.sh` once per PC to unpack it to `$XDG_DATA_HOME/market-gauge/app` and schedule its data jobs (systemd user timers on WSL, launchd agents on macOS). It is the `market` optional app: switching it on in the installer menu asks for the password right there, and the installers keep unlocked PCs up to date.

On macOS the data lands in `$XDG_DATA_HOME/market-gauge/bar` and `market-bar/` shows it: a small Swift menu bar app (`~/Applications/MarketBar.app`, launchd agent `com.dotfiles.market-bar`) that renders the same panel as zebar from the shared `zebar/mac-bar/market.jsx`. Click the item to open the panel, right-click to reload or quit. `market-bar/setup.sh` rebuilds and restarts it. Switching it off runs `disable.sh` and deletes the unpacked app.

| Task | Command |
|:--|:--|
| Encrypt edits made in `$XDG_DATA_HOME/market-gauge/app` | `market-gauge/pack.sh`, then commit |
| Set or change the password | `market-gauge/set-password.sh`, then commit |
| Set up a PC | `market-gauge/unlock.sh` |
| Turn it off on a PC (removes the key and the bar's data) | `market-gauge/disable.sh` |

A `watchlist.json` or `dividends.csv` in `$XDG_CONFIG_HOME/market-gauge` overrides the packed one on that PC.

</details>

<details>
<summary><b>Image paste for Kiro and agy</b> &mdash; WSLg-free clipboard bridge</summary>

WSLg is disabled here: its `weston` process crash-looped and filled the system drive with dumps. Images reach Kiro and `agy` through a headless X display instead:

```text
Windows clipboard → AutoHotkey v2 (original PNG) → xclip / Xvfb :99 → Kiro / agy
```

- Installed while the `kiro` or `antigravity` optional app is on. `kiro-clipboard-xvfb.service` owns an authenticated display on `:99`. The `kiro-cli` and `agy` wrappers scope `DISPLAY=:99` and its Xauthority cookie to those two programs; Claude and Codex never see it.
- In a Kiro or agy pane, `Alt+V` reads the original PNG directly. If AutoHotkey or the PNG is unavailable, Windows PowerShell (STA) converts a bitmap to PNG or sends text as a bracketed paste.
- The bridge sends the paste key once X11 advertises `image/png`. It clears the selection 2 s later. Other panes get `Alt+V` unchanged.
- Restart Kiro (`kiro`, `kirod`, `kiro-cli`) and `agy` through their wrappers after the first install; running processes keep their old environment.
- Run `bash wsl/test_clipboard_paste.sh` for an isolated tmux and Xvfb test. Add `--live-png` to compare the pasted bytes with the current Windows clipboard PNG without replacing it.

```bash
systemctl --user status kiro-clipboard-xvfb.service
DISPLAY=:99 XAUTHORITY="$XDG_RUNTIME_DIR/kiro-clipboard.Xauthority" \
  xclip -selection clipboard -target TARGETS -out
```

</details>

## Notes

- **Aerospace** needs no SIP changes; yabai needs a [partial SIP disable](https://github.com/koekeishiya/yabai/wiki/Installing-yabai-(latest-release)).
- **Karabiner** config is _copied_, not symlinked, because the app replaces symlinks on save.
- **Surfingkeys** is not symlinked. In the extension settings, set **Load settings from** to the raw URL below; a `git push` then reaches every browser. Offline, use a `file://` path to the Windows mirror instead (`file:///C:/Users/<you>/.dotfiles/surfingkeys/config.js`).

  ```
  https://raw.githubusercontent.com/joresserwe/dotfiles/master/surfingkeys/config.js
  ```
