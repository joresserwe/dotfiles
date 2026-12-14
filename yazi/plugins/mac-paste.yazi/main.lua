--- @since 26.5.6

local JXA_PASTE = [[
ObjC.import("AppKit");
ObjC.import("Foundation");
const pb = $.NSPasteboard.generalPasteboard;
const items = pb.pasteboardItems;
const out = [];
if (items && !items.isNil()) {
	for (let i = 0; i < items.count; i++) {
		const raw = items.objectAtIndex(i).stringForType($.NSPasteboardTypeFileURL);
		if (!raw || raw.isNil()) continue;
		const url = $.NSURL.URLWithString(raw);
		if (!url || url.isNil() || !url.isFileURL) continue;
		const resolved = url.filePathURL;
		if (!resolved || resolved.isNil()) continue;
		const p = resolved.path;
		if (p && !p.isNil()) out.push(ObjC.unwrap(p));
	}
}
const fh = $.NSFileHandle.fileHandleWithStandardOutput;
for (let i = 0; i < out.length; i++) {
	fh.writeData($(out[i] + "\0").dataUsingEncoding($.NSUTF8StringEncoding));
}
]]

local get_cwd = ya.sync(function()
	return tostring(cx.active.current.cwd)
end)

local function notify(content, level)
	ya.notify({ title = "Mac paste", content = content, timeout = 3, level = level or "info" })
end

local M = {}

function M:entry()
	local output = Command("osascript")
		:arg({ "-l", "JavaScript", "-e", JXA_PASTE })
		:stdout(Command.PIPED)
		:stderr(Command.PIPED)
		:output()
	if not output or not output.status.success then
		return notify("Failed to read the macOS clipboard", "error")
	end

	local sources = {}
	for path in output.stdout:gmatch("[^\0]+") do
		sources[#sources + 1] = path
	end
	if #sources == 0 then
		return notify("No files in the macOS clipboard", "warn")
	end

	local cwd = get_cwd()
	local prefix = cwd == "/" and "/" or (cwd:gsub("/+$", "") .. "/")
	local to_copy, skipped = {}, 0
	for _, src in ipairs(sources) do
		local name = src:gsub("/+$", ""):match("([^/]+)$")
		if name and fs.cha(Url(prefix .. name)) then
			skipped = skipped + 1
		else
			to_copy[#to_copy + 1] = src
		end
	end
	if #to_copy == 0 then
		return notify(string.format("Skipped %d existing item(s)", skipped), "warn")
	end

	-- BSD cp -n exits non-zero when skipping an existing destination, so
	-- existing names are filtered above and -n stays as a race guard.
	local args = { "-a", "-n", "--" }
	for _, src in ipairs(to_copy) do
		args[#args + 1] = src
	end
	args[#args + 1] = cwd

	local copied = Command("cp"):arg(args):stdout(Command.PIPED):stderr(Command.PIPED):output()
	if copied and copied.status.success then
		if skipped > 0 then
			notify(string.format("Pasted %d item(s), skipped %d existing", #to_copy, skipped))
		else
			notify(string.format("Pasted %d item(s)", #to_copy))
		end
	else
		local err = copied and copied.stderr:gsub("%s+$", "") or ""
		notify(err ~= "" and ("cp failed: " .. err) or "cp failed", "error")
	end
end

return M
