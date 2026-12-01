--- @since 26.9.1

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

local function to_windows(paths)
	local args = { "-c", 'for f; do wslpath -w "$f" || exit 1; done', "sh" }
	for _, path in ipairs(paths) do
		args[#args + 1] = path
	end
	local output = Command("sh"):arg(args):stdout(Command.PIPED):stderr(Command.PIPED):output()
	if not output or not output.status.success then
		return
	end
	local converted = {}
	for line in output.stdout:gmatch("[^\r\n]+") do
		converted[#converted + 1] = line
	end
	return converted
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

	local config = os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") .. "/.config")
	table.insert(paths, 1, config .. "/yazi/plugins/win-trash.yazi/recycle.ps1")
	local args = to_windows(paths)
	if not args then
		return notify("wslpath failed", "error")
	end

	for i, option in ipairs({ "-NoProfile", "-NonInteractive", "-Sta", "-ExecutionPolicy", "Bypass", "-File" }) do
		table.insert(args, i, option)
	end
	local output = Command("powershell.exe")
		:arg(args)
		:stdin(Command.NULL)
		:stdout(Command.PIPED)
		:stderr(Command.PIPED)
		:output()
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
	notify(string.format("Moved %d item(s) to the Windows Recycle Bin", #paths - 1))
end

return M
