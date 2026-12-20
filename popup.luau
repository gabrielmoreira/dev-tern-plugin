--!nonstrict
-- The status-bar popup's bridge. A Tern package with any UI entry must draw every block through it, so the popup
-- lives in the companion package `popover/` while dev keeps its host-drawn blocks. dev owns the data and every
-- action; the companion only draws. They meet in files under dev's data directory, versioned by PROTOCOL:
--   companion.json  {protocol, dir}       the companion, written when it loads (dir: its package directory)
--   model.json      {protocol, model}     dev, before `plugin.devcli-popover.toggle` or `.refresh`
--   request.json    {protocol, act, id}   the companion, before `plugin.devcli.popover_request`
local Store = require("./store")
local View = require("./view")

local Popup = {}
Popup.PROTOCOL = 1
Popup.COMPANION = "devcli-popover"

local GROUP_TITLE = { attention = "Needs attention", working = "Working", open = "Open in Tern", other = "Other workspaces" }
local GROUP_RANK = { attention = 1, working = 2, open = 3, other = 4 }
local MAX_BYTES = 4 * 1024 * 1024

local function dir(): string?
	local data = tern.plugin.data
	return if type(data) == "string" and data ~= "" then data .. "/popover" else nil
end

local function read_json(path: string)
	local ok, text = pcall(tern.fs.read, path, MAX_BYTES)
	if not ok or type(text) ~= "string" then return nil end
	local decoded, value = pcall(tern.json.decode, text)
	return if decoded and type(value) == "table" then value else nil
end

-- True when a companion speaking this protocol is still installed; a removed package leaves its record behind.
function Popup.available(): boolean
	local base = dir()
	local record = base and read_json(base .. "/companion.json")
	if not record or record.protocol ~= Popup.PROTOCOL or type(record.dir) ~= "string" then return false end
	local ok, exists = pcall(tern.fs.exists, record.dir .. "/plugin.toml")
	return ok and exists == true
end

-- The popup's rows: the hover inventory grouped like the sidebar, with every observed agent under its workspace.
-- `targets` maps each row id the popup can send back to the workspace (and agent pane) it acts on.
function Popup.model(inventory, observation, focused: number?, sort: string?, partial: boolean, stale: boolean)
	sort = if Store.workspace_sorts[sort] then sort else "activity"
	local presence = Store.match_presence(inventory or {}, observation)
	local names, rows, targets = {}, {}, {}
	for _, w in inventory or {} do
		local key = string.lower(w.name)
		names[key] = (names[key] or 0) + 1
	end
	for _, w in inventory or {} do
		local entry = presence[Store.norm(w.path)]
		local current = false
		for _, d in (entry and entry.destinations) or {} do
			if d.pane == focused then current = true end
		end
		local group = if not entry then "other" elseif not entry.agent then "open" elseif entry.attention > 0 then "attention" else "working"
		local agents = {}
		local list = table.clone((entry and entry.agents) or {})
		table.sort(list, Store.agent_before)
		for _, a in list do
			local target = table.clone(w)
			target.agent_pane = a.pane
			local id = w.row_id .. "-" .. tostring(a.pane)
			targets[id] = target
			table.insert(agents, {
				id = id, name = tostring(a.name or "Agent"), status = View.agent_status(a) or "", age = View.agent_age(a.at),
				tone = if a.state == "working" then "accent" elseif a.state == "done" then "ok" else "warn",
			})
		end
		targets[w.row_id] = w
		table.insert(rows, {
			id = w.row_id, w = w, group = group, current = current, observed = entry ~= nil, agent = entry and entry.agent,
			name = w.name, root = if names[string.lower(w.name)] > 1 then w.root_label else nil,
			status = if current then "Current"
				elseif entry and not entry.agent then tostring(entry.count) .. (if entry.count == 1 then " tab" else " tabs")
				else "",
			tone = if current then "accent" else "muted",
			agents = agents,
		})
	end
	table.sort(rows, function(a, b)
		if sort == "activity" then
			if a.group ~= b.group then return GROUP_RANK[a.group] < GROUP_RANK[b.group] end
			if Store.agent_before(a.agent, b.agent) then return true end
			if Store.agent_before(b.agent, a.agent) then return false end
			if a.current ~= b.current then return a.current end
		elseif sort == "created" then
			local x, y = tostring(a.w.createdAt or ""), tostring(b.w.createdAt or "")
			if x ~= y then return x > y end
		end
		local la, lb = string.lower(a.name), string.lower(b.name)
		if la ~= lb then return la < lb end
		return a.w.path < b.w.path
	end)
	local groups, last = {}, nil
	for _, r in rows do
		local g = if sort == "activity" then r.group else "all"
		if not last or last.id ~= g then
			last = { id = g, title = if sort == "activity" then GROUP_TITLE[g] else nil, tone = if g == "attention" then "warn" else "muted", rows = {} }
			table.insert(groups, last)
		end
		r.w, r.agent, r.group = nil, nil, nil
		table.insert(last.rows, r)
	end
	for _, g in groups do
		if g.title and g.id ~= "other" then g.title ..= " · " .. tostring(#g.rows) end
	end
	local sorts = {}
	for _, id in { "activity", "name", "created" } do
		table.insert(sorts, { id = id, label = if id == "activity" then "Activity" elseif id == "name" then "Name" else "Newest" })
	end
	return {
		sort = sort, sorts = sorts, groups = groups, loading = inventory == nil,
		summary = tostring(#rows) .. (if #rows == 1 then " workspace" else " workspaces")
			.. (if partial then " · partial" else "") .. (if stale then " · updating…" else ""),
	}, targets
end

function Popup.write(model): boolean
	local base = dir()
	if not base then return false end
	return pcall(function()
		tern.fs.mkdir(base)
		tern.fs.write(base .. "/model.json", tern.json.encode({ protocol = Popup.PROTOCOL, model = model }))
	end)
end

-- The companion's pending request, consumed so a repeated action cannot replay it.
function Popup.take_request(): { act: string, id: string }?
	local base = dir()
	if not base then return nil end
	local path = base .. "/request.json"
	local request = read_json(path)
	pcall(tern.fs.remove, path)
	if not request or request.protocol ~= Popup.PROTOCOL or type(request.act) ~= "string" then return nil end
	return { act = request.act, id = if type(request.id) == "string" then request.id else "" }
end

return Popup
