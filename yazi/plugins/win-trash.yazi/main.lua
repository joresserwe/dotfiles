--- @since 26.9.1

local AHK = "/mnt/c/Program Files/AutoHotkey/v2/AutoHotkey64.exe"

local AHK_RECYCLE = [[
#Requires AutoHotkey v2.0
#NoTrayIcon
errs := []
for p in A_Args {
    try {
        FileRecycle(p)
    } catch Error as e {
        errs.Push(p ": " e.Message)
    }
}
if errs.Length {
    out := ""
    for i, msg in errs
        out .= (i > 1 ? "; " : "") msg
    FileOpen("**", "w", "UTF-8-RAW").Write(out "`n")
    ExitApp(1)
}
ExitApp(0)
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
	ya.notify({ title = "Win trash", content = content, timeout = 3, level = level or "info" })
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
	child:write_all(AHK_RECYCLE)
	child:flush()
	return child:wait_with_output()
end

local function confirm(paths)
	local lines = {}
	for _, path in ipairs(paths) do
		lines[#lines + 1] = ui.Line(path)
	end
	return ya.confirm({
		pos = { "center", w = 70, h = 20 },
		title = ui.Line(string.format("Move %d item(s) to the Windows Recycle Bin?", #paths)):style(th.confirm.title),
		body = ui.Text(lines),
	})
end

local M = {}

function M:entry()
	if not os.getenv("WSL_DISTRO_NAME") then
		return ya.emit("remove", {})
	end

	local paths = selected_or_hovered()
	local on_drive = 0
	for _, path in ipairs(paths) do
		if path:match("^/mnt/%a/") then
			on_drive = on_drive + 1
		end
	end
	if on_drive == 0 then
		return ya.emit("remove", {})
	end
	if on_drive ~= #paths then
		return notify("Selection mixes Windows-drive and Linux files; trash them separately", "warn")
	end
	if not confirm(paths) then
		return
	end

	local count = #paths
	local output
	if has_ahk() then
		local win_paths = to_windows(paths)
		if not win_paths then
			return notify("wslpath failed", "error")
		end
		output = run_ahk(win_paths)
		if not output then
			ya.emit("escape", { select = true })
			ya.emit("refresh", {})
			return notify("AutoHotkey64.exe unavailable", "error")
		end
	else
		local config = os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") .. "/.config")
		local ps_paths = { config .. "/yazi/plugins/win-trash.yazi/recycle.ps1" }
		for _, p in ipairs(paths) do
			ps_paths[#ps_paths + 1] = p
		end
		local args = to_windows(ps_paths)
		if not args then
			return notify("wslpath failed", "error")
		end
		for i, option in ipairs({ "-NoProfile", "-NonInteractive", "-Sta", "-ExecutionPolicy", "Bypass", "-File" }) do
			table.insert(args, i, option)
		end
		output = Command("powershell.exe")
			:arg(args)
			:stdin(Command.NULL)
			:stdout(Command.PIPED)
			:stderr(Command.PIPED)
			:output()
	end
	ya.emit("escape", { select = true })
	ya.emit("refresh", {})
	if not output then
		return notify("powershell.exe unavailable", "error")
	end
	if output.status.code == 2 then
		return notify("Cancelled — some items were not recycled", "warn")
	end
	if not output.status.success then
		return notify("Recycle failed: " .. output.stderr:gsub("%s+$", ""), "error")
	end
	notify(string.format("Moved %d item(s) to the Windows Recycle Bin", count))
end

return M
