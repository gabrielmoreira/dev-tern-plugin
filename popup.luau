--!nonstrict
-- The workspaces popup over the status-bar widget: every dev root's workspaces with their agents, drawn by panel.luau
-- like the panel's own list. This half only builds node trees from the window's inventory; window.luau mounts it and
-- runs what a click asks for.
local Store = require("./store")
local View = require("./view")

local ui = tern.ui
local Popup = {}

-- What the popup remembers while it is open. The field names are the store's, so View reads it like one.
function Popup.new()
	return {
		popup = true, filter = "", pages = {}, status = {}, folders = {}, workspaces = {},
		focus = { n = 1, key = "f_filter" },
	}
end

-- Reads the shared preferences and takes the window's latest inventory and observation.
-- `inventory` is nil until the first read answers; `focused` is the pane whose workspace counts as current.
function Popup.load(p, inventory, observation, focused: number?)
	Store.preferences(p, "popup_style")
	p.loading = inventory == nil
	p.presence = observation
	if inventory and p.workspaces ~= inventory then
		p.workspaces, p.twins = inventory, {}
		local seen = {}
		for _, w in inventory do
			local name = string.lower(w.name)
			p.twins[name], seen[name] = seen[name], true
		end
	end
	p.active_ws = nil
	for _, w in p.workspaces do
		local entry = Store.presence_for(p, w)
		for _, d in (entry and entry.destinations) or {} do
			if d.pane == focused then p.active_ws = View.id(w) end
		end
	end
end

-- The model of panel.luau. `failures` names the roots whose read failed; `stale` says the rows come from the last window.
function Popup.model(p, failures: { string }, stale: boolean)
	local page = View.page(p, "home")
	local body = {}
	if #failures > 0 then
		table.insert(body, View.with(View.hint("Some workspaces could not be read, so this list may be incomplete."), { title = table.concat(failures, "\n") }))
	end
	if p.loading then
		table.insert(body, ui.progress(nil, "Reading workspaces…"))
	elseif page.of == 0 then
		if #failures == 0 then
			table.insert(body, View.empty("layers", "No workspaces yet", "A workspace holds the repositories of one task, each on its own branch.",
				View.button("New workspace", "create", { icon = "plus", variant = "primary" })))
		end
	elseif page.total == 0 then
		table.insert(body, View.empty("search", "No matching workspaces", "The filter looks at names, folders, descriptions and agents."))
	else
		table.insert(body, View.list("ws-list", page.rows, page.headings, function(w) return View.workspace_row(p, w, page.date[w]) end))
		local pager = View.pager("home", page)
		if pager then table.insert(body, pager) end
	end
	local count = if p.loading then "" else View.counted(page, "workspace", "workspaces") .. (if stale then ", updating…" else "")
	local tools = View.with(ui.row({
		View.sort_menu(p),
		View.button("", "create", { icon = "plus", variant = "quiet", key = "create", title = "New workspace" }),
	}), { role = View.role("tools") })
	return {
		main = View.with(ui.col({
			View.with(ui.row({ View.with(ui.text("Workspaces"), { role = View.role("screen") }), tools }), { role = View.role("header"), key = "header" }),
			ui.node("input", { key = "f_filter", text = p.filter, n = p.heard, placeholder = "Filter workspaces and agents", aria = "Filter workspaces and agents", icon = "search" }),
			View.with(ui.col(body), { role = View.role("body"), key = "body" }),
			View.with(ui.row({
				View.with(ui.text(ui.span(count, "muted")), { class = "count-text" }),
				View.button("Search all…", "all", { variant = "quiet", title = "All workspaces in Tern's picker" }),
				View.button("Open dev", "panel", {}),
			}), { role = View.role("popup-foot"), key = "foot" }),
		}), { role = View.role("popup"), key = "popup" }),
		layer = ui.col({}), keys = { "up", "down" }, focus = p.focus, popover = true,
		cursor = if p.cursor then "ws:" .. p.cursor else nil,
	}
end

-- Applies what only changes the popup. Returns true to redraw it, or the action and its value for the window to run.
function Popup.event(p, ev): (boolean | string | nil, string?)
	local edit = string.match(ev.ev, "^input:(%d+)$")
	if edit and ev.key == "f_filter" then
		p.heard = tonumber(edit)
		p.filter, p.cursor, p.pages.home = ev.value, nil, 1
		return true
	elseif ev.ev == "key" then
		local order = View.order(p)
		local at = table.find(order, p.cursor)
		if ev.value == "up" or ev.value == "down" then
			if #order == 0 then return nil end
			local step = if ev.value == "down" then 1 else -1
			p.cursor = if at then order[math.clamp(at + step, 1, #order)] elseif step > 0 then order[1] else order[#order]
			return true
		elseif ev.value == "enter" then
			local id = if at then p.cursor else order[1]
			for _, w in p.workspaces do
				if View.id(w) == id then return if Store.presence_for(p, w) then "presence" else "open", id end
			end
		end
		return nil
	elseif ev.ev ~= "action" then
		return nil
	end
	local act, value = string.match(ev.value, "^([^=]*)=(.*)$")
	act = act or ev.value
	if act == "ws.sort" and Store.workspace_sorts[value] then
		p.cursor, p.pages.home = nil, 1
		tern.kv.set("workspace_sort", value)
	elseif act == "ws.moments" then
		tern.kv.set("workspace_moments", not p.workspace_moments)
	elseif act == "ws.peek" then
		p.peek = if p.peek == value then nil else value
		return true
	elseif act == "page" then
		p.pages.home, p.cursor = tonumber(string.match(value, ":(%d+)$")), nil
		return true
	else
		return act, value
	end
	tern.kv.set("changed", tern.now())
	p.focus = { n = p.focus.n + 1, key = "f_filter" } -- the menu that had the focus is gone
	return true
end

return Popup
