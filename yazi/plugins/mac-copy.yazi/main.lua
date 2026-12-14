--- @since 26.8.15

local JXA_COPY = [[
ObjC.import("AppKit");
ObjC.import("stdlib");
function run(argv) {
	if (!argv || argv.length === 0) {
		$.exit(1);
	}
	const pb = $.NSPasteboard.generalPasteboard;
	pb.clearContents;
	const urls = [];
	for (let i = 0; i < argv.length; i++) {
		urls.push($.NSURL.fileURLWithPath(argv[i]));
	}
	if (!pb.writeObjects($(urls))) {
		$.exit(1);
	}
}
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
	ya.notify({ title = "Mac copy", content = content, timeout = 3, level = level or "info" })
end

local M = {}

function M:entry()
	local paths = selected_or_hovered()
	if #paths == 0 then
		return notify("No file to copy", "warn")
	end

	local args = { "-l", "JavaScript", "-e", JXA_COPY, "--" }
	for _, p in ipairs(paths) do
		args[#args + 1] = p
	end

	local output = Command("osascript"):arg(args):stdout(Command.PIPED):stderr(Command.PIPED):output()
	if not output or not output.status.success then
		return notify("Failed to copy to the macOS clipboard", "error")
	end
	ya.emit("escape", { select = true })
	notify(string.format("Copied %d item(s) to the macOS clipboard", #paths))
end

return M
