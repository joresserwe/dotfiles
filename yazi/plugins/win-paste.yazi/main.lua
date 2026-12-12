--- @since 26.5.6
--- WSLg's clipboard bridge carries only text/images, not Explorer's CF_HDROP
--- file list, hence reading the copied paths via Windows interop.

local AHK = "/mnt/c/Program Files/AutoHotkey/v2/AutoHotkey64.exe"

local AHK_PASTE = [[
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
ReadDrop() {
    if DllCall("IsClipboardFormatAvailable", "UInt", 15) {
        if !OpenClip()
            return 1
        lines := ""
        try {
            hDrop := DllCall("GetClipboardData", "UInt", 15, "Ptr")
            if !hDrop
                return 1
            count := DllCall("shell32\DragQueryFileW", "Ptr", hDrop, "UInt", 0xFFFFFFFF, "Ptr", 0, "UInt", 0, "UInt")
            loop count {
                idx := A_Index - 1
                cch := DllCall("shell32\DragQueryFileW", "Ptr", hDrop, "UInt", idx, "Ptr", 0, "UInt", 0, "UInt")
                if (cch > 0) {
                    buf := Buffer((cch + 1) * 2)
                    DllCall("shell32\DragQueryFileW", "Ptr", hDrop, "UInt", idx, "Ptr", buf, "UInt", cch + 1, "UInt")
                    lines .= StrGet(buf, "UTF-16") "`n"
                }
            }
        } finally {
            DllCall("CloseClipboard")
        }
        if (lines != "")
            FileOpen("*", "w", "UTF-8-RAW").Write(lines)
        return 0
    }
    fgd := DllCall("RegisterClipboardFormatW", "Str", "FileGroupDescriptorW", "UInt")
    if fgd && DllCall("IsClipboardFormatAvailable", "UInt", fgd)
        return 3
    return 0
}
ExitApp(ReadDrop())
]]

local get_cwd = ya.sync(function()
	return tostring(cx.active.current.cwd)
end)

local function notify(content, level)
	ya.notify({ title = "Win paste", content = content, timeout = 3, level = level or "info" })
end

local function has_ahk()
	local f = io.open(AHK, "r")
	if f then
		f:close()
		return true
	end
	return false
end

local function run_ahk()
	local child = Command(AHK)
		:arg({ "/ErrorStdOut", "*" })
		:stdin(Command.PIPED)
		:stdout(Command.PIPED)
		:stderr(Command.PIPED)
		:spawn()
	if not child then
		return nil
	end
	child:write_all(AHK_PASTE)
	child:flush()
	return child:wait_with_output()
end

local function to_wsl(path)
	local drive, rest = path:match("^(%a):[\\/](.*)$")
	if drive then
		rest = rest:gsub("\\", "/"):gsub("/+$", "")
		if rest == "" then
			return "/mnt/" .. drive:lower()
		end
		return "/mnt/" .. drive:lower() .. "/" .. rest
	end
	local converted = Command("wslpath"):arg({ "-u", path }):stdout(Command.PIPED):output()
	if converted and converted.status.success then
		return (converted.stdout:gsub("%s+$", ""))
	end
end

local M = {}

function M:entry()
	notify("Reading Windows clipboard…")
	local stdout
	if has_ahk() then
		local ahk_out = run_ahk()
		if ahk_out and ahk_out.status.success then
			stdout = ahk_out.stdout
		end
	end
	if stdout == nil then
		local config = os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") .. "/.config")
		local script = Command("wslpath")
			:arg({ "-w", config .. "/yazi/plugins/win-paste.yazi/paste.ps1" })
			:stdout(Command.PIPED)
			:output()
		if not script or not script.status.success then
			return notify("wslpath unavailable — WSL only", "error")
		end
		local output = Command("powershell.exe")
			:arg({
				"-NoProfile",
				"-NonInteractive",
				"-Sta",
				"-ExecutionPolicy",
				"Bypass",
				"-File",
				(script.stdout:gsub("%s+$", "")),
			})
			:stdout(Command.PIPED)
			:stderr(Command.PIPED)
			:output()
		if not output or not output.status.success then
			return notify("powershell.exe unavailable — WSL only", "error")
		end
		stdout = output.stdout
	end

	local temp_dir
	local sources = {}
	for line in stdout:gmatch("[^\r\n]+") do
		local virt = line:match("^VIRT\t(.+)")
		if virt then
			temp_dir = to_wsl(virt)
		else
			local src = to_wsl(line)
			if src then
				sources[#sources + 1] = src
			end
		end
	end
	if #sources == 0 then
		return notify("No files in the Windows clipboard", "warn")
	end

	local args = { "-a", "-n", "--" }
	for _, src in ipairs(sources) do
		args[#args + 1] = src
	end
	args[#args + 1] = get_cwd()

	local copied = Command("cp"):arg(args):stdout(Command.PIPED):stderr(Command.PIPED):output()
	if temp_dir then
		Command("rm"):arg({ "-rf", "--", temp_dir }):status()
	end
	if copied and copied.status.success then
		notify(string.format("Pasted %d item(s)", #sources))
	else
		notify("cp failed", "error")
	end
end

return M
