--- @since 26.8.15

local AHK = "/mnt/c/Program Files/AutoHotkey/v2/AutoHotkey64.exe"

local AHK_COPY = [[
#Requires AutoHotkey v2.0
#NoTrayIcon
OpenClip() {
    loop 20 {
        if DllCall("OpenClipboard", "Ptr", 0)
            return true
        Sleep(25)
    }
    return false
}
SetDropFiles(paths) {
    total := 22
    sizes := []
    for p in paths {
        cb := StrPut(p, "UTF-16")
        sizes.Push(cb)
        total += cb
    }
    hGlobal := DllCall("GlobalAlloc", "UInt", 0x42, "UPtr", total, "Ptr")
    if !hGlobal
        return false
    ptr := DllCall("GlobalLock", "Ptr", hGlobal, "Ptr")
    if !ptr {
        DllCall("GlobalFree", "Ptr", hGlobal, "Ptr")
        return false
    }
    NumPut("UInt", 20, ptr, 0)
    NumPut("Int", 1, ptr, 16)
    offset := 20
    for i, p in paths {
        StrPut(p, ptr + offset, "UTF-16")
        offset += sizes[i]
    }
    DllCall("GlobalUnlock", "Ptr", hGlobal)
    if !OpenClip() {
        DllCall("GlobalFree", "Ptr", hGlobal, "Ptr")
        return false
    }
    try {
        DllCall("EmptyClipboard")
        if !DllCall("SetClipboardData", "UInt", 15, "Ptr", hGlobal, "Ptr") {
            DllCall("GlobalFree", "Ptr", hGlobal, "Ptr")
            return false
        }
        return true
    } finally {
        DllCall("CloseClipboard")
    }
}
ExitApp(A_Args.Length > 0 && SetDropFiles(A_Args) ? 0 : 1)
]]

local selected_or_hovered = ya.sync(function()
	local tab, paths = cx.active, {}
	for _, f in pairs(tab.selected) do
		paths[#paths + 1] = tostring(f.path)
	end
	if #paths == 0 and tab.current.hovered then
		paths[1] = tostring(tab.current.hovered.path)
	end
	return paths
end)

local function notify(content, level)
	ya.notify({ title = "Win copy", content = content, timeout = 3, level = level or "info" })
end

local function has_ahk()
	local f = io.open(AHK, "r")
	if f then
		f:close()
		return true
	end
	return false
end

local function mnt_to_win(path)
	local drive, rest = path:match("^/mnt/(%a)/(.*)$")
	if drive then
		rest = rest:gsub("/+$", "")
		if rest == "" then
			return drive:upper() .. ":\\"
		end
		return drive:upper() .. ":\\" .. rest:gsub("/", "\\")
	end
	drive = path:match("^/mnt/(%a)$")
	if drive then
		return drive:upper() .. ":\\"
	end
end

local function to_windows(paths)
	local converted = {}
	local fallback_idx = {}
	local fallback_args = { "-c", 'for f; do wslpath -w "$f" || exit 1; done', "sh" }
	for i, path in ipairs(paths) do
		local win = mnt_to_win(path)
		if win then
			converted[i] = win
		else
			fallback_idx[#fallback_idx + 1] = i
			fallback_args[#fallback_args + 1] = path
		end
	end
	if #fallback_idx > 0 then
		local output = Command("sh"):arg(fallback_args):stdout(Command.PIPED):stderr(Command.PIPED):output()
		if not output or not output.status.success then
			return nil
		end
		local j = 0
		for line in output.stdout:gmatch("[^\r\n]+") do
			j = j + 1
			if fallback_idx[j] then
				converted[fallback_idx[j]] = line
			end
		end
		if j ~= #fallback_idx then
			return nil
		end
	end
	return converted
end

local function run_ahk(win_paths)
	local args = { "/ErrorStdOut", "*" }
	for _, p in ipairs(win_paths) do
		args[#args + 1] = p
	end
	local child = Command(AHK)
		:arg(args)
		:stdin(Command.PIPED)
		:stdout(Command.PIPED)
		:stderr(Command.PIPED)
		:spawn()
	if not child then
		return nil
	end
	child:write_all(AHK_COPY)
	child:flush()
	return child:wait_with_output()
end

local M = {}

function M:entry()
	local paths = selected_or_hovered()
	if #paths == 0 then
		return notify("No file to copy", "warn")
	end

	local count = #paths
	if has_ahk() then
		local win_paths = to_windows(paths)
		if not win_paths then
			return notify("wslpath unavailable — WSL only", "error")
		end
		local output = run_ahk(win_paths)
		if not output or not output.status.success then
			return notify("AutoHotkey64.exe failed — WSL only", "error")
		end
		ya.emit("escape", { select = true })
		return notify(string.format("Copied %d item(s) to the Windows clipboard", count))
	end

	local config = os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") .. "/.config")
	local ps_paths = { config .. "/yazi/plugins/win-copy.yazi/copy.ps1" }
	for _, p in ipairs(paths) do
		ps_paths[#ps_paths + 1] = p
	end
	local args = to_windows(ps_paths)
	if not args then
		return notify("wslpath unavailable — WSL only", "error")
	end

	for i, option in ipairs({ "-NoProfile", "-NonInteractive", "-Sta", "-ExecutionPolicy", "Bypass", "-File" }) do
		table.insert(args, i, option)
	end
	local output = Command("powershell.exe"):arg(args):stdout(Command.PIPED):stderr(Command.PIPED):output()
	if not output or not output.status.success then
		return notify("powershell.exe failed — WSL only", "error")
	end
	ya.emit("escape", { select = true })
	notify(string.format("Copied %d item(s) to the Windows clipboard", count))
end

return M
