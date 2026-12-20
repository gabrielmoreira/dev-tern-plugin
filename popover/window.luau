--!nonstrict
-- dev's status-bar popup. A Tern package with any UI entry must draw every block through it, so the popup lives
-- here while dev keeps its host-drawn blocks. dev owns the data and every action; this package only draws.
-- They meet in files under dev's data directory (see dev's popup.luau), versioned by PROTOCOL:
--   companion.json  {protocol, dir}       written here at load, so dev knows the popup is installed
--   model.json      {protocol, model}     dev, before running this package's `toggle` or `refresh`
--   request.json    {protocol, act, id}   written here, before running dev's `popover_request`
local PROTOCOL = 1
local MOUNT = "devcli-popup"
local DEV_REQUEST = "plugin.devcli.popover_request"
local MAX_BYTES = 4 * 1024 * 1024

-- dev's data directory sits beside this package's: Tern documents `tern.plugin.data` as `<state>/plugin-data/<id>`.
local function bridge(): string?
	local parent = string.match(tern.plugin.data or "", "^(.*)[/\\][^/\\]+[/\\]*$")
	return if parent then parent .. "/devcli/popover" else nil
end

local function announce()
	local dir = bridge()
	if not dir then return end
	local ok, err = pcall(function()
		tern.fs.mkdir(dir)
		tern.fs.write(dir .. "/companion.json", tern.json.encode({ protocol = PROTOCOL, dir = tern.plugin.dir }))
	end)
	if not ok then tern.log.warn("devcli-popover: could not announce itself to dev: " .. tostring(err)) end
end

-- dev's latest model; nil (with a reason) when it is missing or speaks another protocol.
local function model(): (any, string?)
	local dir = bridge()
	local ok, text = pcall(tern.fs.read, (dir or "") .. "/model.json", MAX_BYTES)
	if not dir or not ok then return nil, "dev has not written the popup yet" end
	local decoded, file = pcall(tern.json.decode, text)
	if not decoded or type(file) ~= "table" or type(file.model) ~= "table" then return nil, "dev wrote an unreadable popup" end
	if file.protocol ~= PROTOCOL then return nil, "Update dev and its popup plugin to the same version." end
	return file.model, nil
end

local function request(cx, act: string, id: string?)
	local dir = bridge()
	if not dir then return end
	local ok, err = pcall(tern.fs.write, dir .. "/request.json", tern.json.encode({ protocol = PROTOCOL, act = act, id = id or "" }))
	if ok then cx:action(DEV_REQUEST) else tern.log.warn("devcli-popover: request failed: " .. tostring(err)) end
end

local open = false

local function close(cx)
	tern.ui.unmount(MOUNT)
	open = false
	request(cx, "closed")
end

local function on_event(ev, cx)
	local act, id = ev.key, ev.value
	if act ~= "sort" then
		tern.ui.unmount(MOUNT)
		open = false
	end
	request(cx, act, id)
end

local function toggle(cx)
	if open then
		close(cx)
		return
	end
	local current, why = model()
	if not current then
		cx:toast("error", "dev popup unavailable", why)
		return
	end
	local ok, err = pcall(tern.ui.mount, MOUNT, {
		ui = "popover", slot = "statusbar.popover", model = current,
		event = on_event,
		closed = function(reason, error, here)
			open = false
			if reason == "failed" then tern.log.warn("devcli-popover failed: " .. tostring(error)) end
			request(here, "closed")
		end,
	})
	if ok then
		open = true
	else
		tern.log.warn("devcli-popover mount raised: " .. tostring(err))
		cx:toast("error", "dev popup unavailable", tostring(err))
	end
end

local function refresh(_cx)
	if not open then return end
	local current = model()
	if current then pcall(tern.ui.update, MOUNT, current) end
end

pcall(announce)
tern.on("window_start", function(_cx) announce() end)
tern.command({ id = "toggle", title = "dev popup: Toggle", icon = "layers", run = toggle })
tern.command({ id = "refresh", title = "dev popup: Refresh", icon = "refresh", run = refresh })
