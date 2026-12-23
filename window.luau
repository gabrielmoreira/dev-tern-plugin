--!nonstrict
-- Window effects and placement of the editable native navigator. A pane follows its session's content;
-- forms and settings remain native overlays in the host block.

local Store = require("./store")
local View = require("./view")
local DevCli = require("./devcli")
local ShellEnv = require("./shellenv")
local Redaction = require("./redaction")
local WorkspaceSessions = require("./workspace_sessions")
local Popup = require("./popup")

local OWNER = tern.plugin.id
local PANEL_RATIO = 0.24
local SIDEBAR_COLS = 46
local width_requests = {}
local preferred_widths = {}
local width_serial = 0
local sidebar_navigators = {}
local POLL_MS = 60 * 1000
local KIND = OWNER .. ".panel"
-- Share of the frame a floating dev block takes at a glance (width, height); focusing it still grows it.
local FLOAT_SIZE = { 0.42, 0.85 }

local pending_reconcile = false

local migrated = false

-- What "dev: Open" shows: kv "surface", set on the plugin's settings block.
local function surface(): string
	local value = tern.kv.get("surface")
	return if value == "panel" or value == "floating" then value else "sidebar"
end

-- Native block identity is explicit; titles are presentation, not ownership.
local function owned(cx): { [number]: boolean }
	local out = {}
	for _, pane in cx.session:panes() do
		if pane.block == KIND then out[pane.pane] = true end
	end
	return out
end

local S
local open_navigator

local function draw(_cx)
	tern.chrome.refresh()
end

local function redraw(_cx)
	tern.chrome.refresh()
end

local function navigation_options()
	local root = tern.kv.get("root")
	return {
		workspaces = S and S.workspaces or {},
		valid = function() return tern.kv.get("root") == root end,
	}
end

-- Opening a workspace counts as using it, as `dev ws start` records. Best effort: an older dev has no `ws touch`.
local function touch(workspace)
	if type(workspace.root) ~= "string" then return end
	DevCli.touch({ root = workspace.root, ws = workspace.name }, function() end)
end

local function open_session(cx, name: string, path: string)
	WorkspaceSessions.open(cx, { name = name, path = path }, navigation_options())
end

-- A workspace description, from either surface: a prompt prefilled with the current text, then ws.md rewritten
-- through the live document so an open, unsaved ws.md keeps its edits.
local function describe(cx, data)
	cx:prompt({ value = data.text, placeholder = "Description of " .. tostring(data.ws), icon = "pencil", action = "save" })
		:next(function(text, _, c)
			if type(text) ~= "string" or text == data.text then
				return
			end
			local here = c or cx
			DevCli.set_description({ path = data.path, text = text, docs = here.docs }, function(r, c2)
				local t = c2 or here
				if r.ok then
					t:toast("success", "Description saved", r.value.path)
					tern.kv.set("changed", tern.now())
					Store.refresh(S, t, true)
				else
					t:toast("error", Redaction.text(r.error.message), if r.error.detail ~= nil then Redaction.text(r.error.detail) else nil)
				end
			end)
		end)
end

local function effect(cx, kind: string, data)
	if not cx then
		tern.timer(0, function(c)
			if c then
				effect(c, kind, data)
			end
		end)
		return
	end
	if kind == "open" then
		open_session(cx, data.name, data.path)
	elseif kind == "presence" then
		WorkspaceSessions.show_open(cx, data, navigation_options())
	elseif kind == "omp" then
		local opts = navigation_options()
		opts.opened = touch
		WorkspaceSessions.start_agent(cx, data, opts)
	elseif kind == "git" then
		local ok, err = pcall(function()
			cx.git:open(data.path, { how = "tab" }):next(function(_, failure, c)
				if failure and c then
					c:toast("error", "Git block not opened", tostring(failure))
				end
			end)
		end)
		if not ok then
			cx:toast("error", "Git block not opened", tostring(err))
		end
	elseif kind == "copy" then
		cx:copy(data.text)
		cx:toast("info", "Copied", Redaction.text(data.text))
	elseif kind == "edit" then
		local ok, err = pcall(function()
			cx.docs:open(data.path, { how = "tab", line = tonumber(data.line) })
		end)
		if not ok then
			cx:toast("error", "Could not open " .. tostring(data.path), tostring(err))
		end
	elseif kind == "url" then
		local ok, err = pcall(function() cx:open(data.url) end)
		if not ok then cx:toast("error", "Could not open link", tostring(err)) end
	elseif kind == "ask" then
		local question = Store.question(data.kind, data.mount)
		if question then
			cx:prompt({ value = data.value, placeholder = question.text, icon = question.icon, action = question.action }):next(function(text, _, c)
				if text ~= nil then Store.answer(S, c or cx, data, text) end
			end)
		end
	elseif kind == "describe" then
		describe(cx, data)
	elseif kind == "settings" then
		open_navigator(cx, "settings", nil, surface() == "sidebar", true)
	elseif kind == "refresh" then
		-- This store reloads itself; open panel blocks follow the stamp (see host.luau poll).
		tern.kv.set("changed", tern.now())
	end
end

S = Store.new({ surface = "sidebar", dev = DevCli, redraw = redraw, effect = effect })

local function enabled(): boolean
	return tern.kv.get("sidebar") == true
end

local widget_inventory, widget_failures = nil, {}
-- Until the first read lands the card says so, instead of hovering over nothing.
local widget_card, widget_targets = {
	{ id = "list", text = "Loading workspaces…", tone = "muted", actions = { { id = "all", label = "All workspaces" } } },
}, {}
local widget_text = "dev"
local widget_serial, preview_focus = 0, nil
-- True while the card shows the inventory saved by an earlier window and the first read is still running.
local widget_stale = false
local INVENTORY_KEY = "widget_inventory"
-- kv.json is shared by every window; the minute poll writes it only when the inventory changed.
local saved_signature: string? = nil
local PREVIEW_ROWS = 8

-- Share the same ordering and destinations between the compact card and the full picker.
local function update_widget_preview(focused)
	preview_focus = focused
	if not widget_inventory then return end
	local presence = Store.match_presence(widget_inventory, S.presence)
	local items, names = {}, {}
	local attention = 0
	for _, w in widget_inventory do
		local key = string.lower(w.name)
		names[key] = (names[key] or 0) + 1
		local entry = presence[Store.norm(w.path)]
		local agent = entry and entry.agent
		attention += if entry then entry.attention else 0
		local target = w
		if agent then
			target = table.clone(w)
			target.agent_pane = agent.pane
			target.row_id = w.row_id .. "-" .. tostring(agent.pane)
		end
		local current = false
		if entry then
			for _, destination in entry.destinations do
				if destination.pane == focused then current = true break end
			end
		end
		local tabs = if entry then tostring(entry.count) .. (if entry.count == 1 then " tab" else " tabs") else nil
		table.insert(items, {
			detail = w.path .. " · " .. (if agent then View.agent_label(agent) else tabs or "Not observed in this window"),
			agent = agent,
			icon = "folder", current = current, workspace = target, tabs = tabs,
			label = w.name, observed = entry ~= nil,
		})
	end
	table.sort(items, function(a, b)
		if Store.agent_before(a.agent, b.agent) then return true end
		if Store.agent_before(b.agent, a.agent) then return false end
		if a.current ~= b.current then return a.current end
		if a.observed ~= b.observed then return a.observed end
		local la, lb = string.lower(a.label), string.lower(b.label)
		if la ~= lb then return la < lb end
		return a.detail < b.detail
	end)
	local card, targets = {}, {}
	local shown = math.min(#items, PREVIEW_ROWS)
	for i = 1, shown do
		local item = items[i]
		local w = item.workspace
		local name = w.name
		if names[string.lower(name)] > 1 then
			name = View.bounded(name, 100) .. " · " .. View.bounded(w.root_label, 95)
		end
		local status = if item.agent then View.agent_status(item.agent) elseif item.current then "Current" else item.tabs
		targets[w.row_id] = w
		table.insert(card, {
			id = w.row_id, label = if status then View.bounded(name, 199) else nil,
			text = status or View.bounded(name, 199),
			tone = if item.agent then (if item.agent.state == "working" then "accent" elseif item.agent.state == "done" then "ok" else "warn")
				elseif item.current then "accent" elseif item.observed then "ok" else nil,
			actions = {
				if item.observed then { id = "go", label = "Go to" } else { id = "open", label = "Open" },
				{ id = "omp", label = "+ OMP" },
			},
		})
	end
	local partial = #widget_failures > 0
	local summary = if #items == 0 then (if partial then "Workspaces unavailable" else "No workspaces")
		elseif #items > shown then "+" .. tostring(#items - shown) .. " more"
		else tostring(#items) .. (if #items == 1 then " workspace" else " workspaces")
	if partial and #items > 0 then summary ..= " · partial" end
	if widget_stale and #items > 0 then summary ..= " · updating…" end
	table.insert(card, {
		id = "list", text = summary, tone = if partial then "warn" else "muted",
		actions = { { id = "all", label = "All workspaces" } },
	})
	widget_card, widget_targets = card, targets
	widget_text = if attention == 0 then "dev" else "dev " .. (if attention <= 20 then utf8.char(0x245F + attention) else tostring(attention))
	tern.chrome.refresh()
	return items
end

-- The companion's popup (popup.luau) is open from a widget click until the companion reports it closed.
local popup_open, popup_targets = false, {}
local function write_popup(cx): boolean
	local model, targets = Popup.model(widget_inventory, S.presence, cx.session:focused(), S.workspace_sort,
		#widget_failures > 0, widget_stale)
	popup_targets = targets
	return Popup.write(model)
end
local function refresh_popup(cx)
	if popup_open and write_popup(cx) then cx:action("plugin." .. Popup.COMPANION .. ".refresh") end
end

local function first_content(tree, mine): number?
	if not tree then
		return nil
	end
	if tree.pane then
		return if mine[tree.pane] then nil else tree.pane
	end
	for _, child in tree do
		if type(child) == "table" then
			local found = first_content(child, mine)
			if found then
				return found
			end
		end
	end
	return nil
end

local function sidebar_side(): string
	return if tern.kv.get("sidebar_side") == "left" then "left" else "right"
end

-- Find the outer content edge through nested horizontal/vertical splits, without rearranging content.
-- Also return our pane's outer edge so reconciliation leaves an already-correct layout alone.
local function edge_content(tree, mine, side, lo: number, hi: number)
	if not tree then return nil, nil, nil end
	if tree.pane then
		local edge = if side == "right" then hi else lo
		if mine[tree.pane] then return nil, nil, edge end
		return tree.pane, edge, nil
	end
	local mid = lo + (hi - lo) * (tonumber(tree.ratio) or 0.5)
	local horizontal = tree.split == "right"
	local a, ae, own_a = edge_content(tree[1], mine, side, lo, if horizontal then mid else hi)
	local b, be, own_b = edge_content(tree[2], mine, side, if horizontal then mid else lo, hi)
	local own = own_a or own_b
	if not a then return b, be, own end
	if not b then return a, ae, own end
	if (side == "right" and be >= ae) or (side == "left" and be < ae) then return b, be, own end
	return a, ae, own
end

-- Share of its tab's width a pane holds, from the split ratios on the way to it; nil when it is not there.
local function width_share(tree, pane: number): number?
	if not tree then return nil end
	if tree.pane then return if tree.pane == pane then 1 else nil end
	local ratio = tonumber(tree.ratio) or 0.5
	for i, child in { tree[1], tree[2] } do
		local share = width_share(child, pane)
		if share then
			return if tree.split == "right" then share * (if i == 1 then ratio else 1 - ratio) else share
		end
	end
	return nil
end

-- Columns across a whole tab, learned from each measured sidebar width; tabs in a window share it.
local tab_cols: number? = nil
local function learn_tab_cols(cx, pane: number, cols: number)
	local tab = cx.session:tab_of(pane)
	local layout = tab and cx.session:layout(tab)
	local share = layout and width_share(layout.root, pane)
	if share and share > 0 and share < 1 then tab_cols = cols / share end
end

-- The workspace holding the focused pane, so its row can be highlighted.
local function track_active(cx)
	local focused = cx.session:focused()
	local info = focused and cx.session:pane(focused)
	local found = Store.locate(S, info and info.cwd)
	if found and found.name ~= S.active_ws then
		S.active_ws = found.name
		return true
	elseif not found and S.active_ws ~= nil then
		S.active_ws = nil
		return true
	end
	return false
end
-- The native blocks live in the host VM; only the window can observe sessions and tabs. Send stable,
-- root-independent metadata to each navigator, without a dev CLI read or an all-window absence claim.
local presence_targets, presence_sent = {}, {}
local preview_presence_payload
local function publish_presence(cx, force: boolean?)
	local observation = WorkspaceSessions.observe(cx)
	Store.set_presence(S, observation)
	local payload = tern.json.encode(observation)
	local focused = cx.session:focused()
	if payload ~= preview_presence_payload or focused ~= preview_focus then
		preview_presence_payload = payload
		update_widget_preview(focused)
		refresh_popup(cx)
	end
	local ok, panes = pcall(function() return cx.session:panes() end)
	if ok then
		local tabs = {}
		for _, tab in observation.tabs do tabs[tab.id] = true end
		local targets = {}
		for _, pane in panes do
			if pane.block == KIND and pane.tab and tabs[pane.tab] then targets[pane.pane] = true end
		end
		-- Inspection failures still invalidate the last known recipients' positive observations.
		if observation.available then presence_targets = targets end
	end
	for pane in presence_targets do
		if force or presence_sent[pane] ~= payload then
			local sent = pcall(function()
				cx.session:event(pane, { ev = "action", act = "presence.snapshot", value = payload })
			end)
			if sent then presence_sent[pane] = payload else presence_targets[pane], presence_sent[pane] = nil, nil end
		end
	end
	for pane in presence_sent do if not presence_targets[pane] then presence_sent[pane] = nil end end
end


local function navigator_key(current): string
	return "navigator:" .. tostring(current.host) .. ":" .. tostring(current.id)
end

-- A manually parked navigator can still be recovered on explicit show.
open_navigator = function(cx, action: string?, value: string?, sidebar: boolean, focus: boolean, place: boolean?)
	if not migrated then
		migrated = true
		-- Retire only this plugin's obsolete persistent surfaces, never shells or content panes.
		for _, panel in cx.canvas:list() do
			if panel.owner == OWNER and panel.title == "dev" then cx.layout:close(panel.pane) end
		end
		for _, pane in cx.session:panes() do
			if pane.block == OWNER .. ".settings" then cx.layout:close(pane.pane) end
		end
	end
	if sidebar and focus then tern.kv.set("sidebar", true) end
	local current = cx.sessions:current()
	local key = navigator_key(current)
	local cached = tern.kv.get(key)
	local info = cached and cx.session:pane(cached)
	if not info or info.block ~= KIND then
		info = nil
		local tabs = {}
		for _, tab in cx.session:tabs() do tabs[tab.id] = tab.session end
		for _, pane in cx.session:panes() do
			if pane.block == KIND and pane.tab and tabs[pane.tab] == current.id then info = pane break end
		end
	end
	local focused = cx.session:focused()
	local tab = focused and cx.session:tab_of(focused)
	local layout = tab and cx.session:layout(tab)
	local mine = owned(cx)
	local anchor = if focused and not mine[focused] then focused else first_content(layout and layout.root, mine)
	local dir = if sidebar then sidebar_side() else "right"
	local content_edge, own_edge
	if sidebar then
		anchor, content_edge, own_edge = edge_content(layout and layout.root, mine, dir, 0, 1)
	end
	if not anchor and not info then return nil end
	local pane = info and info.pane
	local target_cols = preferred_widths[key] or SIDEBAR_COLS
	local placed = false
	if pane then
		local was_parked = info.parked
		if info.parked then
			local ok, why = cx.layout:unpark(pane, { focus = false })
			if not ok then cx:toast("error", "Could not show dev", tostring(why)) return nil end
		end
		local wrong_edge = sidebar and own_edge and content_edge
			and (if dir == "right" then own_edge < content_edge - 0.000001 else own_edge > content_edge + 0.000001)
		if anchor and ((place and not info.floating) or was_parked or cx.session:tab_of(pane) ~= tab or wrong_edge) then
			-- A move splits its target in half. Size it in the same call, or Tern paints the half-width split
			-- before the measured resize below shrinks it (seen as an opening animation on every tab switch).
			if not cx.layout:move(pane, anchor, dir, { focus = focus }) then
				cx:toast("error", "Could not move dev to this tab")
				return nil
			end
			if sidebar and tab_cols then
				-- Right after a move Tern converts cells against the old geometry, so one resize can overshoot.
				-- Read the share back and correct with the observed rate; nothing paints until the call returns.
				local grow = if dir == "right" then "left" else "right"
				local want = target_cols / tab_cols
				local per_cell = 1 / tab_cols
				local function share(): number?
					local now = cx.session:layout(tab)
					return now and width_share(now.root, pane)
				end
				-- The rate drifts between steps (seen: six to seven resizes to settle); stop when it lands or stalls.
				for _ = 1, 12 do
					local before = share()
					if not before then break end
					local cells = math.floor((want - before) / per_cell + 0.5)
					if cells == 0 or not cx.layout:resize(pane, grow, cells) then break end
					local after = share()
					if not after or after == before then break end
					per_cell = (after - before) / cells
				end
			end
			placed = true
		end
		if action then cx.session:event(pane, { ev = "action", act = action, value = value }) end
		if focus then cx.layout:focus(pane) end
	else
		local args = if action then { if action == "create" then "create" else action } else nil
		if args and value then table.insert(args, value) end
		pane = cx:new_block(KIND, args, "beside", {
			target = anchor, dir = dir,
			ratio = if sidebar then PANEL_RATIO else 0.5, focus = focus,
		})
		if not pane then cx:toast("error", "The dev navigator is not loaded on this host", "Reload the plugin and try again.") return nil end
		placed = true
	end
	tern.kv.set(key, pane)
	if sidebar then
		sidebar_navigators[key] = { pane = pane, tab = tab }
	else
		sidebar_navigators[key] = nil
	end
	if sidebar and placed then
		width_serial += 1
		preferred_widths[key] = target_cols
		width_requests[pane] = {
			tab = tab, dir = dir, request = tostring(width_serial), target = target_cols,
			fresh = info == nil, seen = {},
		}
		cx.session:event(pane, { ev = "action", act = "sidebar.measure", value = tostring(width_serial) })
	end
	return pane
end

local function set_surface(cx, value: string, focus: boolean)
	tern.kv.set("surface", value)
	tern.kv.set("sidebar", value == "sidebar")
	if value ~= "floating" then
		for _, pane in cx.session:panes() do
			if pane.block == KIND and pane.floating then cx.layout:dock(pane.pane) end
		end
	end
	local pane = open_navigator(cx, nil, nil, value == "sidebar", focus, true)
	local info = pane and value == "floating" and cx.session:pane(pane)
	if info and not info.floating then
		local ok, why = cx.layout:float(pane, nil, nil, { focus = focus, size = FLOAT_SIZE })
		if not ok then cx:toast("error", "Could not float dev", tostring(why)) end
	end
end

-- Parking keeps a live thumbnail in Tern's deck. Hide must remove the block like its X.
local function close_navigators(cx, include_parked: boolean)
	table.clear(sidebar_navigators)
	for _, pane in cx.session:panes() do
		if pane.block == KIND and (include_parked or not pane.parked) then
			width_requests[pane.pane] = nil
			cx.layout:close(pane.pane)
		end
	end
end

local function reconcile(cx)
	if enabled() then
		local key = navigator_key(cx.sessions:current())
		local tracked = sidebar_navigators[key]
		if tracked then
			local info = cx.session:pane(tracked.pane)
			if not info or info.parked then
				local tab_exists = false
				for _, tab in cx.session:tabs() do
					if tab.id == tracked.tab then tab_exists = true break end
				end
				if (info and info.parked) or tab_exists then
					-- Closing/parking the block means hide. A closed tab instead transfers the sidebar.
					tern.kv.set("sidebar", false)
					close_navigators(cx, false)
					tern.chrome.refresh()
					return
				end
			end
		end
		open_navigator(cx, nil, nil, true, false)
	elseif surface() == "sidebar" then
		close_navigators(cx, false)
	end
end

local function schedule()
	if pending_reconcile then
		return
	end
	pending_reconcile = true
	tern.timer(120, function(cx)
		pending_reconcile = false
		if cx then
			local ok, err = pcall(reconcile, cx)
			if not ok then
				tern.log.warn("devcli: reconcile failed: " .. tostring(err))
			end
			if track_active(cx) then
				for pane in owned(cx) do cx.session:event(pane, { ev = "action", act = "active", value = S.active_ws, root = S.active_root }) end
				draw(cx)
			end
			publish_presence(cx)
		end
	end)
end

local function show(cx)
	set_surface(cx, "sidebar", true)
	if S.loaded_at == nil and not S.loading then
		Store.refresh(S, cx)
	end
end

local function hide(cx)
	tern.kv.set("sidebar", false)
	-- Explicit Hide also clears deck cards left by older versions. Passive focus must respect manual parking.
	close_navigators(cx, true)
end

local function open_workspace(cx, name: string)
	local sidebar = surface() == "sidebar"
	if sidebar then tern.kv.set("sidebar", true) end
	open_navigator(cx, "ws", name, sidebar, true)
end

local function add_folder(cx, path: string, ws: string, ws_path: string, root: string?)
	local normalized_path = string.gsub(string.gsub(path, "\\", "/"), "/+$", "")
	local name = string.match(normalized_path, "[^/]+$")
	if not name or name == "." or name == ".." then
		cx:toast("error", "Cannot name this mount", path)
		return
	end
	local dest = ws_path .. "/" .. name
	for _, m in (S.status[ws] and S.status[ws].data and S.status[ws].data.mounts) or {} do
		if Store.norm(m.path) == Store.norm(name) then
			cx:toast("warning", "Folder already present", "Mount " .. name .. " already exists in " .. ws)
			return
		end
	end
	for _, f in S.folders[ws] or {} do
		if Store.norm(f.path) == Store.norm(dest) then
			cx:toast("warning", "Folder already present", "Folder already exists at " .. dest)
			return
		end
	end
	local exists_ok, exists = pcall(tern.fs.exists, dest)
	if not exists_ok then
		cx:toast("error", "Could not check the destination folder", tostring(exists))
		return
	elseif exists then
		cx:toast("warning", "Folder already present", dest)
		return
	end
	local command = DevCli.describe("add", { ws = ws, repo = path, path = name })
	if root then
		command ..= ' --root "' .. string.gsub(root, '"', '\\"') .. '"'
	end
	cx:pick({
		items = {
			{ label = "Run add", detail = command, icon = "plus", confirm = true },
			{ label = "Cancel", icon = "x", cancel = true },
		},
		placeholder = "Confirm exact command",
		icon = "warn",
		action = "confirm",
	}):next(function(choice, _, c)
		if not choice or not choice.confirm then return end
		DevCli.add({ root = root, cwd = ws_path, ws = ws, repo = path, path = name }, function(r, c2)
			local t = c2 or c or cx
			if r.ok then
				t:toast("success", "Repository added", dest)
				Store.refresh(S, t, true)
			else
				t:toast("error", Redaction.text(r.error.message), if r.error.detail ~= nil then Redaction.text(r.error.detail) else nil)
			end
		end)
	end)
end

local function local_files_host(host: string, cx): boolean
	if host == "" or string.lower(host) == "local" then return true end
	for _, known in cx.hosts:list() do
		if string.lower(known.name) == string.lower(host) then
			return known.kind == "local"
		end
	end
	return false
end

tern.files.button({
	id = OWNER .. "-add",
	title = "Add to dev workspace",
	icon = "plus",
	run = function(files, cx)
		if not local_files_host(files.host, cx) then
			cx:toast("error", "Cannot add from this Files host", "dev ws add runs locally; use a local Files pane.")
			return
		end
		local path = files.root
		if type(path) ~= "string" or path == "" then
			cx:toast("error", "No folder selected", "Open a local folder in Files first.")
			return
		end
		local found = Store.locate(S, path)
		if found then
			open_workspace(cx, found.name)
			return
		end
		local root = S.active_root
		local workspaces = table.clone(S.workspaces)
		DevCli.git_folder(path, function(repo, c)
			local t = c or cx
			if not repo then
				t:toast("error", "Not a Git repository", path)
				return
			end
			local items = {}
			for _, w in workspaces do
				table.insert(items, { label = w.name, detail = w.path, icon = "folder", ws_path = w.path, root = root })
			end
			if #items == 0 then
				t:toast("error", "No workspaces available", "Reload workspaces and try again.")
				return
			end
			t:pick({ items = items, placeholder = "Add repository to workspace", icon = "plus" })
				:next(function(choice, _, c2)
					if choice then add_folder(c2 or t, path, choice.label, choice.ws_path, choice.root) end
				end)
		end)
	end,
})

local function goto_workspace(cx)
		local items = {}
		local focused = cx.session:focused()
		local pane = focused and cx.session:pane(focused)
		local current = Store.locate(S, pane and pane.cwd)
		for _, w in S.workspaces do
			table.insert(items, { label = w.name, detail = w.path, icon = "folder", current = current == w })
		end
		if #items == 0 then
			cx:toast("info", "No workspaces", "Create a workspace with dev: New workspace.")
			return
		end
		cx:pick({ items = items, placeholder = "Go to workspace", icon = "folder", action = "open" })
			:next(function(choice, _, c)
				if choice then
					local w = Store.workspace(S, choice.label)
					if w then open_session(c or cx, w.name, w.path) end
				end
			end)
end

tern.command({
	id = "goto",
	title = "dev: Go to workspace",
	icon = "folder",
	keys = { "ctrl+alt+shift+f12" },
	run = function(cx)
		if S.loaded_at == nil then
			S.after_load = function(c)
				goto_workspace(c or cx)
			end
			Store.refresh(S, cx)
		else
			goto_workspace(cx)
		end
	end,
})

tern.command({
	id = "search",
	title = "dev: Search mirrors",
	icon = "search",
	run = function(cx)
		open_navigator(cx, "search", nil, surface() == "sidebar", true)
	end,
})

tern.command({
	id = "here",
	title = "dev: Show workspace here",
	icon = "folder-open",
	run = function(cx)
		local focused = cx.session:focused()
		local pane = focused and cx.session:pane(focused)
		local w = Store.locate(S, pane and pane.cwd)
		if w then open_workspace(cx, w.name) end
	end,
})

tern.command({
	id = "check",
	title = "dev: Check workspace remotes",
	icon = "refresh",
	run = function(cx)
		local focused = cx.session:focused()
		local pane = focused and cx.session:pane(focused)
		local w = Store.locate(S, pane and pane.cwd)
		if w then Store.check(S, cx, w.name, { refresh = true }, function() tern.chrome.refresh() end) end
	end,
})

-- The status line carries no dev segment: the widget in the bar is the only dev entry point.

local function open_panel(cx)
	set_surface(cx, "panel", true)
end

local function toggle_sidebar(cx)
	-- X can close the block before the deferred focus reconciliation has run.
	local tracked = sidebar_navigators[navigator_key(cx.sessions:current())]
	if enabled() and (not tracked or cx.session:pane(tracked.pane)) then
		hide(cx)
	else
		show(cx)
	end
	tern.chrome.refresh()
end

-- What "dev: Open" and a widget click in Open mode show: the chosen surface. The popup's Open dev only shows.
local function open_dev(cx, only_show: boolean?)
	local value = surface()
	if value ~= "sidebar" then
		set_surface(cx, value, true)
	elseif only_show then
		show(cx)
		tern.chrome.refresh()
	else
		toggle_sidebar(cx)
	end
end

-- Startup, focus, a minute poll and the explicit workspace command share one inventory reader. Widget
-- rendering only reads the formatted cache; native destinations are revalidated when a picker item is selected.
local INVENTORY_POLL_MS, INVENTORY_FOCUS_MS, INVENTORY_RETRY_MS = 60 * 1000, 20 * 1000, 10 * 1000
local inventory_generation, inventory_busy, inventory_read_at, inventory_retry = 0, false, nil, false

-- Paths and roots of an inventory: an unchanged read keeps the rows (and the ids an open card holds).
local function inventory_signature(list): string
	local parts = {}
	for _, w in list do table.insert(parts, w.name .. "\0" .. Store.norm(w.path) .. "\0" .. Store.norm(w.root)) end
	return table.concat(parts, "\n")
end

local function read_widget_inventory(cx, done)
	inventory_generation += 1
	local generation = inventory_generation
	inventory_busy = true
	local failures = {}
	-- `lost` names the roots whose read failed (nil: every root); their last good rows are kept.
	local function finish(here, inventory, lost)
		local current = generation == inventory_generation
		if current then
			inventory_busy, inventory_read_at = false, tern.now()
			if widget_inventory and (lost == nil or next(lost) ~= nil) then
				local seen = {}
				for _, w in inventory do seen[Store.norm(w.path)] = true end
				for _, w in widget_inventory do
					if (lost == nil or lost[Store.norm(w.root)]) and not seen[Store.norm(w.path)] then
						table.insert(inventory, w)
					end
				end
			end
			if widget_inventory and inventory_signature(widget_inventory) == inventory_signature(inventory) then
				inventory = widget_inventory
			end
			widget_inventory, widget_failures, widget_stale = inventory, failures, false
			Store.set_presence(S, WorkspaceSessions.observe(here))
			local signature = inventory_signature(inventory)
			if #failures == 0 and signature ~= saved_signature then
				-- Saved for the next window's first render; the fields are what dev already lists.
				local saved = {}
				for _, w in inventory do
					table.insert(saved, { name = w.name, path = w.path, root = w.root, root_label = w.root_label, createdAt = w.createdAt })
				end
				if pcall(tern.kv.set, INVENTORY_KEY, saved) then saved_signature = signature end
			end
		end
		local items = update_widget_preview(here.session:focused())
		refresh_popup(here)
		if current and #failures > 0 and not inventory_retry then
			inventory_retry = true
			tern.timer(INVENTORY_RETRY_MS, function(c)
				inventory_retry = false
				if c and not inventory_busy then read_widget_inventory(c) end
			end)
		end
		if done then done(inventory, failures, here, items) end
	end
	DevCli.roots(nil, function(result, c)
		local here = c or cx
		if not result.ok then
			table.insert(failures, tostring(result.error.message))
			finish(here, {}, nil)
			return
		end
		local roots, known = {}, {}
		for _, root in result.value do
			local path = Store.norm(root.path)
			if path ~= "" and not known[path] then
				known[path] = true
				table.insert(roots, root)
			end
		end
		-- The active root leads; every root is read at once so the slowest root sets the wait, not their sum.
		table.sort(roots, function(a, b)
			if (a.isActive == true) ~= (b.isActive == true) then return a.isActive == true end
			return (a.isDefault == true) and not (b.isDefault == true)
		end)
		if #roots == 0 then finish(here, {}, {}) return end
		local lists, pending, lost = {}, #roots, {}
		for index, root in roots do
			DevCli.workspaces({ root = root.path }, function(list, next_cx)
				if list.ok then
					lists[index] = list.value
				else
					lost[Store.norm(root.path)] = true
					table.insert(failures, root.path .. ": " .. tostring(list.error.message))
				end
				pending -= 1
				if pending > 0 then return end
				local inventory, seen = {}, {}
				for i, r in roots do
					for _, w in lists[i] or {} do
						local path = Store.norm(w.path)
						if path ~= "" and not seen[path] then
							seen[path] = true
							-- Do not recycle a row id when a new inventory replaces an open card.
							widget_serial += 1
							table.insert(inventory, {
								name = w.name, path = w.path, root = r.path, root_label = r.alias or r.path, createdAt = w.createdAt,
								row_id = "ws" .. tostring(widget_serial),
							})
						end
					end
				end
				finish(next_cx or here, inventory, lost)
			end)
		end
	end)
end

-- Rereads the hover inventory when it is old enough; a read already running is not duplicated.
local function refresh_widget_inventory(cx, max_age_ms: number)
	if not cx or inventory_busy then return end
	if inventory_read_at and tern.now() - inventory_read_at < max_age_ms then return end
	read_widget_inventory(cx)
end

-- Draws the inventory an earlier window saved at once, then refreshes it without blocking the card.
local function start_widget_preview(cx)
	if not widget_inventory and cx then
		local ok, saved = pcall(tern.kv.get, INVENTORY_KEY)
		local list = {}
		for _, w in if ok and type(saved) == "table" then saved else {} do
			if type(w) == "table" and type(w.name) == "string" and type(w.path) == "string" and type(w.root) == "string" then
				widget_serial += 1
				table.insert(list, {
					name = w.name, path = w.path, root = w.root,
					root_label = if type(w.root_label) == "string" then w.root_label else w.root,
					createdAt = if type(w.createdAt) == "string" then w.createdAt else nil,
					row_id = "ws" .. tostring(widget_serial),
				})
			end
		end
		if #list > 0 then
			widget_inventory, widget_stale = list, true
			saved_signature = inventory_signature(list)
			Store.set_presence(S, WorkspaceSessions.observe(cx))
			update_widget_preview(cx.session:focused())
		end
	end
	refresh_widget_inventory(cx, math.huge)
end

local function widget_menu(cx)
	read_widget_inventory(cx, function(inventory, failures, here, workspaces)
		workspaces = workspaces or {}
		if #workspaces == 0 then
			-- Tern refuses an empty picker; say why the list is empty instead.
			if #failures > 0 then
				here:toast("warning", "Workspaces unavailable", Redaction.text(table.concat(failures, "\n")))
			else
				here:toast("info", "No workspaces", "Create one with New in the dev sidebar.")
			end
			return
		end
		if not S.presence.available then table.insert(failures, "Native workspace observation is unavailable.") end
		if #failures > 0 then
			here:toast("warning", "Workspace list is incomplete", Redaction.text(table.concat(failures, "\n")))
		end
		here:pick({
			items = workspaces,
			placeholder = if #failures > 0 then "dev · Workspaces (partial)" else "dev · Workspaces",
			icon = "folder", action = "select",
		}):next(function(choice, _, c)
			if not choice then return end
			local selected = c or here
			if choice.workspace then
				if choice.observed then
					WorkspaceSessions.show_open(selected, choice.workspace, { workspaces = inventory })
				else
					WorkspaceSessions.open(selected, choice.workspace, { workspaces = inventory })
				end
			end
		end)
	end)
end

local function start_omp(cx, w)
	WorkspaceSessions.start_agent(cx, w, { workspaces = widget_inventory, opened = touch })
end

tern.on("widget_action", function(ev, cx)
	if ev.widget ~= "dev" then return false end
	if ev.row == "list" and ev.act == "all" then
		widget_menu(cx)
		return true
	end
	local w = widget_targets[ev.row]
	if not w then
		cx:toast("info", "Workspace list changed", "Choose the workspace again.")
	elseif ev.act == "go" then
		WorkspaceSessions.show_open(cx, w, { workspaces = widget_inventory })
	elseif ev.act == "open" then
		WorkspaceSessions.open(cx, w, { workspaces = widget_inventory })
	elseif ev.act == "omp" then
		start_omp(cx, w)
	else
		return false
	end
	return true
end)

-- A widget click shows the companion's popup, unless the settings choose Open or the companion is not installed.
local function widget_click(cx)
	if tern.kv.get("widget_click") == "open" or not Popup.available() then
		open_dev(cx)
		return
	end
	start_widget_preview(cx)
	Store.set_presence(S, WorkspaceSessions.observe(cx))
	if not write_popup(cx) then
		open_dev(cx)
		return
	end
	popup_open = true
	cx:action("plugin." .. Popup.COMPANION .. ".toggle")
end

-- The companion's choice (Popup.take_request); every action runs here, where the data lives.
local function popup_request(cx)
	local request = Popup.take_request()
	if not request then return end
	local act, id = request.act, request.id
	if act == "sort" then
		if Store.workspace_sorts[id] then
			S.workspace_sort = id
			tern.kv.set("workspace_sort", id)
			tern.kv.set("changed", tern.now())
			refresh_popup(cx)
		end
		return
	end
	popup_open = false
	if act == "panel" then
		open_dev(cx, true)
	elseif act == "all" then
		widget_menu(cx)
	elseif act == "go" or act == "agent" or act == "open" or act == "omp" then
		local w = popup_targets[id]
		if not w then
			cx:toast("info", "Workspace list changed", "Choose the workspace again.")
		elseif act == "open" then
			WorkspaceSessions.open(cx, w, { workspaces = widget_inventory })
		elseif act == "omp" then
			start_omp(cx, w)
		else
			WorkspaceSessions.show_open(cx, w, { workspaces = widget_inventory })
		end
	end
end

tern.command({ id = "menu", title = "dev: Workspaces", icon = "folder", run = widget_menu })
tern.command({ id = "widget", title = "dev: Workspaces popup", icon = "layers", run = widget_click })
tern.command({ id = "popover_request", title = "dev: Apply popup choice", icon = "layers", run = popup_request })
tern.chrome.widget("dev", {
	name = "dev",
	description = "Click for the workspaces popup, or dev itself (see dev settings). Hover to switch workspaces or start OMP.",
	icon = "folder",
	render = function(_pane)
		return {
			text = widget_text, tone = if widget_text ~= "dev" then "warn" elseif enabled() then "accent" else nil,
			title = "Workspaces", card = widget_card,
			command = "plugin." .. OWNER .. ".widget",
		}
	end,
})

tern.command({
	id = "open",
	title = "dev: Open",
	icon = "folder",
	keys = { "ctrl+alt+shift+d" },
	run = open_dev,
})

tern.command({ id = "sidebar", title = "dev: Toggle sidebar", icon = "sidebar", run = toggle_sidebar })

tern.command({ id = "panel", title = "dev: Open panel", icon = "folder", run = open_panel })

local function configure_environment(cx)
	local config = ShellEnv.config()
	cx:pick({
		placeholder = "Execution environment for dev",
		items = {
			{ label = "Inherited environment", detail = "Default. Never executes shell profiles.", kind = "inherited", current = config.mode ~= "shell" },
			{ label = "PowerShell profiles", detail = "Opt-in: executes profiles and prompt hooks in each command directory.", kind = "pwsh" },
			{ label = "Bash profiles", detail = "Opt-in: executes login/interactive startup files and prompt hooks.", kind = "bash" },
			{ label = "Zsh profiles", detail = "Opt-in: executes login/interactive startup files and prompt hooks.", kind = "zsh" },
		},
	}):next(function(choice, _, c)
		if not choice then return end
		local here = c or cx
		if choice.kind == "inherited" then
			ShellEnv.configure(nil, nil)
			tern.kv.set("changed", tern.now())
			Store.refresh(S, here, true)
			here:toast("success", "Using Tern's inherited environment", "No shell profiles will be executed.")
			return
		end
		local suggested = if config.kind == choice.kind then config.shell else nil
		if not suggested and choice.kind ~= "pwsh" then suggested = tern.getenv("SHELL") end
		if not suggested and choice.kind == "pwsh" and tern.runtime.os == "windows" then
			local programs = tern.getenv("ProgramFiles")
			if programs then suggested = programs .. "/PowerShell/7/pwsh.exe" end
		end
		here:prompt({ value = suggested, placeholder = "Absolute path to the " .. choice.kind .. " executable", action = "review" })
			:next(function(path, _, c2)
				if type(path) ~= "string" or path == "" then return end
				local review = c2 or here
				review:pick({
					placeholder = "Allow profile execution by " .. path .. "?",
					items = {
						{ label = "Cancel", detail = "Keep the current execution environment." },
						{ label = "Enable profile execution", enable = true, detail = "Runs ALL startup commands, including credential tools. Captured variables stay only in memory; cached per directory until refreshed." },
					},
				}):next(function(consent, _, c3)
					if not consent or not consent.enable then return end
					local target = c3 or review
					local ok, err = ShellEnv.configure(choice.kind, path)
					if not ok then target:toast("error", "Environment not changed", err) return end
					tern.kv.set("changed", tern.now())
					Store.refresh(S, target, true)
					target:toast("success", "Shell initialization enabled", "Refresh environment in dev settings after changing toolchain configuration.")
				end)
			end)
	end)
end

tern.command({ id = "environment", title = "dev: Execution environment", icon = "terminal", run = configure_environment })

tern.command({
	id = "settings",
	title = "dev: Settings",
	icon = "sliders",
	run = function(cx)
		effect(cx, "settings", {})
	end,
})

tern.command({
	id = "new",
	title = "dev: New workspace",
	icon = "folder-plus",
	run = function(cx)
		open_navigator(cx, "create", nil, surface() == "sidebar", true)
	end,
})

tern.command({
	id = "refresh",
	title = "dev: Reload workspaces",
	icon = "refresh",
	run = function(cx)
		tern.kv.set("changed", tern.now())
		Store.refresh(S, cx, true)
	end,
})


local function decode(s: string): string
	return (string.gsub(string.gsub(s, "%+", " "), "%%(%x%x)", function(h)
		return string.char(tonumber(h, 16) :: number)
	end))
end

-- `devcli://<kind>?k=v&…` from the host block.
tern.route.link(function(link, cx)
	local kind, query = string.match(link.url, "^devcli://([%w%._-]+)%??(.*)$")
	if not kind then
		return nil
	end
	local data = {}
	for k, v in string.gmatch(query, "([^&=]+)=([^&]*)") do
		data[decode(k)] = decode(v)
	end
	if kind == "presence.refresh" then
		publish_presence(cx, true)
		-- A freshly created host block may not have mounted when its first event was sent.
		for pane, pending in width_requests do
			cx.session:event(pane, { ev = "action", act = "sidebar.measure", value = pending.request })
		end
	elseif kind == "sidebar.width" then
		local pane, cols = tonumber(data.pane), tonumber(data.cols)
		local pending = pane and width_requests[pane]
		-- A new block can report its initial resize before it receives sidebar.measure.
		-- Only moves have an old geometry that requires a matching measurement token.
		local initial = pending and pending.fresh and not data.request and link.pane == pane
		local answers = pending and (initial or pending.request == data.request)
		-- A stray report during a pending measurement, or an answer repeating a width already seen, predates a
		-- resize already issued; learning from it would misjudge the tab width, so only fresh answers and plain
		-- divider drags count.
		local fresh_answer = answers and not (cols and pending.seen[cols])
		if pane and cols and cols > 0 and (fresh_answer or (not pending and not data.request)) then
			learn_tab_cols(cx, pane, cols)
		end
		if answers then
			local info = cx.session:pane(pane)
			if not enabled() or not info or info.block ~= KIND or info.tab ~= pending.tab or info.parked
				or cols == pending.target or (cols and (cols <= 0 or pending.seen[cols])) then
				width_requests[pane] = nil
			elseif not cols then
				-- Tern can omit the initial resize after switching tabs. Move the divider
				-- one cell once to get a real measurement, never the placeholder width.
				if pending.fresh and not pending.probed and link.pane == pane then
					pending.probed = true
					if not cx.layout:resize(pane, if pending.dir == "right" then "left" else "right", 1) then
						width_requests[pane] = nil
					end
				end
			else
				pending.seen[cols] = true
				local delta = pending.target - cols
				if pending.delta and pending.delta * delta < 0 and math.abs(delta) > 1 then
					delta = if delta > 0 then math.floor(delta / 2) else math.ceil(delta / 2)
				end
				pending.delta = delta
				if cx.layout:resize(pane, if pending.dir == "right" then "left" else "right", delta) then
					-- Read back the actual width: cell-to-divider conversion can round or clamp.
					cx.session:event(pane, { ev = "action", act = "sidebar.measure", value = pending.request })
				else
					width_requests[pane] = nil
				end
			end
		elseif not pending and not data.request and pane and cols and cols > 0 then
			local info = cx.session:pane(pane)
			if enabled() and info and info.block == KIND and not info.parked then
				-- Keep the measured width across close/reopen, not the transient pane id.
				local key = navigator_key(cx.sessions:current())
				local tracked = sidebar_navigators[key]
				if tracked and tracked.pane == pane then preferred_widths[key] = cols end
			end
		end
	elseif kind == "refresh" then
		Store.refresh(S, cx)
	elseif kind == "environment" then
		configure_environment(cx)
	elseif kind == "environment.refresh" then
		ShellEnv.refresh()
		tern.kv.set("changed", tern.now())
		Store.refresh(S, cx, true)
	elseif kind == "show" then
		local workspace = Store.workspace(S, data.name)
		if not workspace then
			cx:toast("error", "Workspace is not available", tostring(data.name or ""))
		elseif data.path and Store.norm(data.path) ~= Store.norm(workspace.path) then
			cx:toast("error", "Workspace root mismatch", "Reload workspaces and try again.")
		else
			open_workspace(cx, workspace.name)
		end
	elseif kind == "surface" then
		set_surface(cx, if data.value == "panel" or data.value == "floating" then data.value else "sidebar", false)
	elseif kind == "sidebar.side" and (data.value == "left" or data.value == "right") then
		tern.kv.set("sidebar_side", data.value)
		if enabled() then set_surface(cx, "sidebar", false) end
	else
		effect(cx, kind, data)
	end
	return { handled = true }
end)

local function check_focused(cx)
	if not cx then return end
	local focused = cx.session:focused()
	local pane = focused and cx.session:pane(focused)
	local w = Store.locate(S, pane and pane.cwd)
	if w then Store.check(S, cx, w.name, { max_age = 60 }, function() tern.chrome.refresh() end) end
	tern.chrome.refresh()
end

for _, name in { "agent_state", "agent_finished" } do
	tern.on(name, function(ev, cx)
		WorkspaceSessions.agent_event(ev)
		if ev.result and cx.session:focused() == ev.pane then WorkspaceSessions.seen(ev.pane) end
		publish_presence(cx)
	end)
end

tern.on("focus", function(ev, cx)
	WorkspaceSessions.seen(ev.pane)
	schedule()
	check_focused(cx)
	refresh_widget_inventory(cx, INVENTORY_FOCUS_MS)
end)

for _, name in { "tab_created", "tab_closed", "pane_created", "pane_closed", "cwd", "title", "session_ended" } do
	tern.on(name, function(ev, cx)
		if name == "pane_closed" then
			width_requests[ev.pane] = nil
			WorkspaceSessions.agent_event({ pane = ev.pane, result = "closed" })
		end
		schedule()
		check_focused(cx)
	end)
end

-- Best effort: a `dev …` typed in a shell may have changed workspaces. Needs shell integration (OSC 133),
-- and sees the line as typed; the primary refresh is each action's own callback plus the poll.
tern.on("command_finished", function(ev, cx)
	if enabled() and type(ev.line) == "string" and string.match(ev.line, "^%s*dev%s") then
		Store.refresh(S, cx)
	end
end)

tern.on("window_start", function(cx)
	Store.refresh(S, cx)
	start_widget_preview(cx)
	schedule()
	check_focused(cx)
end)

-- Reload creates a new window VM without replaying window_start.
tern.timer(0, function(cx)
	start_widget_preview(cx)
	schedule()
end)

local function poll(cx)
	if cx and enabled() and next(owned(cx)) ~= nil then
		Store.refresh(S, cx)
	end
	refresh_widget_inventory(cx, INVENTORY_POLL_MS - 1000)
	tern.timer(POLL_MS, poll)
end
tern.timer(POLL_MS, poll)

-- Metadata-only recovery for changes whose events were not delivered to this window. Unchanged snapshots
-- are not republished, and unavailable coverage never turns into a "closed" workspace.
local function presence_poll(cx)
	if cx and (widget_inventory or enabled() or next(presence_targets) ~= nil) then publish_presence(cx) end
	tern.timer(2 * 1000, presence_poll)
end
tern.timer(2 * 1000, presence_poll)
