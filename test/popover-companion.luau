--!nonstrict
-- The companion package (popover/) and dev meet only through files under dev's data directory and two
-- commands. This loads both halves against one temporary plugin-data tree and checks the contract end to end.
local fs = require("@lune/fs")
local process = require("@lune/process")
local Shim = require("./shim")
local base = string.gsub(process.cwd, "\\", "/")

local DATA = base .. "/.local/it-companion-" .. tostring(os.time())
local DEV_DATA, OWN_DATA = DATA .. "/devcli", DATA .. "/devcli-popover"
pcall(fs.removeDir, DATA)
fs.writeDir(OWN_DATA)

-- Tern's window mounts, recorded.
local mounts, updates = {}, {}
Shim.tern.ui.mount = function(id, spec) mounts[id] = spec end
Shim.tern.ui.update = function(id, model)
	assert(mounts[id], "update for an unknown mount")
	table.insert(updates, model)
end
Shim.tern.ui.unmount = function(id)
	local had = mounts[id] ~= nil
	mounts[id] = nil
	return had
end

local function as_dev(fn)
	local saved = Shim.tern.plugin
	Shim.tern.plugin = { id = "devcli", data = DEV_DATA, dir = base }
	local ok, why = pcall(fn)
	Shim.tern.plugin = saved
	if not ok then error(why, 0) end
end

Shim.tern.plugin = { id = "devcli-popover", data = OWN_DATA, dir = base .. "/popover" }
Shim.load(base .. "/popover/window.luau")
local Popup = Shim.load(base .. "/popup.luau")
local cx = Shim.window_cx()
Shim.cx = cx
for _, handler in Shim.handlers.window_start or {} do handler(cx) end
Shim.settle()

local failures = 0
local function test(name, fn)
	local ok, why = pcall(fn)
	if ok then print("PASS " .. name) else failures += 1 print("FAIL " .. name .. ": " .. tostring(why)) end
end
local function only_mount()
	local id, spec = next(mounts)
	return id, spec
end
local function last_request()
	local text = fs.readFile(DEV_DATA .. "/popover/request.json")
	return Shim.tern.json.decode(text)
end
local model = { sort = "activity", sorts = {}, groups = {}, summary = "0 workspaces", loading = false }

test("the companion announces itself where dev looks for it", function()
	local record = Shim.tern.json.decode(fs.readFile(DEV_DATA .. "/popover/companion.json"))
	assert(record.protocol == Popup.PROTOCOL and record.dir == base .. "/popover", "companion.json names protocol and package dir")
	as_dev(function() assert(Popup.available(), "dev must see the installed companion") end)
end)

test("toggle mounts dev's model in the status-bar popover and toggles it closed", function()
	as_dev(function() assert(Popup.write(model)) end)
	Shim.commands.toggle.run(cx)
	local _, spec = only_mount()
	assert(spec and spec.slot == "statusbar.popover" and spec.ui == "popover", "The popup mounts in the status-bar slot")
	assert(spec.model.summary == "0 workspaces", "The popup draws the model dev wrote")
	local before = #cx.record.actions
	Shim.commands.toggle.run(cx)
	assert(next(mounts) == nil, "A second toggle closes the popup")
	assert(last_request().act == "closed" and cx.record.actions[before + 1] == "plugin.devcli.popover_request",
		"Closing tells dev the popup is gone")
end)

test("refresh updates only an open popup", function()
	as_dev(function() assert(Popup.write(model)) end)
	Shim.commands.refresh.run(cx)
	assert(#updates == 0, "A closed popup is not redrawn")
	Shim.commands.toggle.run(cx)
	local changed = table.clone(model)
	changed.summary = "1 workspace"
	as_dev(function() assert(Popup.write(changed)) end)
	Shim.commands.refresh.run(cx)
	assert(updates[#updates].summary == "1 workspace", "An open popup redraws dev's new model")
end)

test("choices reach dev as versioned requests; sort keeps the popup open", function()
	local _, spec = only_mount()
	spec.event({ key = "sort", ev = "act", value = "name" }, cx)
	assert(next(mounts) ~= nil, "Sorting keeps the popup open")
	local request
	as_dev(function() request = Popup.take_request() end)
	assert(request and request.act == "sort" and request.id == "name", "dev reads the sort choice")
	spec.event({ key = "go", ev = "act", value = "ws3" }, cx)
	assert(next(mounts) == nil, "Go to closes the popup")
	as_dev(function() request = Popup.take_request() end)
	assert(request and request.act == "go" and request.id == "ws3", "dev reads the row choice")
	assert(cx.record.actions[#cx.record.actions] == "plugin.devcli.popover_request", "Each choice runs dev's command")
end)

test("a dismissed popup is reported closed", function()
	Shim.commands.toggle.run(cx)
	local _, spec = only_mount()
	spec.closed("dismissed", nil, cx)
	assert(last_request().act == "closed", "Escape or a click outside tells dev the popup is gone")
	Shim.commands.toggle.run(cx)
	assert(next(mounts) ~= nil, "After a dismissal the next click opens it again")
	Shim.commands.toggle.run(cx)
end)

test("a model from another protocol version is not drawn", function()
	fs.writeFile(DEV_DATA .. "/popover/model.json", Shim.tern.json.encode({ protocol = Popup.PROTOCOL + 1, model = model }))
	local toasts = #cx.record.toasts
	Shim.commands.toggle.run(cx)
	assert(next(mounts) == nil and #cx.record.toasts == toasts + 1, "A version mismatch asks to update both plugins")
end)

pcall(fs.removeDir, DATA)
assert(failures == 0, tostring(failures) .. " companion scenarios failed")
