--- @since 26.5.6
--- @sync entry

local M = {}
local os_name = ya.target_os()
local is_wsl = os_name == "linux" and os.getenv("WSL_DISTRO_NAME") ~= nil

local function to_windows(path)
	local drive, rest = path:match("^/mnt/(%a)(.*)$")
	if drive and (rest == "" or rest:sub(1, 1) == "/") then
		return drive:upper() .. ":" .. (rest == "" and "\\" or rest:gsub("/", "\\"))
	end
end

local function from_windows(path)
	local drive, rest = path:match("^(%a):\\(.*)$")
	if not drive then
		return path
	end
	return "/mnt/" .. drive:lower() .. (rest == "" and "" or "/" .. rest:gsub("\\", "/"))
end

local function resolve(path)
	local output = Command("realpath"):arg(path):stdout(Command.PIPED):stderr(Command.NULL):output()
	return output and output.status.success and output.stdout:gsub("\n$", "") or path
end

local function gdu(cmd, path)
	return Command(cmd)
		:arg({
			"--non-interactive",
			"--no-progress",
			"--no-color",
			"--show-apparent-size",
			"--no-prefix",
			"--depth",
			is_wsl and cmd == "gdu-go" and "1" or "2",
		})
		:arg(cmd == "gdu-go" and (os_name == "linux" or os_name == "macos") and { "--no-cross" } or {})
		:arg(path)
		:stdout(Command.PIPED)
		:stderr(Command.NULL)
		:output()
end

local function emit_sizes(stdout, from, to)
	local groups = {}
	for line in stdout:gmatch("[^\r\n]+") do
		local size, path = line:match("^%s*(%d+) (.+)$")
		path = path and from_windows(path)
		if path and from ~= to then
			path = to .. path:sub(#from + 1)
		end
		local url = path and path:sub(1, 1) == "/" and Url(path)
		local parent = url and url.parent
		if parent then
			local key = tostring(parent)
			groups[key] = groups[key] or { url = parent, sizes = {} }
			groups[key].sizes[url.key or url.urn] = tonumber(size)
		end
	end
	for _, op in pairs(groups) do
		ya.emit("update_files", { op = fs.op("size", op) })
	end
end

function M:scan(done)
	local cwd = cx.active.current.cwd
	local path = tostring(cwd)
	local key = cx.active.id.value .. ":" .. path
	self.scans = self.scans or {}
	if not cwd.spec.is_regular or self.scans[key] then
		return done and done()
	end

	local size_sorted = cx.active.pref.sort_by == "size"
	self.scans[key] = "running"
	ya.async(function()
		local output, from
		if os_name == "linux" then
			local real = resolve(path)
			local windows = to_windows(real)
			if windows then
				output, from = gdu("gdu.exe", windows), real
			elseif is_wsl and size_sorted then
				-- A second scan on cd walked the entire WSL home alongside Yazi's size tasks.
				self.scans[key] = nil
				return done and done()
			end
		end
		if not output then
			output, from = gdu("gdu-go", path), path
		end
		self.scans[key] = output and output.status.success and "done" or nil
		if output then
			emit_sizes(output.stdout, from, path)
		end
		if done then
			done()
		end
	end)
end

function M:setup()
	ps.sub("cd", function()
		if cx.active.pref.sort_by == "size" then
			self:scan()
		end
	end)
end

function M:entry(job)
	local reverse = job.args.reverse == true
	ya.emit("linemode", { "size" })
	self:scan(function() ya.emit("sort", { "size", reverse = reverse }) end)
end

return M
