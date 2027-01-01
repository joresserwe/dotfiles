#Requires AutoHotkey v2.0
; `Ignore` (not `Force`): `Force` makes a new instance try to close the old
; one and pops "Could not close the previous instance of this script. Keep
; waiting?" when the close hangs (integrity mismatch / mid-hotkey / UIPI).
; `Ignore` makes the new instance silently exit if another is already running,
; so no modal ever. reload-ahk.ps1 is the sole arbiter of "exactly one AHK":
; it hard-kills all AHK + waits for exit + then starts fresh, so relying on
; AHK's own SingleInstance to resolve conflicts is unnecessary.
#SingleInstance Ignore

; No tray icon: every hard-kill relaunch (reload-ahk.ps1, Hyper+C, logon
; autofix) leaked a ghost icon into the shell's tray data — zebar's systray
; accumulated one dead "H" icon per restart. The icon serves no purpose here
; (reload is Hyper+C, diagnostics live in %TEMP%\winkey-debug.log).
#NoTrayIcon

; --- Cold-boot diagnostic logging -------------------------------------------
; Records script start + periodic heartbeat + last hotkey fire timestamp to
; %TEMP%\winkey-debug.log. If TICK lines keep appearing but `lastHotkey` stays
; stale (or "never") while the user is pressing mapped keys, the WH_KEYBOARD_LL
; hook is dead even though the AHK process is healthy. AHK v2 has no
; A_KeybdHookInstalled (it's v1-only), so tracking `lastHotkey` from within
; each hotkey handler is the best proxy for hook liveness.
global lastHotkey := "never"
global vmRawF13 := false, fgIsVm := false, fgIsSession := false, fgIsMacRustDesk := false, fgAltQExcluded := false, fgIsZebar := false, fgIsLostArk := false
global isRemoteSession := DllCall("user32\GetSystemMetrics", "Int", 0x1000) != 0  ; SM_REMOTESESSION
global isRustDeskInbound := false
RemoteInputActive() => isRemoteSession || isRustDeskInbound
HasInboundRustDesk() {
    for hwnd in WinGetList("ahk_exe rustdesk.exe") {
        try {
            if DllCall("IsWindowVisible", "Ptr", hwnd) && RegExMatch(WinGetTitle(hwnd), "^.+ - RustDesk$")
                return true
        }
    }
    return false
}
MarkHotkey(name) {
    global lastHotkey
    lastHotkey := name . "@" . FormatTime(, "HH:mm:ss")
}
DbgLog(tag) {
    global lastHotkey
    try FileAppend(FormatTime(, "yyyy-MM-dd HH:mm:ss") " " tag " lastHotkey=" lastHotkey "`n", A_Temp . "\winkey-debug.log")
}
dbgLogPath := A_Temp "\winkey-debug.log"
try {
    if FileExist(dbgLogPath) && FileGetSize(dbgLogPath) > 524288 {
        f := FileOpen(dbgLogPath, "r", "UTF-8-RAW")
        f.Seek(-131072, 2)
        tailBuf := Buffer(131072)
        tailLen := f.RawRead(tailBuf, 131072)
        f.Close()
        tailStr := StrGet(tailBuf, tailLen, "UTF-8")
        if nlPos := InStr(tailStr, "`n")
            tailStr := SubStr(tailStr, nlPos + 1)
        f := FileOpen(dbgLogPath, "w", "UTF-8-RAW")
        f.Write(tailStr)
        f.Close()
    }
}
DbgLog("START script=" . A_ScriptFullPath . " ahk=" . A_AhkVersion)
if EnvGet("WINKEY_DEBUG") = "1"
    SetTimer(DbgLog.Bind("TICK"), 10000)

; Cold-boot hook race: at logon the low-level keyboard hook installed by
; this script sometimes lands below Korean TSF / other services that are
; still initialising, and then stops firing for specific VKs (VK19/Hanja)
; even though the rest of the hotkeys work. Windows'
; LowLevelHooksTimeout (HKCU\Control Panel\Desktop) can also silently
; disable a hook that didn't respond fast enough during shell init.
;
; Fix: AHK's built-in InstallKeybdHook(Install:=true, Reinstall:=true)
; uninstalls and reinstalls the hook, which (a) repositions it at the top
; of the system hook chain and (b) clears any "system disabled this hook"
; state. Docs: https://www.autohotkey.com/docs/v2/lib/InstallKeybdHook.htm
; "If the system has stopped calling the hook because a program is not
; responding, reinstalling the hook can help get it running again."
;
; 5s delay gives the shell / TSF / IME time to settle before we reinstall.
; Historically we respawned the whole process on a 30s timer for this; the
; respawn model hit integrity mismatches (Force couldn't reap a Higher-
; integrity predecessor), and a built-in API turns out to be enough.
SetTimer(() => Rehook(), -5000)

global hyper := {held: false, mac: false, stale: false}
global macMods := {
    optionHeld: false, optionStale: false,
    commandHeld: false, commandStale: false, lAltCarryover: false
}
global sessionMods := {
    ctrlHeld: false, shiftHeld: false, vmWinCtrl: 0,
    f13Held: false, f13Stale: false, lastFocusTick: 0, rehookTick: 0
}

TrackedF13() => sessionMods.f13Held || sessionMods.f13Stale || macMods.optionHeld || sessionMods.vmWinCtrl
F13HeldAcrossRehook() => GetKeyState("F13", "P") || sessionMods.f13Stale
PhysicalOrAsyncDown(key, vk) => GetKeyState(key, "P") || AsyncKeyDown(vk)
ModifierDown(key, vk) => RemoteInputActive() ? (GetKeyState(key) || AsyncKeyDown(vk)) : PhysicalOrAsyncDown(key, vk)

StaleExpired(idleMs := -1, now := 0) {
    if idleMs < 0
        idleMs := A_TimeIdleKeyboard
    if !now
        now := A_TickCount
    return idleMs >= 2000 && (!sessionMods.rehookTick || now - sessionMods.rehookTick >= 2000)
}

; Windows drops a WH_KEYBOARD_LL hook whose callback stalls past
; LowLevelHooksTimeout — the process stays healthy while every hook hotkey
; goes deaf. InstallKeybdHook(true, true) repositions the hook at the top of
; the chain and clears that system-disabled state.
; Docs: https://www.autohotkey.com/docs/v2/lib/InstallKeybdHook.htm
;
; A liveness probe would have to inject a keystroke, and injected input resets
; the system idle timer — powering a blanked display back on and keeping the
; native display timeout from ever elapsing.
ModifierHeld() => hyper.held || macMods.commandHeld || TrackedF13() || sessionMods.ctrlHeld || sessionMods.shiftHeld
    || GetKeyState("F13", "P") || GetKeyState("LAlt", "P") || GetKeyState("Ctrl", "P") || GetKeyState("Shift", "P")
    || AsyncKeyDown(0x7C) || AsyncKeyDown(0xA4) || AsyncKeyDown(0x11) || AsyncKeyDown(0x10)
SetTimer(() => (GameForeground() || ModifierHeld()) || Rehook(), 60000)

; Tilon can show the desktop list again after a resize or reconnect.
HideDesktopIcons() {
    static advanced := "HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"
    try {
        if RegRead(advanced, "HideIcons", 0) != 1
            RegWrite(1, "REG_DWORD", advanced, "HideIcons")
    }
    for cls in ["Progman", "WorkerW"] {
        for host in WinGetList("ahk_class " cls " ahk_exe explorer.exe") {
            view := DllCall("FindWindowEx", "Ptr", host, "Ptr", 0, "Str", "SHELLDLL_DefView", "Ptr", 0, "Ptr")
            if !view
                continue
            icons := DllCall("FindWindowEx", "Ptr", view, "Ptr", 0, "Str", "SysListView32", "Ptr", 0, "Ptr")
            if icons && DllCall("IsWindowVisible", "Ptr", icons)
                DllCall("ShowWindowAsync", "Ptr", icons, "Int", 0)
        }
    }
}
QueueShellRefresh(*) {
    SetTimer(HideDesktopIcons, -500)
    SetTimer(HideShellTaskbars, -500)
}
OnMessage(0x007E, QueueShellRefresh)  ; WM_DISPLAYCHANGE
HideDesktopIcons()

; --- Windows taskbar suppression ---------------------------------
; Hide Shell_TrayWnd (primary) + Shell_SecondaryTrayWnd (per extra monitor)
; because zebar already owns the tray/clock/workspace surface — a visible
; native taskbar is pure redundancy. SW_HIDE is a window-level hide, not a
; kill: explorer.exe, tray apps, Win+E, Start menu all keep working.
; Explorer broadcasts WM_TASKBARCREATED whenever it respawns (Windows
; Update, manual restart, session init race) and restores visibility on
; its own; the OnMessage hook re-hides on every broadcast so the taskbar
; never flashes back permanently. StuckRects3 auto-hide (registry.ps1)
; stays as a safety net — if this script dies the taskbar falls back to
; auto-hide rather than always-visible.
global taskbarHwnds := Map(), taskbarExplorerPid := 0
EnsureTaskbarAutoHide(hwnd) {
    ; Explorer's live auto-hide state sticks at OFF across RDP reconnects
    ; (StuckRects3 is read only at shell startup), and a hidden taskbar in
    ; that state keeps its work-area reservation — hence the ABM_SETSTATE.
    abd := Buffer(A_PtrSize = 8 ? 48 : 36, 0)
    NumPut("UInt", abd.Size, abd)
    NumPut("Ptr", hwnd, abd, A_PtrSize)
    state := DllCall("shell32\SHAppBarMessage", "UInt", 0x4, "Ptr", abd, "UPtr")  ; ABM_GETSTATE
    if state & 1
        return
    NumPut("UPtr", state | 1, abd, abd.Size - A_PtrSize)  ; lParam |= ABS_AUTOHIDE
    DllCall("shell32\SHAppBarMessage", "UInt", 0xA, "Ptr", abd)  ; ABM_SETSTATE
}
HideShellTaskbars() {
    global taskbarHwnds, taskbarExplorerPid
    prevHidden := DetectHiddenWindows(true)
    try {
        taskbarHwnds := Map()
        taskbarExplorerPid := 0
        ; Zebar's tray listener also uses Shell_TrayWnd and can be first in Z order.
        for cls in ["Shell_TrayWnd", "Shell_SecondaryTrayWnd"] {
            for hwnd in WinGetList("ahk_class " cls " ahk_exe explorer.exe") {
                taskbarHwnds[hwnd] := true
                if (!taskbarExplorerPid && cls = "Shell_TrayWnd") {
                    try taskbarExplorerPid := WinGetPID(hwnd)
                    EnsureTaskbarAutoHide(hwnd)
                }
                if DllCall("IsWindowVisible", "Ptr", hwnd)
                    DllCall("ShowWindowAsync", "Ptr", hwnd, "Int", 0)  ; SW_HIDE
            }
        }
    } finally {
        DetectHiddenWindows(prevHidden)
    }
}
HideShellTaskbars()
TaskbarSettingsChanged(action, *) {
    if action = 0x2F  ; SPI_SETWORKAREA
        SetTimer(HideShellTaskbars, -500)
}
OnMessage(0x001A, TaskbarSettingsChanged)  ; WM_SETTINGCHANGE
; TaskbarCreated fires whenever Explorer (re)creates the shell — cold logon,
; explorer.exe restart, session switch. Reinstall the keyboard hook on the
; same signal so the same shell-settle race that motivates the 5s-post-init
; reinstall above also gets handled for mid-session Explorer restarts.
OnMessage(DllCall("RegisterWindowMessage", "Str", "TaskbarCreated", "UInt"),
    (*) => (HideShellTaskbars(), QueueShellRefresh(), Rehook()))
; TaskbarCreated only covers RE-CREATION. Explorer also re-SHOWs the existing
; taskbar window without recreating it (attention flashes, focus changes,
; Start/Win interactions, monitor hotplug) — after that the SW_HIDE is undone
; and the auto-hide taskbar pops up on window moves until the next Explorer
; restart. EVENT_OBJECT_SHOW (0x8002) via SetWinEventHook must use idProcess=0
; because SetWinEventHook filters by the calling process, not the window owner:
; cross-process ShowWindow calls (StartMenuExperienceHost, fullscreen apps, etc.)
; are missed when scoped to explorer.exe.
TaskbarShowHook(hHook, event, hwnd, idObject, idChild, idThread, dwmsTime) {
    global taskbarHwnds, taskbarExplorerPid
    if (idObject != 0 || !hwnd)  ; OBJID_WINDOW only; ignore child accessibility objects
        return
    pid := 0
    DllCall("user32\GetWindowThreadProcessId", "Ptr", hwnd, "UInt*", &pid)
    if (taskbarExplorerPid && pid != taskbarExplorerPid)
        return
    try {
        if !taskbarHwnds.Has(hwnd) {
            cls := WinGetClass(hwnd)
            if (cls = "SysListView32") {
                root := DllCall("GetAncestor", "Ptr", hwnd, "UInt", 2, "Ptr")
                if root && WinGetClass(root) ~= "^(Progman|WorkerW)$"
                    SetTimer(HideDesktopIcons, -1)
                return
            }
            if (cls != "Shell_TrayWnd" && cls != "Shell_SecondaryTrayWnd") || WinGetProcessName(hwnd) != "explorer.exe"
                return
            taskbarHwnds[hwnd] := true
        }
        DllCall("ShowWindowAsync", "Ptr", hwnd, "Int", 0)  ; SW_HIDE
        ; Switching auto-hide on can show the secondary taskbar again after SW_HIDE.
        SetTimer(HideShellTaskbars, -500)
    }
}
DllCall("SetWinEventHook", "UInt", 0x8002, "UInt", 0x8002, "Ptr", 0,
    "Ptr", CallbackCreate(TaskbarShowHook, "F"), "UInt", 0, "UInt", 0,
    "UInt", 0)  ; WINEVENT_OUTOFCONTEXT

; Zebar's bar window survives fullscreen<->windowed resolution changes
; but stays invisible after a session disconnect -> reconnect even though
; the zebar process is alive (observed 2026-07-22: reconnect 23:12:19,
; bar dead until a manual reload at 23:13:59). Reconnects also emit
; monitor add/remove in bursts (see glazewm/monitor-watch.ps1), so the
; restart runs on a one-shot timer after the layout settles.
DllCall("wtsapi32\WTSRegisterSessionNotification", "Ptr", A_ScriptHwnd,
    "UInt", 0)  ; NOTIFY_FOR_THIS_SESSION
OnMessage(0x02B1, SessionChanged)  ; WM_WTSSESSION_CHANGE
SessionChanged(wParam, lParam, msg, hwnd) {
    global isRemoteSession
    if (wParam = 0x1 || wParam = 0x3 || wParam = 0x8)  ; console, remote, unlock
        QueueShellRefresh()
    if (wParam = 0x1 || wParam = 0x3)  ; WTS_CONSOLE_CONNECT / WTS_REMOTE_CONNECT
        isRemoteSession := DllCall("user32\GetSystemMetrics", "Int", 0x1000) != 0
    if (wParam = 0x3)  ; WTS_REMOTE_CONNECT
        SetTimer(ReviveZebar, -3000)
}
ReviveZebar() {
    mirror := EnvGet("DOTFILES_WIN")
    if (mirror = "")
        mirror := EnvGet("USERPROFILE") "\.dotfiles"
    Run('powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' mirror '\glazewm\reload-zebar.ps1"', , 'Hide')
}

; Suppress Start Menu on lone Win press for keys the kernel remap does NOT
; cover: RWin is never remapped, and LWin only reaches here on machines
; without the Scancode Map (registry.ps1 not yet applied / pre-reboot).
; vkE8 (unassigned) injected between press and release breaks the sequence
; Windows listens for. `~` passes the Win key through.
~LWin::Send("{Blind}{vkE8}")
~RWin::Send("{Blind}{vkE8}")

; --- F13 IS the modifier (kernel Scancode Map) -------------------
; registry.ps1 remaps the physical Win key to F13 at the kernel, and glazewm
; binds f13+<key> DIRECTLY (config.yaml). No synthetic LWin is ever injected,
; so Windows never sees a Win modifier at all: Start menu, Win+P/N/L and
; every other native Win+<x> are structurally impossible — no per-key
; suppression needed. (An earlier revision re-materialized F13 as LWin here,
; which quietly resurrected all native Win behaviors; don't bring it back.)
; Under Citrix VDI the same property holds: the client forwards F13 and the
; local machine never sees Win — Win+L cannot lock the local session.
;
; AHK's own F13 combos below use `~F13 &` custom combinations: `~` keeps the
; F13 events flowing to glazewm's keyboard hook (a bare `F13 &` prefix would
; suppress them and kill every glazewm binding).

; --- Hyperkey: VK19 → Ctrl+Alt+F13 ----------------------------
; VK19 = VK_HANJA; on this Korean keyboard it's the physical key reporting
; that virtual code. Shift is kept OUT of hyper so `hyper+<k>` and
; `hyper+shift+<k>` are distinct bindings. F13 instead of LWin keeps the
; hyper chord Win-free (glazewm binds ctrl+alt+f13+<k>).
*VK19:: {
    hyper.stale := false
    if !hyper.held {
        hyper.mac := MacRustDeskActive()
        SetTimer(HyperWatch, 250)
    }
    hyper.held := true
    MarkHotkey("VK19")
    if hyper.mac
        SendEvent("{Blind}{LCtrl down}{LAlt down}{LWin down}")
    else
        Send("{Blind}{LCtrl down}{LAlt down}{F13 down}")
}
*VK19 Up::HyperUp()

HyperUp() {
    hyper.held := false, hyper.stale := false
    SetTimer(HyperWatch, 0)
    if hyper.mac {
        hyper.mac := false
        SendEvent("{Blind}{vkE8}{LCtrl up}{LAlt up}{LWin up}")
    } else
        Send("{Blind}{LCtrl up}{LAlt up}{F13 up}")
    if !macMods.optionHeld && !sessionMods.vmWinCtrl && !GetKeyState("F13", "P")
        sessionMods.f13Stale := false
}

HyperWatch() {
    static missed := 0
    if !hyper.held {
        SetTimer(HyperWatch, 0)
        return missed := 0
    }
    if hyper.stale && !sessPicking && StaleExpired()
        hyper.stale := false
    if hyper.stale || GetKeyState("VK19", "P") || (RemoteInputActive() && AsyncKeyDown(0x19))
        return missed := 0
    if ++missed < 4
        return
    missed := 0
    DbgLog("HYPER released by watchdog")
    HyperUp()
}

; Reinstalling the hook zeroes its physical key state, so a held Hyper reads
; as released until VK19 auto-repeats again, which stops once Tab is pressed
; (the picker over Tilon committed itself mid-cycle). Only a rehook for input
; the hook missed may have swallowed the real release.
Rehook(missed := false) {
    f13WasHeld := TrackedF13() || GetKeyState("F13", "P")
    InstallKeybdHook(true, true)
    hyper.stale := hyper.held && !missed
    macMods.optionStale := macMods.optionHeld && !missed
    macMods.commandStale := macMods.commandHeld && !missed
    sessionMods.f13Stale := f13WasHeld && !missed
    sessionMods.rehookTick := (hyper.stale || macMods.optionStale || macMods.commandStale || sessionMods.f13Stale) ? A_TickCount : 0
}

SESSION_KEYS := "asdfghjkl"
global sessPicking := false, sessForward := false, sessSel := 1
global sessCur := 0, sessPrev := 0, sessLastLocal := 0, sessStateLast := ""
global sessOverlays := []
sessionStateFile := A_ScriptDir "\..\zebar\mac-bar\session-state.txt"

#HotIf sessPicking || (!sessForward && (hyper.held || (GetKeyState("Ctrl") && GetKeyState("Alt") && GetKeyState("F13"))))
*Tab::SessionTab()
#HotIf

#HotIf sessPicking
*a::
*s::
*d::
*f::
*g::
*h::
*j::
*k::
*l::
*Space::SessionKey(SubStr(ThisHotkey, 2))
*Enter::
*NumpadEnter::SessionCommit()
*Esc::SessionCancel()
#HotIf

SessionWindows() {
    ; AHK v2 skips DWM-cloaked windows (GlazeWM hide_method: cloak on other workspaces)
    ; unless DetectHiddenWindows is on; IsWindowVisible still filters truly hidden windows.
    hidden := DetectHiddenWindows(true)
    list := []
    for hwnd in WinGetList("ahk_class DStation9_AccordD")
        if DllCall("IsWindowVisible", "Ptr", hwnd)
            list.Push(hwnd)
    remote := []
    for hwnd in WinGetList("ahk_exe rustdesk.exe") {
        try {
            if DllCall("IsWindowVisible", "Ptr", hwnd) && InStr(WinGetTitle(hwnd), " - Remote Desktop")
                remote.Push(hwnd)
        }
    }
    oneRem := []
    for hwnd in WinGetList("ahk_exe 1Remote.exe") {
        try {
            if DllCall("IsWindowVisible", "Ptr", hwnd) && InStr(WinGetTitle(hwnd), " - 1Remote")
                oneRem.Push(hwnd)
        }
    }
    SortByHwnd(list)
    SortByHwnd(remote)
    SortByHwnd(oneRem)
    for hwnd in remote
        list.Push(hwnd)
    for hwnd in oneRem
        list.Push(hwnd)
    if list.Length > StrLen(SESSION_KEYS)
        list.Length := StrLen(SESSION_KEYS)
    DetectHiddenWindows(hidden)
    return list
}

IsCloaked(hwnd) {
    cloaked := 0
    DllCall("dwmapi\DwmGetWindowAttribute", "Ptr", hwnd, "UInt", 14, "UInt*", &cloaked, "UInt", 4)
    return cloaked
}

GLAZE_CLI := '"C:\Program Files\glzr.io\GlazeWM\cli\glazewm.exe"'
GLAZE_WORKSPACES := A_Temp "\winkey-glazewm-workspaces.json"

SendGlazeDaemon(cmd, fallbackPs1 := "", waitReply := false) {
    access := waitReply ? 0xC0000000 : 0x40000000
    hPipe := DllCall("CreateFileW", "Str", "\\.\pipe\dotfiles-glazewm-cmd", "UInt", access, "UInt", 0, "Ptr", 0, "UInt", 3, "UInt", 0, "Ptr", 0, "Ptr")
    if (hPipe = -1 && A_LastError = 231 && DllCall("WaitNamedPipeW", "Str", "\\.\pipe\dotfiles-glazewm-cmd", "UInt", 50))
        hPipe := DllCall("CreateFileW", "Str", "\\.\pipe\dotfiles-glazewm-cmd", "UInt", access, "UInt", 0, "Ptr", 0, "UInt", 3, "UInt", 0, "Ptr", 0, "Ptr")
    if (hPipe != -1 && hPipe != 0) {
        payload := cmd "`n"
        buf := Buffer(StrPut(payload, "UTF-8"))
        written := 0
        ok := DllCall("WriteFile", "Ptr", hPipe, "Ptr", buf, "UInt", StrPut(payload, buf, "UTF-8") - 1, "UInt*", &written, "Ptr", 0)
        reply := ""
        if (ok && waitReply) {
            rbuf := Buffer(256, 0), read := 0
            if DllCall("ReadFile", "Ptr", hPipe, "Ptr", rbuf, "UInt", 255, "UInt*", &read, "Ptr", 0) && read > 0
                reply := StrGet(rbuf, read, "UTF-8")
        }
        DllCall("CloseHandle", "Ptr", hPipe)
        if ok
            return waitReply ? reply : "1"
    }
    if (fallbackPs1 != "")
        Run('powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' fallbackPs1 '"', , "Hide")
    return ""
}

GlazeQuery(wait) {
    if SendGlazeDaemon(wait ? "dump-workspaces-sync" : "dump-workspaces", "", wait) != ""
        return
    try FileDelete(GLAZE_WORKSPACES)
    cmd := A_ComSpec ' /c "' GLAZE_CLI ' query workspaces > "' GLAZE_WORKSPACES '.tmp" && move /y "' GLAZE_WORKSPACES '.tmp" "' GLAZE_WORKSPACES '""'
    try wait ? RunWait(cmd, , "Hide") : Run(cmd, , "Hide")
}

GlazeFocus(hwnd) {
    res := SendGlazeDaemon("focus-hwnd " hwnd, "", true)
    if (res != "")
        return Trim(res) = "1"
    gw := GLAZE_CLI, out := GLAZE_WORKSPACES
    loop 40 {
        if FileExist(out)
            break
        Sleep(15)
    }
    try {
        if !FileExist(out)
            GlazeQuery(true)
        for chunk in StrSplit(FileRead(out, "UTF-8"), '{"type":"workspace"')
            if InStr(chunk, '"handle":' hwnd ",") && RegExMatch(chunk, '"name":"([^"]+)"', &m)
                return RunWait(gw ' command focus --workspace "' m[1] '"', , "Hide") = 0
    }
    return false
}

IsTilon(hwnd) {
    try return WinGetClass(hwnd) = "DStation9_AccordD"
    return false
}

IsOneRemote(hwnd) {
    try return WinGetProcessName(hwnd) = "1Remote.exe" && InStr(WinGetTitle(hwnd), " - 1Remote")
    return false
}

IsSession(hwnd) => IsWorkspaceSession(hwnd) || IsOneRemote(hwnd)

IsWorkspaceSession(hwnd) {
    if IsTilon(hwnd)
        return true
    try return WinGetProcessName(hwnd) = "rustdesk.exe" && InStr(WinGetTitle(hwnd), " - Remote Desktop")
    return false
}

ResolveRustDeskSession(hwnd) {
    if !hwnd
        return 0
    for candidate in [hwnd, DllCall("GetWindow", "Ptr", hwnd, "UInt", 4, "Ptr")] {
        if !candidate
            continue
        try {
            if WinGetProcessName(candidate) = "rustdesk.exe" && InStr(WinGetTitle(candidate), " - Remote Desktop")
                return candidate
        }
    }
    return 0
}

CheckMacRustDesk(hwnd, configDir := "", now := 0) {
    static lastPeer := "", lastRead := 0, isMac := false
    target := ResolveRustDeskSession(hwnd) || hwnd
    if !target
        return false
    try title := WinGetTitle(target)
    catch
        return false
    if !RegExMatch(title, "^(\d+)(?:@.+)? - Remote Desktop\b", &peer)
        return false
    if configDir = ""
        configDir := A_AppData "\RustDesk\config\peers"
    if !now
        now := A_TickCount
    if peer[1] != lastPeer
        lastPeer := peer[1], lastRead := 0, isMac := false
    if !lastRead || now - lastRead >= 2000 {
        lastRead := now || 1
        try {
            config := FileRead(configDir "\" lastPeer ".toml", "UTF-8")
            if RegExMatch(config, "ms)^\[info\]\h*\R(.*?)(?:^\[|\z)", &info)
                isMac := RegExMatch(info[1], "m)^platform\h*=\h*(['`"])Mac OS\1\h*\r?$") != 0
            else
                isMac := false
        }
    }
    return isMac
}

MacRustDeskActive() => fgIsMacRustDesk

SessionName(hwnd) {
    title := WinGetTitle(hwnd)
    if IsTilon(hwnd)
        return title
    if IsOneRemote(hwnd)
        return RegExReplace(title, " - 1Remote.*$")
    return RegExReplace(RegExReplace(title, " - Remote Desktop.*$"), "^.*@")
}

SessionEntries() {
    entries := [{key: "", hwnd: 0, kind: "L", name: "local"}]
    for i, hwnd in SessionWindows() {
        try name := SessionName(hwnd)
        catch
            continue
        entries.Push({key: SubStr(SESSION_KEYS, i, 1), hwnd: hwnd, kind: IsTilon(hwnd) ? "T" : "R", name: name})
    }
    return entries
}

SessionIndex(entries, hwnd) {
    for i, e in entries
        if hwnd && e.hwnd = hwnd
            return i
    return 1
}

JsonStr(s) {
    s := StrReplace(s, "\", "\\")
    s := StrReplace(s, '"', '\"')
    return '"' RegExReplace(s, "[\x00-\x1F]") '"'
}

Bool(v) => v ? "true" : "false"

WriteSessionState(entries := 0) {
    global sessStateLast, sessionStateFile
    if !entries
        entries := SessionEntries()
    cur := SessionIndex(entries, sessCur)
    items := ""
    for i, e in entries {
        if i = 1
            continue
        items .= (items = "" ? "" : ",") '{"key":"' e.key '","kind":"' e.kind '","name":' JsonStr(e.name)
            . ',"cur":' Bool(i = cur) ',"sel":' Bool(sessPicking && i = sessSel) "}"
    }
    state := '{"pick":' Bool(sessPicking) ',"local":' Bool(cur = 1) ',"localSel":' Bool(sessPicking && sessSel = 1)
        . ',"items":[' items "]}"
    if state = sessStateLast
        return
    try {
        file := FileOpen(sessionStateFile ".tmp", "w", "UTF-8-RAW")
        file.Write(state)
        file.Close()
        FileMove(sessionStateFile ".tmp", sessionStateFile, 1)
        sessStateLast := state
    }
}

SessionTrack(hwnd) {
    global sessCur, sessPrev, sessLastLocal
    try {
        if WinGetTitle(hwnd) = "" || (WinGetExStyle(hwnd) & 0x80)
            return WriteSessionState()
    } catch
        return
    ctx := IsSession(hwnd) ? hwnd : 0
    if !ctx
        sessLastLocal := hwnd
    if ctx != sessCur {
        sessPrev := sessCur, sessCur := ctx
        if IsTilon(ctx)
            for delay in [150, 400, 1000, 2500]
                SetTimer(() => fgIsVm && !ModifierHeld() && Rehook(), -delay)
    }
    WriteSessionState()
}

ReleaseSessionModifiers() {
    ReleaseMacModifiers()
    ReleaseTilonWin(true)
}

; AHK counts activations before the handler runs, so filter key-repeat in #HotIf.
#HotIf fgIsSession && !sessionMods.ctrlHeld
~*LCtrl::
~*RCtrl::sessionMods.ctrlHeld := true
#HotIf fgIsSession && !sessionMods.shiftHeld
~*LShift::
~*RShift::sessionMods.shiftHeld := true
#HotIf
~*LCtrl up::
~*RCtrl up:: {
    if !GetKeyState("LCtrl", "P") && !GetKeyState("RCtrl", "P")
        sessionMods.ctrlHeld := false
}
~*LShift up::
~*RShift up:: {
    if !GetKeyState("LShift", "P") && !GetKeyState("RShift", "P")
        sessionMods.shiftHeld := false
}

SessionModifierDown(held, key, vk) => held || GetKeyState(key, "P") || GetKeyState(key) || AsyncKeyDown(vk)
SessionF13Down() => TrackedF13() || GetKeyState("F13") || PhysicalOrAsyncDown("F13", 0x7C)

SessionWorkspaceActive() {
    if !fgIsSession || sessPicking || sessForward || hyper.held || macMods.commandHeld
        return false
    if !SessionModifierDown(sessionMods.ctrlHeld, "Ctrl", 0x11) || !SessionF13Down()
        return false
    if RemoteInputActive() {
        altDown := !macMods.optionHeld && GetKeyState("Alt")
        lwinDown := GetKeyState("LWin")
    } else {
        altDown := (!macMods.optionHeld && GetKeyState("LAlt", "P")) || GetKeyState("RAlt", "P")
        lwinDown := GetKeyState("LWin", "P")
    }
    if altDown || lwinDown || GetKeyState("RWin")
        return false
    return IsWorkspaceSession(WinExist("A"))
}

windowDirections := Map("h", "left", "j", "down", "k", "up", "l", "right")
#HotIf SessionWorkspaceActive()
*h::
*j::
*k::
*l::
*n::
*p::
*1::
*2::
*3::
*4::
*5::
*6::
*7::
*8::
*9::
*0:: {
    Critical
    hwnd := WinExist("A")
    if !hwnd || !IsWorkspaceSession(hwnd)
        return
    action := SessionModifierDown(sessionMods.shiftHeld, "Shift", 0x10) ? "move" : "focus"
    key := SubStr(ThisHotkey, -1)
    MarkHotkey("Session-" action "-" key)
    if macMods.optionHeld || sessionMods.vmWinCtrl || F13HeldAcrossRehook() || AsyncKeyDown(0x7C)
        sessionMods.f13Held := true
    if action = "focus"
        sessionMods.lastFocusTick := A_TickCount
    ReleaseSessionModifiers()
    if windowDirections.Has(key) {
        key := windowDirections[key]
        if action = "focus" && FileExist(A_Temp "\glazewm-float-focus.flag") {
            mode := ""
            try mode := Trim(FileRead(A_Temp "\glazewm-float-focus.flag"))
            if mode != "workspace" && FloatNav(key)
                return
        }
    }
    SendGlazeDaemon("session-workspace " hwnd " " action " " key (glazePausedByUs ? " raw" : ""))
}
#HotIf

SessionTab() {
    global sessPicking, sessSel
    Critical
    MarkHotkey("Session")
    entries := SessionEntries()
    if entries.Length < 2
        return
    if !sessPicking {
        ReleaseSessionModifiers()
        sessPicking := true
        GlazeQuery(false)
        sessSel := SessionIndex(entries, sessCur)
    }
    step := GetKeyState("Shift") ? -1 : 1
    sessSel := Mod(sessSel - 1 + step + entries.Length, entries.Length) + 1
    WriteSessionState(entries)
    SessionOverlay(entries)
    DbgLog("SESSION tab sel=" sessSel "/" entries.Length)
    ; Opening the picker over Tilon let its RDP hook bump ours again: the
    ; following Tabs vanished for seconds while F13 repeats still arrived.
    if fgIsSession
        Rehook()
    SetTimer(SessionCancel, -10000)
}

SessionCancel(*) {
    global sessPicking
    if sessPicking
        DbgLog("SESSION close")
    SetTimer(SessionCancel, 0)
    sessPicking := false
    SessionOverlayClose()
    WriteSessionState()
}

SessionCommit() {
    entries := SessionEntries()
    sel := sessSel
    deeper := GetKeyState("Shift")
    DbgLog("SESSION commit sel=" sel "/" entries.Length)
    SessionPick(sel <= entries.Length ? entries[sel] : 0, deeper)
}

SessionKey(key) {
    MarkHotkey("SessionPick")
    deeper := GetKeyState("Shift")
    entries := SessionEntries()
    target := 0
    for e in entries
        if e.key = (key = "Space" ? "" : key)
            target := e
    SessionPick(target, deeper)
}

SessionPick(target, deeper := false) {
    global sessForward
    SessionCancel()
    if !target || !SessionFocus(target.hwnd) || !deeper || !target.hwnd
        return
    Sleep(150)
    if WinActive(target.hwnd) {
        sessForward := true
        try {
            Send("{LCtrl down}{LAlt down}{F13 down}{Tab}")
            Sleep(30)
            Send("{Blind}{F13 up}{LAlt up}{LCtrl up}")
        } finally {
            sessForward := false
        }
    }
}

EnsureSessionControlFocus(hwnd) {
    if !hwnd || !WinActive(hwnd) || !IsSession(hwnd)
        return
    ctrl := IsTilon(hwnd) || IsOneRemote(hwnd) ? "IHWindowClass1" : "FLUTTERVIEW1"
    focused := ""
    try focused := ControlGetClassNN(ControlGetFocus(hwnd))
    if focused != ctrl
        try ControlFocus(ctrl, hwnd)
}

FocusSessionControl(hwnd) {
    if !hwnd || !WinActive(hwnd) || !IsSession(hwnd)
        return
    EnsureSessionControlFocus(hwnd)
    CursorInto(hwnd)
}

SessionFocus(hwnd) {
    if hwnd && !WinExist(hwnd)
        hwnd := 0
    if !hwnd {
        hwnd := sessLastLocal
        if !(hwnd && WinExist(hwnd))
            hwnd := TopLocalWindow()
        if !hwnd {
            DbgLog("SESSION focus local: no window")
            return false
        }
    }
    if IsCloaked(hwnd)
        GlazeFocus(hwnd)
    if WinGetMinMax(hwnd) = -1
        WinRestore(hwnd)
    ; A fullscreen session left behind on the target's monitor keeps covering
    ; the bar strip above the newly focused window (Tilon showed its own
    ; toolbar and desktop edge there).
    hidden := 0
    for w in SessionWindows() {
        if w != hwnd && !IsCloaked(w) && MonitorOf(w) = MonitorOf(hwnd) && WinGetMinMax(w) != -1 && FillsMonitor(w) {
            WinMinimize(w)
            hidden++
        }
    }
    DbgLog("SESSION focus " WinGetProcessName(hwnd) " minimized=" hidden)
    WinActivate(hwnd)
    WinWaitActive(hwnd, , 1)
    FocusSessionControl(hwnd)
    CursorInto(hwnd)
    if IsSession(hwnd) {
        Sleep(50)
        Rehook()
    }
    return true
}

CursorInto(hwnd) {
    if GetKeyState("LButton", "P") || GetKeyState("RButton", "P")
        return
    ctx := DllCall("SetThreadDpiAwarenessContext", "Ptr", -4, "Ptr")
    try {
        target := hwnd
        if IsSession(hwnd) {
            try target := ControlGetHwnd(IsTilon(hwnd) || IsOneRemote(hwnd) ? "IHWindowClass1" : "FLUTTERVIEW1", hwnd)
        }
        rc := Buffer(16, 0)
        if !DllCall("GetWindowRect", "Ptr", target, "Ptr", rc)
            return
        l := NumGet(rc, 0, "Int"), t := NumGet(rc, 4, "Int"), r := NumGet(rc, 8, "Int"), b := NumGet(rc, 12, "Int")
        if r <= l || b <= t
            return
        pt := Buffer(8)
        DllCall("GetCursorPos", "Ptr", pt)
        cx := NumGet(pt, 0, "Int"), cy := NumGet(pt, 4, "Int")
        if (cx >= l && cx < r && cy >= t && cy < b)
            return
        DllCall("SetCursorPos", "Int", (l + r) // 2, "Int", (t + b) // 2)
    } finally {
        DllCall("SetThreadDpiAwarenessContext", "Ptr", ctx, "Ptr")
    }
}

TopLocalWindow() {
    hidden := DetectHiddenWindows(true)
    top := 0, elsewhere := 0
    for hwnd in WinGetList() {
        try {
            if !DllCall("IsWindowVisible", "Ptr", hwnd) || WinGetTitle(hwnd) = ""
                || (WinGetExStyle(hwnd) & 0x80) || IsSession(hwnd)
                continue
            if WinGetClass(hwnd) ~= "^(Progman|WorkerW|Shell_TrayWnd|Shell_SecondaryTrayWnd|AutoHotkeyGUI)$"
                continue
            if !IsCloaked(hwnd) {
                top := hwnd
                break
            }
            if !elsewhere && !(WinGetClass(hwnd) ~= "^(ApplicationFrameWindow|Windows\.UI\.Core\.CoreWindow)$")
                elsewhere := hwnd
        }
    }
    DetectHiddenWindows(hidden)
    return top || elsewhere
}

MonitorOf(hwnd) => DllCall("MonitorFromWindow", "Ptr", hwnd, "UInt", 2, "Ptr")

FillsMonitor(hwnd) {
    try WinGetPos(&x, &y, &w, &h, hwnd)
    catch
        return false
    mi := Buffer(40, 0)
    NumPut("UInt", 40, mi)
    if !DllCall("GetMonitorInfo", "Ptr", MonitorOf(hwnd), "Ptr", mi)
        return false
    return x <= NumGet(mi, 4, "Int") && y <= NumGet(mi, 8, "Int")
        && x + w >= NumGet(mi, 12, "Int") && y + h >= NumGet(mi, 16, "Int")
}

SessionIcon(kind) => Chr(kind = "T" ? 0xF015F : kind = "R" ? 0xF1483 : 0xF02DC)

SessionOverlay(entries) {
    global sessOverlays
    if sessOverlays.Length && sessOverlays[1].cards.Length = entries.Length
        return SessionOverlayPaint(entries)
    SessionOverlayClose()
    localHwnd := sessLastLocal && WinExist(sessLastLocal) ? sessLastLocal : TopLocalWindow()
    ctx := DllCall("SetThreadDpiAwarenessContext", "Ptr", -4, "Ptr")
    loop MonitorGetCount() {
        MonitorGet(A_Index, &l, &t, &r, &b)
        n := entries.Length
        k := Min(MonitorDpi((l + r) // 2, (t + b) // 2) / 96, (r - l) * 0.92 / (n * 268 + 16))
        P := v => Round(v * k)
        F := v => Max(1, Round(v * k * 72 / A_ScreenDPI))
        cw := P(256), ch := P(210), tw := P(232), th := P(148), pad := P(16), gap := P(12), rh := P(26)
        g := Gui("+AlwaysOnTop -Caption +ToolWindow +E0x08000000 -DPIScale")
        g.BackColor := "18191D"
        g.MarginX := 0, g.MarginY := 0
        cards := []
        for i, e in entries {
            x := pad + (i - 1) * (cw + gap), y := pad
            tx := x + P(12), ty := y + P(12), ry := ty + th + P(12)
            c := {tx: tx, ty: ty, id: 0, src: e.hwnd || localHwnd}
            c.bg := g.AddText(Format("x{} y{} w{} h{} +0x4000000", x, y, cw, ch))
            DllCall("SetWindowPos", "Ptr", c.bg.Hwnd, "Ptr", 1, "Int", 0, "Int", 0, "Int", 0, "Int", 0, "UInt", 0x13)
            g.SetFont("s" F(48) " w400", "0xProto Nerd Font Propo")
            c.thumb := g.AddText(Format("x{} y{} w{} h{} Center 0x200 Background202127 c3D4049", tx, ty, tw, th), SessionIcon(e.kind))
            c.ring := []
            for r in [[tx - P(3), ty - P(3), tw + P(6), P(2)], [tx - P(3), ty + th + P(1), tw + P(6), P(2)]
                    , [tx - P(3), ty - P(3), P(2), th + P(6)], [tx + tw + P(1), ty - P(3), P(2), th + P(6)]]
                c.ring.Push(g.AddText(Format("x{} y{} w{} h{} Hidden Background4F8CFF", r*)))
            g.SetFont("s" F(15) " w400", "0xProto Nerd Font Propo")
            c.icon := g.AddText(Format("x{} y{} w{} h{} 0x200", tx, ry, P(22), rh), SessionIcon(e.kind))
            kw := P(e.key = "" ? 40 : 24)
            g.SetFont("s" F(12) " w600", "Segoe UI Variable Text")
            c.key := g.AddText(Format("x{} y{} w{} h{} Right 0x200", tx + tw - kw, ry, kw, rh), e.key = "" ? "SPC" : StrUpper(e.key))
            g.SetFont("s" F(14) " w600", "Segoe UI Variable Text")
            c.name := g.AddText(Format("x{} y{} w{} h{} 0x4200", tx + P(26), ry, tw - P(26) - kw - P(8), rh), e.key = "" ? "로컬" : e.name)
            cards.Push(c)
        }
        w := pad * 2 + n * cw + (n - 1) * gap, h := pad * 2 + ch
        sessOverlays.Push({gui: g, cards: cards, x: l + (r - l - w) // 2, y: t + (b - t - h) // 2, w: w, h: h})
    }
    SessionOverlayPaint(entries)
    for o in sessOverlays {
        g := o.gui
        try {
            DllCall("dwmapi\DwmSetWindowAttribute", "Ptr", g.Hwnd, "UInt", 33, "Int*", 2, "UInt", 4)
            DllCall("dwmapi\DwmSetWindowAttribute", "Ptr", g.Hwnd, "UInt", 34, "UInt*", 0x36302E, "UInt", 4)
            g.Show(Format("NoActivate x{} y{} w{} h{}", o.x, o.y, o.w, o.h))
        }
        for c in o.cards
            SessionThumb(g.Hwnd, c, c.thumb)
    }
    DllCall("SetThreadDpiAwarenessContext", "Ptr", ctx, "Ptr")
}

SessionThumb(dest, c, box) {
    src := c.src
    try {
        if !src || WinGetMinMax(src) = -1
            return
    } catch
        return
    rc := Buffer(16, 0)
    DllCall("GetClientRect", "Ptr", src, "Ptr", rc)
    sw := NumGet(rc, 8, "Int"), sh := NumGet(rc, 12, "Int")
    if sw <= 0 || sh <= 0
        return
    id := 0
    if DllCall("dwmapi\DwmRegisterThumbnail", "Ptr", dest, "Ptr", src, "Ptr*", &id) != 0
        return
    box.GetPos(, , &tw, &th)
    f := Min(tw / sw, th / sh), dw := Round(sw * f), dh := Round(sh * f)
    x := c.tx + (tw - dw) // 2, y := c.ty + (th - dh) // 2
    props := Buffer(48, 0)
    NumPut("UInt", 0x19, props, 0)
    NumPut("Int", x, "Int", y, "Int", x + dw, "Int", y + dh, props, 4)
    NumPut("Int", 1, props, 40)
    NumPut("Int", 1, props, 44)
    DllCall("dwmapi\DwmUpdateThumbnailProperties", "Ptr", id, "Ptr", props)
    c.id := id
}

MonitorDpi(x, y) {
    mon := DllCall("MonitorFromPoint", "Int64", (y << 32) | (x & 0xFFFFFFFF), "UInt", 2, "Ptr")
    dpi := 96
    try DllCall("shcore\GetDpiForMonitor", "Ptr", mon, "Int", 0, "UInt*", &dpi, "UInt*", &_ := 0)
    return dpi
}

SessionOverlayPaint(entries := 0) {
    if !entries
        entries := SessionEntries()
    cur := SessionIndex(entries, sessCur)
    for o in sessOverlays {
        for i, c in o.cards {
            on := i = sessSel
            bg := on ? "272930" : "18191D"
            try {
                c.bg.Opt("+Background" bg)
                c.icon.Opt("+Background" bg)
                c.icon.SetFont("c" (on || i = cur ? "4F8CFF" : "6B6E78"))
                c.name.Opt("+Background" bg)
                c.name.SetFont("c" (on ? "F2F3F5" : "A6A9B3"))
                c.key.Opt("+Background" bg)
                c.key.SetFont("c" (on ? "4F8CFF" : "5C5F69"))
                for t in c.ring
                    t.Visible := on
            }
        }
        DllCall("RedrawWindow", "Ptr", o.gui.Hwnd, "Ptr", 0, "Ptr", 0, "UInt", 0x185)
    }
}

SessionOverlayClose() {
    global sessOverlays
    for o in sessOverlays {
        for c in o.cards
            if c.id
                DllCall("dwmapi\DwmUnregisterThumbnail", "Ptr", c.id)
        o.gui.Destroy()
    }
    sessOverlays := []
}

; Per-shortcut blocks — ONLY relevant on machines without the kernel remap
; (there, physical Win is a real Win key and these can mute native leftovers).
; On remapped machines no Win modifier ever exists, so nothing to block.
; Uncomment to disable. Prefixes: # Win  + Shift  ! Alt  ^ Ctrl
; Win+L/D/U/G are not blockable here (Windows processes them before AHK's
; hook); see winget/registry.ps1.

;#a::return      ; Quick Settings
;#b::return      ; System tray focus
;#c::return      ; Copilot
;#e::return      ; File Explorer
;#i::return      ; Settings
;#k::return      ; Cast (wireless display)
;#o::return      ; Screen orientation lock
;#q::return      ; Search
;#r::return      ; Run dialog
;#t::return      ; Taskbar cycling
;#v::return      ; Clipboard history
;#w::return      ; Widgets
;#x::return      ; Power User menu
;#,::return      ; Peek at desktop
;#.::return      ; Emoji picker
;#Pause::return  ; System info

; --- Cycle focus on current monitor (Win+U / Win+D) ---------------
; Replaces glazewm's wm-cycle-focus because glazewm filters out certain
; windows at creation (Electron/cloaked apps like Raycast — see
; check_is_manageable in glazewm source) and can't reach them. Cycles
; all visible top-level windows on the focused monitor, unmanaged included.

; Bubble sort by hwnd, ascending. Used to give the cycle a stable order
; independent of z-order — otherwise WinGetList()'s z-ordered output
; shifts between presses (glazewm re-raises floating windows after every
; WinActivate), which made Win+U and Win+D traverse different subsets
; and allowed a floating window to repeat twice per Win+D revolution.
SortByHwnd(arr) {
    loop arr.Length - 1 {
        i := A_Index
        loop arr.Length - i {
            j := A_Index
            if arr[j] > arr[j + 1] {
                tmp := arr[j], arr[j] := arr[j + 1], arr[j + 1] := tmp
            }
        }
    }
}
CycleOnMonitor(dir) {
    ; "Current monitor" resolves from the active window; falls back to the
    ; cursor's monitor when nothing is focused (after monitor switch, app
    ; close, reload blip). Strictly monitor-scoped: never crosses to another
    ; monitor, so a single-window monitor no-ops. An earlier revision fell
    ; back to all-monitor cycling when the current monitor had <2 windows
    ; (to avoid a "silent no-op" for Win+F), but that leaked focus to the
    ; other monitor on Win+U/D and was the wrong default.
    active := WinExist("A")
    if active {
        curMon := DllCall("MonitorFromWindow", "Ptr", active, "UInt", 2, "Ptr")
    } else {
        pt := Buffer(8)
        DllCall("GetCursorPos", "Ptr", pt)
        curMon := DllCall("MonitorFromPoint", "Int64", NumGet(pt, 0, "Int64"), "UInt", 2, "Ptr")
    }
    winsMon := []
    for hwnd in WinGetList() {
        try {
            if !DllCall("IsWindowVisible", "Ptr", hwnd)
                continue
            if WinGetMinMax(hwnd) = -1  ; minimized
                continue
            if WinGetTitle(hwnd) = ""
                continue
            ; Skip tool/bar windows (zebar, tray widgets, etc.) — WS_EX_TOOLWINDOW
            ; is the standard "not in alt-tab, I'm a utility surface" flag, so
            ; filtering it covers these without per-app allowlisting.
            if DllCall("GetWindowLongW", "Ptr", hwnd, "Int", -20, "Int") & 0x80
                continue
            if DllCall("MonitorFromWindow", "Ptr", hwnd, "UInt", 2, "Ptr") = curMon
                winsMon.Push(hwnd)
        }
    }
    SortByHwnd(winsMon)
    ; No focus + at least one window on current (cursor) monitor → just grab
    ; it. This is the "zebar reload dropped focus, bring it back here" case.
    if !active && winsMon.Length >= 1 {
        WinActivate("ahk_id " winsMon[1])
        return
    }
    wins := winsMon
    if wins.Length < 2
        return
    idx := 0
    for i, h in wins
        if h = active {
            idx := i
            break
        }
    if !idx
        idx := 1
    next := Mod(idx - 1 + dir + wins.Length, wins.Length) + 1
    WinActivate("ahk_id " wins[next])
}
; F13 combos (physical Win+U/D/F after the kernel remap). `~F13 &` keeps F13
; flowing to glazewm's hook — see the F13 comment block above.
#HotIf !HyperHeld() && !fgIsSession && !fgIsLostArk
~F13 & u::(MarkHotkey("WinU"), CycleOnMonitor(1))
~F13 & d::(MarkHotkey("WinD"), CycleOnMonitor(-1))
; Win+F was glazewm's wm-cycle-focus, but that needs a focused window as
; anchor — no-op after switching monitors / closing the last focused app.
; Routing it through CycleOnMonitor removes the anchor requirement and
; also covers unmanaged windows like Win+U/D already do.
~F13 & f::CycleOnMonitor(1)
#HotIf

; --- Directional focus takeover (floating / minimized / empty workspace) --
; glazewm's `focus --direction` is a no-op when the focused container is a
; floating window (verified live 2026-07-15: focus stays put — Win+H/L felt
; dead inside Webex), a minimized window, or an empty workspace (no origin).
; The state-border daemon flags those cases via
; %TEMP%\glazewm-float-focus.flag; only while it exists do these hotkeys
; activate — tiled focus keeps glazewm's native (zero-latency) handling.
; The flag CONTENT picks the takeover: 'workspace' = glazewm
; focus --workspace-in-direction, otherwise geometric nearest-window nav.
;
; Custom combos fire on EVERY modifier variant, so shift is dispatched
; here too: plain = geometric nearest-window focus, shift = glazewm
; `move --direction` via CLI (floating move works natively there), plus
; the recenter pass for cross-DPI landings.
FloatNav(dir) {
    dx := (dir = "right") - (dir = "left")
    dy := (dir = "down") - (dir = "up")
    active := WinExist("A")
    if !active
        return
    WinGetPos(&ax, &ay, &aw, &ah, active)
    acx := ax + aw / 2, acy := ay + ah / 2
    best := 0, bestDist := 0x7FFFFFFF
    for hwnd in WinGetList() {
        try {
            if (hwnd = active)
                continue
            if !DllCall("IsWindowVisible", "Ptr", hwnd)
                continue
            if WinGetMinMax(hwnd) = -1
                continue
            if WinGetTitle(hwnd) = ""
                continue
            if DllCall("GetWindowLongW", "Ptr", hwnd, "Int", -20, "Int") & 0x80  ; WS_EX_TOOLWINDOW
                continue
            ; Skip DWM-cloaked windows (glazewm hides other workspaces by
            ; cloaking; they'd otherwise be invisible-but-activatable here).
            cloaked := 0
            DllCall("dwmapi\DwmGetWindowAttribute", "Ptr", hwnd, "UInt", 14, "UInt*", &cloaked, "UInt", 4)
            if cloaked
                continue
            WinGetPos(&x, &y, &w, &h, hwnd)
            cx := x + w / 2, cy := y + h / 2
            if (dx != 0 && (cx - acx) * dx <= 20)  ; must lie in the direction
                continue
            if (dy != 0 && (cy - acy) * dy <= 20)
                continue
            dist := Abs(cx - acx) + Abs(cy - acy)
            if (dist < bestDist)
                bestDist := dist, best := hwnd
        }
    }
    if best {
        WinActivate("ahk_id " best)
        return true
    }
    return false
}
FloatKey(dir) {
    MarkHotkey("Float-" dir)
    gw := '"C:\Program Files\glzr.io\GlazeWM\cli\glazewm.exe"'
    mode := ""
    try mode := Trim(FileRead(A_Temp "\glazewm-float-focus.flag"))
    if (mode = "workspace") {
        if SendGlazeDaemon("glaze focus --workspace-in-direction " dir) = ""
            RunWait(gw ' command focus --workspace-in-direction ' dir, , 'Hide')
        return
    }
    if GetKeyState("Shift") {
        if fgIsZebar
            return
        if SendGlazeDaemon("glaze move --direction " dir) = ""
            RunWait(gw ' command move --direction ' dir, , 'Hide')
        return
    }
    if !FloatNav(dir) {
        if SendGlazeDaemon("glaze focus --workspace-in-direction " dir) = ""
            RunWait(gw ' command focus --workspace-in-direction ' dir, , 'Hide')
    }
}
#HotIf !HyperHeld() && !fgIsSession && !fgIsLostArk && FileExist(A_Temp "\glazewm-float-focus.flag")
~F13 & h::FloatKey(windowDirections["h"])
~F13 & j::FloatKey(windowDirections["j"])
~F13 & k::FloatKey(windowDirections["k"])
~F13 & l::FloatKey(windowDirections["l"])
#HotIf

; --- Close window (Alt+Q, Cmd+Q muscle memory) -----------------------------
; Lives here instead of a glazewm binding: glazewm's `close` acts on its
; INTERNAL focus, so with an ignored window focused (PiP, games) it silently
; closed the last MANAGED window in the background. WinClose targets the
; real foreground window — polite WM_CLOSE, same net effect as Alt+F4.
; League/Riot are excluded: Alt+Q/W/E/R level abilities in-game.
#HotIf !fgAltQExcluded
!q:: {
    MarkHotkey("AltQ")
    if hwnd := WinExist("A")
        try WinClose(hwnd)
}
#HotIf fgIsLostArk
!Space::return
#HotIf

; --- Previous window back-and-forth (Win+Z) -------------------------------
; Resident implementation: prev/cur foreground hwnds come from the foreground
; change hook and MonitorImeState fallback, and WinActivate restores minimized windows
; and pulls cross-workspace ones (glazewm follows external focus changes,
; same as alt-tab). Custom combos fire on every modifier variant, so shift
; is dispatched here too: f13+shift+z = restore most-recently-minimized.
global curActiveHwnd := 0, prevActiveHwnd := 0
#HotIf !HyperHeld() && !fgIsSession && !fgIsLostArk
~F13 & z:: {
    global prevActiveHwnd
    if GetKeyState("Shift", "P") {
        MarkHotkey("RestoreMin")
        mirror := EnvGet("DOTFILES_WIN")
        if (mirror = "")
            mirror := EnvGet("USERPROFILE") "\.dotfiles"
        SendGlazeDaemon("restore", mirror "\glazewm\restore-window.ps1")
        return
    }
    MarkHotkey("PrevWin")
    if (prevActiveHwnd && WinExist("ahk_id " prevActiveHwnd))
        WinActivate("ahk_id " prevActiveHwnd)
}
#HotIf

; --- Window jump (Win+<hint letter>) ---------------------------------------
; zebar's bar shows a hint letter next to each window on the focused
; workspace and puts their hwnds in the same order in its window title
; (bar.html JUMP_HINTS — keep the letter set in sync with the combos below).
; Resident handling instead of glazewm shell-exec: the per-press powershell
; cold start queued up and fired seconds late. WinActivate restores minimized
; targets on its own.
JumpToWindow(idx) {
    MarkHotkey("Jump" idx)
    hwnd := 0
    for bar in WinGetList("zebar-jump ahk_exe zebar.exe") {
        try toks := StrSplit(WinGetTitle(bar), " ")
        catch
            continue
        if (toks.Length > idx)
            hwnd := toks[idx + 1] + 0
    }
    if (hwnd && WinExist("ahk_id " hwnd)) {
        ; WinActivate alone skips restore when the minimized target is already
        ; the active window (glazewm keeps focus on a window it minimizes), and
        ; the OS then hands foreground to some other visible window.
        if WinGetMinMax(hwnd) = -1
            WinRestore(hwnd)
        WinActivate("ahk_id " hwnd)
    }
}
#HotIf !HyperHeld() && !fgIsSession && !fgIsLostArk
~F13 & a::JumpToWindow(1)
~F13 & x::JumpToWindow(3)
~F13 & c::JumpToWindow(4)
~F13 & v::JumpToWindow(5)
~F13 & q::JumpToWindow(6)
~F13 & w::JumpToWindow(7)
~F13 & e::JumpToWindow(8)
#HotIf !HyperHeld() && !fgIsSession && (!fgIsLostArk || GetKeyState("Shift", "P"))
~F13 & s:: {
    if GetKeyState("Shift", "P") {
        return ShareX("-RectangleRegion")
    }
    JumpToWindow(2)
}
~F13 & g:: {
    if GetKeyState("Shift", "P") {
        return ShareX("-ScreenRecorderGIF")
    }
    JumpToWindow(9)
}
#HotIf !HyperHeld() && !fgIsSession
~F13 & r:: {
    static shellApp := 0
    if GetKeyState("Shift", "P") {
        return ShareX("-ScreenRecorder")
    }
    MarkHotkey("RunDlg")
    try {
        if !shellApp
            shellApp := ComObject("Shell.Application")
        shellApp.FileRun()
    } catch {
        shellApp := ComObject("Shell.Application")
        shellApp.FileRun()
    }
    SetTitleMatchMode("RegEx")
    if hwnd := WinWait("^(실행|Run)$ ahk_class #32770 ahk_exe explorer.exe", , 2)
        WinActivate(hwnd)
}
#HotIf

#HotIf !sessPicking && !sessForward && GetKeyState("F13")
^!s::ShareX("-RectangleRegion")
#HotIf

#HotIf fgIsZebar && !sessPicking && !sessForward && GetKeyState("F13")
*+1::
*+2::
*+3::
*+4::
*+5::
*+6::
*+7::
*+8::
*+9::
*+0::
*+n::
*+p::
*+[::
*+]::
*+h::
*+j::
*+k::
*+l::
*+t::
*m::
*Space::
*=::
*-::
^!r::return
#HotIf

global secretBuf := 0, secretSize := 0
SecretClear(*) {
    global secretBuf, secretSize
    SetTimer(SecretClear, 0)
    if secretBuf {
        DllCall("RtlZeroMemory", "Ptr", secretBuf, "UPtr", secretBuf.Size)
        secretBuf := 0
        secretSize := 0
    }
}
OnSecretCopyData(wParam, lParam, msg, hwnd) {
    global secretBuf, secretSize
    if NumGet(lParam, 0, "UPtr") != 0x53454354
        return
    cb := NumGet(lParam, A_PtrSize, "UInt")
    lp := NumGet(lParam, 2 * A_PtrSize, "Ptr")
    if !cb || cb > 65536 || !lp
        return 0
    raw := StrGet(lp, cb, "UTF-8")
    pos := InStr(raw, ":")
    if !pos
        return 0
    try sec := Integer(SubStr(raw, 1, pos - 1))
    catch
        return 0
    if sec < 1
        return 0
    enc := SubStr(raw, pos + 1)
    size := 0
    if !DllCall("crypt32\CryptStringToBinaryW", "Str", enc, "UInt", 0, "UInt", 1, "Ptr", 0, "UInt*", &size, "Ptr", 0, "Ptr", 0) || !size
        return 0
    buf := Buffer(size)
    if !DllCall("crypt32\CryptStringToBinaryW", "Str", enc, "UInt", 0, "UInt", 1, "Ptr", buf, "UInt*", &size, "Ptr", 0, "Ptr", 0) {
        DllCall("RtlZeroMemory", "Ptr", buf, "UPtr", buf.Size)
        return 0
    }
    SecretClear()
    secretBuf := buf
    secretSize := size
    SetTimer(SecretClear, -sec * 1000)
    return 1
}
SecretType() {
    global secretBuf, secretSize
    MarkHotkey("SecretType")
    loop 60 {
        if !(hyper.held || GetKeyState("F13") || GetKeyState("Ctrl") || GetKeyState("Alt") || GetKeyState("v", "P"))
            break
        Sleep(50)
    }
    if !secretBuf || hyper.held || GetKeyState("F13") || GetKeyState("Ctrl") || GetKeyState("Alt")
        return
    SendText(StrGet(secretBuf, secretSize, "UTF-8"))
}
; UIPI drops Medium-integrity WM_COPYDATA to this elevated process without MSGFLT_ALLOW.
DllCall("user32\ChangeWindowMessageFilterEx", "Ptr", A_ScriptHwnd, "UInt", 0x004A, "UInt", 1, "Ptr", 0)
OnMessage(0x004A, OnSecretCopyData)
OnExit(SecretClear)

#HotIf secretBuf != 0 && !sessPicking && !sessForward && GetKeyState("F13")
^!v::SecretType()
#HotIf

#HotIf !sessPicking && secretBuf != 0
~Esc::SecretClear()
#HotIf

ShareX(task) {
    MarkHotkey("ShareX" task)
    Run('"' A_ProgramFiles '\ShareX\ShareX.exe" ' task)
}

HideZebarFromAltTab() {
    for hwnd in WinGetList("ahk_exe zebar.exe") {
        try {
            ex := WinGetExStyle(hwnd)
            if (ex & 0x40000) || !(ex & 0x80)
                WinSetExStyle((ex | 0x80) & ~0x40000, hwnd)
        }
    }
}
SetTimer(HideZebarFromAltTab, 2000)

VmActive() => fgIsVm
SessionActive() => fgIsSession

; Tilon's RDP client re-takes the top of the hook chain, repeatedly and
; seconds after it gains focus, and then swallows every physical key
; (observed: lastHotkey froze while F13+Tab was pressed inside Tilon; injected
; keys still got through). Keyboard input the system saw but this hook did not
; means we were bumped; the idle-time re-install keeps the bump window short.
KeyboardInputMissed(idleMs, keyboardIdleMs, mouseIdleMs) {
    return !RemoteInputActive() && idleMs <= 1000
        && keyboardIdleMs - idleMs >= 150 && mouseIdleMs - idleMs >= 150
}

RehookUnderSession() {
    static last := 0, lastMouse := 0, lastPos := ""
    if !fgIsSession
        return
    pt := Buffer(8, 0)
    DllCall("GetCursorPos", "Ptr", pt)
    pos := NumGet(pt, 0, "Int64")
    if pos != lastPos || AsyncKeyDown(0x01) || AsyncKeyDown(0x02) || AsyncKeyDown(0x04)
        lastPos := pos, lastMouse := A_TickCount
    ; Reinstalling mid-press can swallow Win taps and Ctrl+F13 chords.
    if sessionMods.vmWinCtrl || (!hyper.held && AsyncKeyDown(0x7C))
        return
    missed := KeyboardInputMissed(A_TimeIdle, A_TimeIdleKeyboard, A_TickCount - lastMouse)
    if hyper.held && (sessPicking || !missed)
        return
    if !missed && ModifierHeld()
        return
    if missed ? A_TickCount - last < 300 : A_TickCount - last < 1000 || (RemoteInputActive() ? A_TimeIdle : A_TimeIdleKeyboard) < 400
        return
    last := A_TickCount
    if missed
        DbgLog("SESSION rehook (missed input)")
    Rehook(missed)
}

; The RDP client drops keys posted to its input window unless WM_SETFOCUS
; arrived first (observed: no packets left the host while minimized or in the
; background). WM_KILLFOCUS must not reach a window that really has the focus.
KeepTilonAlive() {
    hidden := DetectHiddenWindows(true)
    for hwnd in WinGetList("ahk_class DStation9_AccordD") {
        try {
            for ctrl in WinGetControlsHwnd(hwnd) {
                if WinGetClass(ctrl) != "IHWindowClass"
                    continue
                focused := WinActive(hwnd) && ControlGetFocus(hwnd) = ctrl
                if !focused
                    PostMessage(0x7, 0, 0, ctrl)            ; WM_SETFOCUS
                TilonCtrlTap(ctrl)
                if !focused
                    PostMessage(0x8, 0, 0, ctrl)            ; WM_KILLFOCUS
                DbgLog("TILON keepalive " hwnd)
            }
        }
    }
    DetectHiddenWindows(hidden)
}
SetTimer(KeepTilonAlive, 30 * 60000)

TilonCtrlTap(ctrl) {
    PostMessage(0x100, 0x11, 0x001D0001, ctrl)  ; WM_KEYDOWN LCtrl
    PostMessage(0x101, 0x11, 0xC01D0001, ctrl)  ; WM_KEYUP LCtrl
}

RawF13(hwnd, toggle := false) {
    static raw := Map()
    if !hwnd || (!toggle && !raw.Has(hwnd))
        return false
    try pid := WinGetPID(hwnd)
    catch
        return false
    enabled := raw.Get(hwnd, 0) = pid
    if toggle
        enabled := !enabled
    if enabled
        raw[hwnd] := pid
    else if raw.Has(hwnd)
        raw.Delete(hwnd)
    return enabled
}

HyperHeld() => GetKeyState("Ctrl") || GetKeyState("Alt")

try FileDelete(A_Temp "\vm-raw-f13.flag")

AsyncKeyDown(vk) => (DllCall("GetAsyncKeyState", "Int", vk, "Short") & 0x8000) != 0

#HotIf !sessPicking && !sessForward && fgIsMacRustDesk
*F13:: {
    macMods.optionStale := false, sessionMods.f13Held := true, sessionMods.f13Stale := false
    if !macMods.optionHeld {
        macMods.optionHeld := true
        SetTimer(MacModWatch, 250)
        SendEvent("{Blind}{LAlt down}")
    }
}
*LAlt:: {
    macMods.commandStale := false
    if !macMods.commandHeld {
        macMods.lAltCarryover := !macMods.optionHeld && AsyncKeyDown(0xA4)
        macMods.commandHeld := true
        SetTimer(MacModWatch, 250)
        SendEvent("{Blind}{LWin down}")
    }
}
*RAlt::
*vk15::SendEvent("{Blind}{F18}")
*RAlt up::return

#HotIf macMods.commandHeld
*LAlt up::ReleaseMacModifiers(false, true)
#HotIf

ReleaseMacModifiers(option := true, command := true) {
    if option && macMods.optionHeld {
        macMods.optionHeld := false, macMods.optionStale := false
        SendEvent("{Blind}{LAlt up}")
    }
    if command && macMods.commandHeld {
        macMods.commandHeld := false, macMods.commandStale := false
        SendEvent("{Blind}{vkE8}{LWin up}")
        if macMods.lAltCarryover {
            macMods.lAltCarryover := false
            if !macMods.optionHeld && !hyper.held && AsyncKeyDown(0xA4)
                SendEvent("{Blind}{LAlt up}")
        }
    }
    if !macMods.optionHeld && !macMods.commandHeld
        SetTimer(MacModWatch, 0)
}

MacModWatch() {
    static optMissed := 0, cmdMissed := 0
    if !macMods.optionHeld && !macMods.commandHeld {
        SetTimer(MacModWatch, 0)
        optMissed := 0, cmdMissed := 0
        return
    }
    expired := StaleExpired()
    if macMods.optionHeld {
        if expired && macMods.optionStale
            macMods.optionStale := false
        if macMods.optionStale || GetKeyState("F13", "P") || (RemoteInputActive() && AsyncKeyDown(0x7C))
            optMissed := 0
        else if ++optMissed >= 4 {
            optMissed := 0
            DbgLog("MAC-OPT released by watchdog")
            ReleaseMacModifiers(true, false)
        }
    } else
        optMissed := 0
    if macMods.commandHeld {
        if expired && macMods.commandStale
            macMods.commandStale := false
        if macMods.commandStale || GetKeyState("LAlt", "P") || (RemoteInputActive() && AsyncKeyDown(0xA4))
            cmdMissed := 0
        else if ++cmdMissed >= 4 {
            cmdMissed := 0
            DbgLog("MAC-CMD released by watchdog")
            ReleaseMacModifiers(false, true)
        }
    } else
        cmdMissed := 0
}

ReleaseStuckF13(force := false) {
    if RemoteInputActive() || hyper.held || sessForward || macMods.optionHeld || sessionMods.vmWinCtrl
        return
    if !AsyncKeyDown(0x7C)
        return
    if !force && F13HeldAcrossRehook()
        return
    DbgLog("F13 released (stuck" (force ? " transition" : "") ")")
    SendEvent("{Blind}{F13 up}")
}

ReleaseStuckLAlt(transition := false) {
    if RemoteInputActive()
        return
    if !macMods.optionHeld && AsyncKeyDown(0xA4) && !GetKeyState("LAlt", "P") {
        DbgLog("LALT released (stuck" (transition ? " transition" : "") ")")
        SendEvent("{Blind}{LAlt up}")
    }
}

UpdateSessionModifiers(prevGrab, isGrab) {
    if (macMods.optionHeld || macMods.commandHeld) && !fgIsMacRustDesk
        ReleaseMacModifiers()
    if (!prevGrab && isGrab) {
        if F13HeldAcrossRehook()
            sessionMods.f13Held := true
        if !(fgIsVm && vmRawF13)
            ReleaseStuckF13(true)
    } else if (prevGrab && !isGrab && !hyper.held && !sessForward) {
        restoreF13 := sessionMods.lastFocusTick && A_TickCount - sessionMods.lastFocusTick < 1500 && F13HeldAcrossRehook()
        sessionMods.lastFocusTick := 0
        sessionMods.f13Held := false
        if restoreF13 {
            if !AsyncKeyDown(0x7C)
                SendEvent("{Blind}{F13 down}")
        } else {
            sessionMods.f13Stale := false
            if AsyncKeyDown(0x7C) || GetKeyState("F13", "P") {
                ReleaseStuckF13(true)
                Rehook()
            }
        }
        ReleaseStuckLAlt(true)
    }
    if !isGrab
        sessionMods.f13Held := false
    if !fgIsSession
        sessionMods.ctrlHeld := false, sessionMods.shiftHeld := false
}

RecoverStuckModifiers(idleMs := -1, now := 0) {
    if idleMs < 0
        idleMs := A_TimeIdleKeyboard
    if !now
        now := A_TickCount
    if sessionMods.f13Stale && StaleExpired(idleMs, now) && !macMods.optionHeld && !sessionMods.vmWinCtrl && !ModifierDown("F13", 0x7C)
        sessionMods.f13Stale := false
    ; In RDP/Tilon/RustDesk remote sessions every forwarded key is injected so physical
    ; GetKeyState("...", "P") is always false while held; skip stuck-key releases there.
    if !fgIsSession {
        if !RemoteInputActive() {
            ReleaseStuckF13()
            if !hyper.held && !sessForward
                ReleaseStuckLAlt()
        }
        return
    }
    if idleMs < (RemoteInputActive() ? 2000 : 1000)
        return
    if !RemoteInputActive() && sessionMods.vmWinCtrl && !sessionMods.f13Stale && !PhysicalOrAsyncDown("F13", 0x7C)
        ReleaseTilonWin(true)
    if sessionMods.f13Held && !sessionMods.f13Stale && !macMods.optionHeld && !sessionMods.vmWinCtrl
        && !ModifierDown("F13", 0x7C)
        sessionMods.f13Held := false
    if sessionMods.ctrlHeld && !ModifierDown("Ctrl", 0x11)
        sessionMods.ctrlHeld := false
    if sessionMods.shiftHeld && !ModifierDown("Shift", 0x10)
        sessionMods.shiftHeld := false
}

OnExit((*) => (ReleaseSessionModifiers(), ReleaseStuckF13()))

; Tilon swallowed injected LWin without opening remote Start. Its input
; control accepts the extended scan code E0 5B in WM_KEYDOWN/WM_KEYUP.
TilonWinDown(ctrl) {
    if sessionMods.vmWinCtrl
        return
    PostMessage(0x100, 0x5B, 0x015B0001, ctrl)
    MarkHotkey("VmWin")
    sessionMods.vmWinCtrl := ctrl, sessionMods.f13Held := true, sessionMods.f13Stale := false
}

ReleaseTilonWin(mask := false) {
    if !(ctrl := sessionMods.vmWinCtrl)
        return
    sessionMods.vmWinCtrl := 0
    if mask && !GetKeyState("Ctrl")
        try TilonCtrlTap(ctrl)
    try PostMessage(0x101, 0x5B, 0xC15B0001, ctrl)
}

ReleaseF13() {
    sessionMods.f13Held := false, sessionMods.f13Stale := false, sessionMods.lastFocusTick := 0
    if macMods.optionHeld
        ReleaseMacModifiers(true, false)
    ReleaseTilonWin()
}

#HotIf fgIsVm && !vmRawF13 && !sessPicking && !sessForward
*F13:: {
    Critical
    hwnd := WinExist("A")
    if !IsTilon(hwnd)
        return
    try {
        ctrl := ControlGetHwnd("IHWindowClass1", hwnd)
        if ControlGetFocus(hwnd) != ctrl
            ControlFocus(ctrl, hwnd)
        TilonWinDown(ctrl)
    }
}
#HotIf sessionMods.vmWinCtrl
*F13 up::ReleaseF13()
#HotIf
~*F13 up::ReleaseF13()

#HotIf fgIsVm
^!F12:: {
    global vmRawF13
    hwnd := WinExist("A")
    if !IsTilon(hwnd)
        return
    MarkHotkey("VmRawToggle")
    ReleaseTilonWin(true)
    vmRawF13 := RawF13(hwnd, true)
    SyncGlazePause()
    ToolTip("VM raw F13: " (vmRawF13 ? "ON" : "OFF"))
    SetTimer(() => ToolTip(), -1500)
}
#HotIf

global glazePausedByUs := false
; wm-toggle-pause has no absolute form, so a pause left over from a killed
; instance would invert every later toggle.
Run(A_ComSpec ' /c "' GLAZE_CLI ' query paused | findstr "data.:true" && ' GLAZE_CLI ' command wm-toggle-pause"', , "Hide")
SyncGlazePause() {
    global glazePausedByUs
    want := (fgIsVm && vmRawF13) ? 1 : 0
    if (want = glazePausedByUs)
        return
    glazePausedByUs := want
    if SendGlazeDaemon("glaze wm-toggle-pause") = ""
        Run('"C:\Program Files\glzr.io\GlazeWM\cli\glazewm.exe" command wm-toggle-pause', , 'Hide')
}

SyncGlazeGameMode() {
    static applied := -1
    want := fgIsLostArk ? 1 : 0
    if (want = applied)
        return
    applied := want
    cmd := (want ? "wm-enable-binding-mode" : "wm-disable-binding-mode") " --name game"
    if SendGlazeDaemon("glaze " cmd) = ""
        Run(GLAZE_CLI " command " cmd, , "Hide")
}

; --- IME state monitor for Zebar --------------------------------------
; Writes "KO" or "EN" to zebar/mac-bar/ime-state.txt whenever the foreground
; window's IME conversion mode changes.
imeStateFile := A_ScriptDir "\..\zebar\mac-bar\ime-state.txt"
lastImeState := ""

IME_GetConversionMode(hWnd) {
    ime := DllCall("imm32\ImmGetDefaultIMEWnd", "Ptr", hWnd, "Ptr")
    if !ime
        return -1
    ; WM_IME_CONTROL + IMC_GETCONVERSIONMODE (0x001); reports IME_CMODE_NATIVE
    ; (0x0001) bit for Hangul vs Alphanumeric — reliable across Windows 11 TSF
    ; and legacy IMM IMEs, unlike IMC_GETOPENSTATUS which some TSF IMEs leave
    ; pinned to 1.
    ; try/catch guard: a higher-integrity foreground window (UAC prompt,
    ; elevated app this process can't reach) makes UIPI block the
    ; WM_IME_CONTROL send and AHK throws OSError(5) "access denied"; an
    ; uncaught throw from a timer-driven callback surfaces as a modal error
    ; dialog. Returning -1 lets callers skip the tick silently.
    ; 50ms timeout (AHK default is 5000ms): a foreground app with a busy
    ; message pump (Webex/CEF during meetings) makes SendMessage block, and
    ; while this script's thread is stuck its WH_KEYBOARD_LL callback can't
    ; run — Windows then stalls EVERY keystroke system-wide for up to
    ; LowLevelHooksTimeout (10s here). Symptom: all hotkeys feel seconds-slow
    ; whenever Webex holds focus. TimeoutError lands in the same catch.
    try
        return SendMessage(0x283, 0x1, 0, , ime, , , , 50)
    catch
        return -1
}

; A fullscreen game's message pump is frame-bound, so the 50ms WM_IME_CONTROL
; timeout above gets hit tick after tick — and while the send blocks, this
; thread's WH_KEYBOARD_LL callback can't run and Windows delays every
; keystroke system-wide (observed 2026-07-29 in LoL: rapid keypresses lagged
; up to ~50ms whenever the game held focus).
GameForeground(hwnd := 0) {
    static exes := ["League of Legends.exe", "rct2.exe", "Game.exe", "VLauncher.exe", "LOSTARK.exe"]
    try exe := WinGetProcessName(hwnd ? "ahk_id " hwnd : "A")
    catch
        return false
    for g in exes
        if (exe = g)
            return true
    return false
}

UpdateForegroundState(hwnd := 0) {
    global fgIsVm, vmRawF13, fgIsSession, fgIsMacRustDesk, fgAltQExcluded, fgIsZebar, fgIsLostArk
    static sessionTimerArmed := false, prevGrab := false, prevHookSession := false, prevSessionHwnd := 0
    if !hwnd
        hwnd := WinExist("A")
    isRdSession := false
    isOneRem := false
    isGrab := false
    if !hwnd {
        fgIsVm := false, fgIsSession := false, fgIsMacRustDesk := false, fgAltQExcluded := false, fgIsZebar := false, fgIsLostArk := false
    } else {
        exe := "", cls := ""
        try exe := WinGetProcessName(hwnd)
        try cls := WinGetClass(hwnd)
        isTilon := (cls = "DStation9_AccordD")
        fgIsVm := (exe = "AccordD64.exe")
        fgIsZebar := (exe = "zebar.exe")
        fgIsLostArk := (exe = "LOSTARK.exe")
        rdHwnd := 0
        if (exe = "rustdesk.exe") {
            rdHwnd := ResolveRustDeskSession(hwnd)
            isRdSession := rdHwnd != 0
        } else if (exe = "1Remote.exe") {
            try isOneRem := InStr(WinGetTitle(hwnd), " - 1Remote") != 0
        }
        fgIsSession := isTilon || isRdSession || isOneRem
        fgIsMacRustDesk := isRdSession ? CheckMacRustDesk(rdHwnd) : false
        fgAltQExcluded := fgIsVm || fgIsMacRustDesk || isOneRem || fgIsZebar
            || (exe = "League of Legends.exe") || (exe = "LeagueClientUx.exe") || (exe = "RiotClientUx.exe")
            || fgIsLostArk
        isGrab := fgIsSession || (exe = "1Remote.exe") || (exe = "mstsc.exe")
    }
    if sessionMods.vmWinCtrl && hwnd != prevSessionHwnd
        ReleaseTilonWin(true)
    vmRawF13 := fgIsVm && RawF13(hwnd)
    UpdateSessionModifiers(prevGrab, isGrab)

    isHookSession := isRdSession || isOneRem
    if (!prevHookSession && isHookSession) {
        for delay in [120, 400, 1000]
            SetTimer(() => fgIsSession && !ModifierHeld() && Rehook(), -delay)
    }
    sessionHwnd := isRdSession ? rdHwnd : (fgIsSession ? hwnd : 0)
    if (sessionHwnd && sessionHwnd != prevSessionHwnd) {
        for delay in [1, 80]
            SetTimer(FocusSessionControl.Bind(sessionHwnd), -delay)
    }
    prevGrab := isGrab
    prevHookSession := isHookSession
    prevSessionHwnd := sessionHwnd
    if (fgIsSession && !sessionTimerArmed) {
        sessionTimerArmed := true
        SetTimer(RehookUnderSession, 200)
    } else if (!fgIsSession && sessionTimerArmed) {
        sessionTimerArmed := false
        SetTimer(RehookUnderSession, 0)
    }
}

UpdateImeOnly(hwnd := 0) {
    global imeStateFile, lastImeState
    if !hwnd
        hwnd := WinExist("A")
    if !hwnd || GameForeground(hwnd)
        return
    mode := IME_GetConversionMode(hwnd)
    if mode = -1  ; UIPI-blocked this tick; leave lastImeState as-is
        return
    state := (mode & 0x1) ? "KO" : "EN"
    if state = lastImeState
        return
    try {
        file := FileOpen(imeStateFile ".tmp", "w", "UTF-8-RAW")
        file.Write(state)
        file.Close()
        FileMove(imeStateFile ".tmp", imeStateFile, 1)
        lastImeState := state
    }
}

MonitorImeState() {
    global isRustDeskInbound
    isRustDeskInbound := HasInboundRustDesk()
    ; WinExist, not WinGetID — the timer fires during focus transitions
    ; (e.g. mid-Win+U cycle) when no window has "A" yet, and v2's WinGetID
    ; throws TargetError in that case while WinExist returns 0 cleanly.
    hwnd := WinExist("A")
    UpdateForegroundState(hwnd)
    RecoverStuckModifiers()
    if !hwnd
        return
    if fgIsSession && !GetKeyState("LButton", "P") && !GetKeyState("RButton", "P")
        EnsureSessionControlFocus(hwnd)
    ; Keep previous-window history for ~F13 & z even when the foreground game skips IME queries.
    global curActiveHwnd, prevActiveHwnd
    if (hwnd != curActiveHwnd) {
        try {
            if (WinGetTitle(hwnd) != "") {
                if curActiveHwnd
                    prevActiveHwnd := curActiveHwnd
                curActiveHwnd := hwnd
            }
        }
    }
    SyncGlazePause()
    SyncGlazeGameMode()
    SessionTrack(hwnd)
    UpdateImeOnly(hwnd)
}

RefreshImeAfterInput() {
    hwnd := WinExist("A")
    if !hwnd
        return
    if (hwnd != curActiveHwnd)
        return MonitorImeState()
    UpdateImeOnly(hwnd)
}
QueueImeRefresh(*) => SetTimer(RefreshImeAfterInput, -20)
OnForegroundEvent(hHook, event, hwnd, idObject, idChild, idThread, dwmsTime) {
    UpdateForegroundState(WinExist("A") || hwnd)
    SetTimer(MonitorImeState, -20)
}

~*vk15::QueueImeRefresh()
~*RAlt Up::QueueImeRefresh()
DllCall("SetWinEventHook", "UInt", 3, "UInt", 3, "Ptr", 0,
    "Ptr", CallbackCreate(OnForegroundEvent, , 7), "UInt", 0, "UInt", 0, "UInt", 0)
MonitorImeState()
SetTimer(MonitorImeState, 1000)
