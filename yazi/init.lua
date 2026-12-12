require("full-border"):setup()

require("git"):setup()

require("gdu-size"):setup()

local bookmarks = {}

local function dir_exists(path)
	local handle = io.open(path, "r")
	if handle then
		handle:close()
		return true
	end
	return false
end

local function read_cmd(cmd)
	local handle = io.popen(cmd, "r")
	if not handle then
		return nil
	end
	local out = (handle:read("*a") or ""):gsub("%s+$", "")
	handle:close()
	return out ~= "" and out or nil
end

local function resolve_win_profile()
	local env_profile = os.getenv("WIN_USERPROFILE")
	if env_profile and env_profile ~= "" and dir_exists(env_profile) then
		return env_profile
	end
	-- WSL appendWindowsPath injects /mnt/c/Users/<user>/... entries into PATH
	local win_user = (os.getenv("PATH") or ""):match("/mnt/c/Users/([^/:]+)/")
	if win_user and dir_exists("/mnt/c/Users/" .. win_user) then
		return "/mnt/c/Users/" .. win_user
	end
	-- Fallback when PATH is stripped (e.g. wt/yazi-target): symlink from wsl/link-drives.sh
	local home = os.getenv("HOME")
	if home and dir_exists(home .. "/Drives/UserProfile") then
		local target = read_cmd('readlink -f -- "$HOME/Drives/UserProfile" 2>/dev/null')
		if target and dir_exists(target) then
			return target
		end
	end
	local resolved = read_cmd(
		"raw=$(cd /mnt/c/Windows && /mnt/c/Windows/System32/cmd.exe /d /c 'echo %USERPROFILE%' 2>/dev/null | tr -d '\\r'); "
			.. '[ -n "$raw" ] && wslpath -u "$raw" 2>/dev/null'
	)
	if resolved and dir_exists(resolved) then
		return resolved
	end
	return nil
end

if ya.target_os() == "linux" and (os.getenv("WSL_DISTRO_NAME") or dir_exists("/mnt/c/Windows")) then
	local profile = resolve_win_profile()
	if profile then
		profile = profile:gsub("/+$", "")
		table.insert(bookmarks, { tag = "UserProfile", path = profile .. "/", key = "u" })
		table.insert(bookmarks, { tag = "Downloads", path = profile .. "/Downloads/", key = "d" })
		table.insert(bookmarks, { tag = "AppData", path = profile .. "/AppData/", key = "a" })
	end
	local mounted = {}
	local mounts = io.open("/proc/mounts", "r")
	if mounts then
		for line in mounts:lines() do
			local letter, fstype = line:match("^%S+%s+/mnt/(%l)%s+(%S+)")
			if letter and fstype ~= "autofs" then
				mounted[letter] = true
			end
		end
		mounts:close()
	end
	for letter in ("cdefghijklmnopqrstuvwxyz"):gmatch("%a") do
		if mounted[letter] then
			table.insert(bookmarks, { tag = letter:upper() .. ":", path = "/mnt/" .. letter .. "/", key = letter:upper() })
		end
	end
end

require("yamb"):setup({
	bookmarks = bookmarks,
	jump_notify = true,
	cli = "fzf",
})

local CURRENT_YEAR = tonumber(os.date("%Y"))
local YEAR_START = os.time({ year = CURRENT_YEAR, month = 1, day = 1, hour = 0, min = 0, sec = 0 })
local NEXT_YEAR_START = os.time({ year = CURRENT_YEAR + 1, month = 1, day = 1, hour = 0, min = 0, sec = 0 })

function Linemode:size_and_mtime()
	local time = math.floor(self._file.cha.mtime or 0)
	if time == 0 then
		time = ""
	elseif time >= YEAR_START and time < NEXT_YEAR_START then
		time = os.date("%b %d %H:%M", time)
	else
		time = os.date("%b %d  %Y", time)
	end

	local size = self._file:size()
	return string.format("%s %s", size and ya.readable_size(size) or "-", time)
end
