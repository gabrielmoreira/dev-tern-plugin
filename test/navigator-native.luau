--!nonstrict
-- Native dialog cancellation must retain the inspected collection and its query.
local process = require("@lune/process")
local Shim = require("./shim")
local base = string.gsub(process.cwd, "\\", "/")
local Dev = Shim.load(base .. "/devcli.luau")
local function answer(value)
	return function(_, done) done({ ok = true, value = value }, nil) end
end
Dev.roots = answer({})
Dev.current = answer({ root = "/navigator-fixture", source = "default" })
Dev.workspaces = answer({})
Dev.mirrors = answer({})
Dev.worksets = answer({})
Dev.labels = answer({})
Dev.catalog = answer({})
Shim.load(base .. "/host.luau")
local panel = Shim.blocks.panel
local cx = { pane = 880, render = function() end, frame = function() end, open = function() end, toast = function() end }
table.insert(Shim.panes, { pane = cx.pane })
local state = panel.init(cx, {}, nil)
panel.resize(state, 80, 30, cx)
state.store.screen = "prs"
state.fields.f_filter = { text = "review é😀", cursor = #"review é😀" }
panel.event(state, { ev = "action", act = "create" }, cx)
assert(state.store.screen == "prs", "Opening New must not replace the inspected pull-request collection")
assert(#panel.view(state, cx).layer.c > 0, "New must be a floating dialog above the existing collection")
panel.key(state, { name = "escape" }, cx)
assert(state.store.modal == nil, "Escape must dismiss New")
assert(state.store.screen == "prs", "Cancel must return to the inspected pull-request collection")
assert(state.fields.f_filter.text == "review é😀", "Cancel must preserve the collection query, including Unicode")
panel.event(state, { ev = "action", act = "settings" }, cx)
assert(#panel.view(state, cx).layer.c > 0, "Settings must float over the same inspected collection")
panel.key(state, { name = "escape" }, cx)
assert(#panel.view(state, cx).layer.c == 0 and state.store.screen == "prs", "Escape must clear the dialog region without navigation")
for _ = 1, 3 do
	panel.event(state, { ev = "action", act = "settings" }, cx)
	panel.event(state, { ev = "action", act = "modal.close" }, cx)
	assert(#panel.view(state, cx).layer.c == 0, "Closing Settings must publish an empty layer, not retain its sheet")
	assert(state.fields.f_filter.text == "review é😀", "Repeated dialog dismissal must preserve the inspected query")
end
-- Settings offer the widget click (popup or open dev) and the floating surface, and persist each choice.
local function offers(node, act): boolean
	if type(node) ~= "table" then return false end
	for _, v in node do
		if v == act or offers(v, act) then return true end
	end
	return false
end
local opened_urls = {}
local settings_cx = table.clone(cx)
settings_cx.open = function(_, url) table.insert(opened_urls, url) end
Shim.kv.surface, Shim.kv.widget_click = nil, nil
panel.event(state, { ev = "action", act = "settings" }, settings_cx)
local sheet = panel.view(state, settings_cx).layer
assert(offers(sheet, "widget_click=popup") and offers(sheet, "widget_click=open") and offers(sheet, "surface=floating"),
	"Settings must offer the widget click choice and the floating surface")
panel.event(state, { ev = "action", act = "widget_click", value = "open" }, settings_cx)
assert(Shim.kv.widget_click == "open", "Choosing Open dev must persist the widget click")
panel.event(state, { ev = "action", act = "widget_click", value = "popup" }, settings_cx)
assert(Shim.kv.widget_click == "popup", "Choosing Popup must persist the widget click")
panel.event(state, { ev = "action", act = "surface", value = "floating" }, settings_cx)
assert(Shim.kv.surface == "floating" and opened_urls[#opened_urls] == "devcli://surface?value=floating",
	"Choosing Floating must persist it and let the window float dev")
panel.event(state, { ev = "action", act = "modal.close" }, settings_cx)
Shim.kv.surface, Shim.kv.widget_click = nil, nil
print("widget click and floating settings retained")
print("native modal context retained")

-- Placement and visibility survive focus changes in different sessions.
Shim.load(base .. "/window.luau")
local function focus(window)
	Shim.cx = window
	for _, handler in Shim.handlers.focus or {} do handler({}, window) end
	Shim.settle()
end
local failures = {}
local function expect(ok, message)
	if not ok then table.insert(failures, message) end
end
local first = Shim.window_cx()
Shim.cx = first
Shim.kv.sidebar, Shim.kv.surface = false, nil
Shim.commands.sidebar.run(first)
Shim.settle()
local first_pane = next(first.native_panes)
local second = Shim.window_cx()
second.sessions.current = function() return { id = 2, host = 0, name = "Second" } end
second.session.tabs = function() return { { id = 7, session = 2 } } end
focus(second)
local _, second_entry = next(second.native_panes)
assert(second_entry, "Enabled sidebar must appear when another session receives focus")
Shim.commands.sidebar.run(second)
expect(next(second.native_panes) == nil, "Hide must remove the current navigator from the session, including its deck")
focus(first)
expect(first.native_panes[first_pane] == nil, "Returning to another session after Hide must remove its old sidebar")
Shim.commands.sidebar.run(first)
local reopened, first_entry = next(first.native_panes)
Shim.commands.panel.run(first)
local placement = first.record.moves[#first.record.moves]
expect(placement and placement.pane == reopened and placement.dir == "right", "Open panel must place the reused navigator to the right")
first.tab = 8
local moves = #first.record.moves
focus(first)
expect(first_entry.info.tab == 7 and #first.record.moves == moves, "Explicit panel placement must not resume sidebar following on focus")
assert(#failures == 0, table.concat(failures, "\n"))
print("native navigator placement and cross-session hiding retained")

-- The sidebar's edge is a preference, not the side of whichever pane has focus.
local edge = Shim.window_cx()
Shim.cx = edge
Shim.kv.sidebar, Shim.kv.surface, Shim.kv.sidebar_side = false, nil, nil
local content = { split = "right", ratio = 0.5, { pane = 1 }, { split = "down", { pane = 2 }, { pane = 3 } } }
edge.session.layout = function() return { root = content } end
Shim.commands.sidebar.run(edge)
Shim.settle()
local created = edge.record.blocks[#edge.record.blocks]
local edge_pane = next(edge.native_panes)
local edge_failures = {}
local function edge_expect(ok, message)
	if not ok then table.insert(edge_failures, message) end
end
edge_expect(created.opts.dir == "right", "Sidebar must default to the right, without a saved preference")
edge_expect(created.opts.target == 3, "Sidebar must use the outer content edge, not the focused left pane")
edge.tab = 8
focus(edge)
local moved = edge.record.moves[#edge.record.moves]
edge_expect(moved and moved.dir == "right" and moved.target == 3 and edge.native_panes[edge_pane].info.tab == 8,
	"Following another tab must retain the right edge without creating a second navigator")
Shim.route({ url = "devcli://sidebar.side?value=left" }, edge)
edge_expect(Shim.kv.sidebar_side == "left", "Choosing Left must persist the side preference")
moved = edge.record.moves[#edge.record.moves]
edge_expect(moved and moved.dir == "left" and moved.target == 1, "Changing side must reposition the existing navigator")
edge.tab = 9
focus(edge)
moved = edge.record.moves[#edge.record.moves]
edge_expect(moved and moved.dir == "left" and moved.target == 1, "The saved Left preference must survive tab changes")
assert(#edge_failures == 0, table.concat(edge_failures, "\n"))
print("sidebar default, edge placement and side preference retained")

-- Default sizing is measured in terminal cells, and does not fight a later manual resize.
local sized = Shim.window_cx()
sized.session.layout = function() return { root = { pane = 1 } } end
local event = sized.session.event
local mounting = true
sized.session.event = function(self, pane, ev)
	if mounting and ev.act == "sidebar.measure" then mounting = false return end
	event(self, pane, ev)
end
local resizes = {}
sized.layout.resize = function(_, pane, dir, cells)
	local entry = sized.native_panes[pane]
	table.insert(resizes, { dir = dir, cells = cells })
	panel.resize(entry.state, entry.state.cols + cells, 30, entry.cx)
	return true
end
Shim.cx = sized
Shim.kv.sidebar, Shim.kv.surface, Shim.kv.sidebar_side = false, nil, nil
Shim.commands.sidebar.run(sized)
Shim.settle()
local sized_pane, sized_entry = next(sized.native_panes)
assert(#resizes == 1 and resizes[1].dir == "left" and resizes[1].cells == -34,
	"A new right sidebar must shrink from 80 to 46 terminal columns")
panel.resize(sized_entry.state, 61, 30, sized_entry.cx)
focus(sized)
assert(#resizes == 1, "Ordinary focus and manual resizing must not force the default width again")
local default_move = sized.layout.move
sized.layout.move = function(self, pane, target, dir, opts)
	local ok = default_move(self, pane, target, dir, opts)
	panel.resize(sized_entry.state, 80, 30, sized_entry.cx)
	return ok
end
sized.tab = 8
focus(sized)
assert(sized_entry.state.cols == 61, "Moving to another tab must preserve the manually chosen width")
panel.resize(sized_entry.state, 61, 30, sized_entry.cx)
Shim.route({ url = "devcli://sidebar.side?value=left" }, sized)
Shim.settle()
assert(resizes[#resizes].dir == "right", "A left sidebar must resize toward the content on its right")
assert(sized_entry.state.cols == 61, "Changing sides must preserve the manually chosen width")
panel.resize(sized_entry.state, 46, 30, sized_entry.cx)
local move = sized.layout.move
sized.layout.move = function(self, pane, target, dir, opts)
	local ok = move(self, pane, target, dir, opts)
	Shim.tern.timer(20, function() panel.resize(sized_entry.state, 90, 30, sized_entry.cx) end)
	return ok
end
sized.tab = 9
focus(sized)
assert(sized_entry.state.cols == 46, "Sizing must use the destination geometry, not the previous tab's stale width")
local resize = sized.layout.resize
sized.layout.resize = function(self, pane, dir, cells)
	return resize(self, pane, dir, cells + (if math.abs(cells) > 2 then (if cells < 0 then -2 else 2) else 0))
end
sized.tab = 10
focus(sized)
assert(sized_entry.state.cols == 46, "Divider rounding must converge on 46, rather than leave a narrower sidebar")
sized.layout.move = function(self, pane, target, dir, opts)
	local ok = move(self, pane, target, dir, opts)
	panel.resize(sized_entry.state, 45, 30, sized_entry.cx)
	return ok
end
sized.layout.resize = function(self, pane, dir, cells)
	local whole = math.modf(cells)
	if whole == 0 then return false end
	if sized_entry.state.cols == 45 and whole == 1 then whole = 2 end
	return resize(self, pane, dir, whole)
end
sized.tab = 11
focus(sized)
assert(sized_entry.state.cols == 46, "A one-column correction must not disappear when the native API uses whole cells")
print("sidebar default width is 46 terminal columns without overriding manual resizing")
panel.resize(sized_entry.state, 59, 30, sized_entry.cx)
Shim.commands.sidebar.run(sized)
focus(sized)
assert(next(sized.native_panes) == nil, "A focus event must not restore a hidden sidebar or leave a deck card")
-- On a fresh mount Tern can deliver resize without delivering either measurement event.
local function drop_measure(self, pane, ev)
	if ev.act ~= "sidebar.measure" then event(self, pane, ev) end
end
sized.session.event = drop_measure
Shim.commands.sidebar.run(sized)
Shim.settle()
local _, restored = next(sized.native_panes)
panel.resize(restored.state, 36, 30, restored.cx)
Shim.settle()
assert(restored.state.cols == 59 and sized.record.blocks[#sized.record.blocks].opts.dir == "left",
	"Reopening must restore the chosen width and edge on a fresh block")

-- A tab revealed by Go to may not deliver an initial resize. The host still reports
-- a provisional 80 in cx.cols even when the new split is only 36 cells wide.
Shim.commands.sidebar.run(sized)
sized.session.event = event
local resize = panel.resize
panel.resize = nil
Shim.commands.sidebar.run(sized)
panel.resize = resize
local _, unmeasured = next(sized.native_panes)
unmeasured.cx.cols = 80
local actual = 36
sized.layout.resize = function(_, pane, _, cells)
	actual += cells
	local entry = sized.native_panes[pane]
	panel.resize(entry.state, actual, 30, entry.cx)
	return true
end
Shim.settle()
assert(actual == 59, "An unmeasured split must recover the chosen width without trusting provisional cx.cols")
Shim.commands.sidebar.run(sized)

-- The native close button is a visibility choice, not a missing pane to recreate.
local dismissed = Shim.window_cx()
Shim.cx = dismissed
Shim.kv.sidebar, Shim.kv.surface = false, nil
Shim.commands.sidebar.run(dismissed)
Shim.settle()
local dismissed_id = next(dismissed.native_panes)
dismissed.native_panes[dismissed_id] = nil
for _, handler in Shim.handlers.pane_closed or {} do handler({ pane = dismissed_id }, dismissed) end
focus(dismissed)
assert(next(dismissed.native_panes) == nil and Shim.kv.sidebar == false,
	"Closing the sidebar block must keep it closed instead of recreating it")
Shim.commands.sidebar.run(dismissed)
Shim.settle()
assert(next(dismissed.native_panes) ~= nil and Shim.kv.sidebar == true,
	"An explicit toggle must reopen a manually closed sidebar")
local just_closed = next(dismissed.native_panes)
dismissed.layout:close(just_closed)
for _, handler in Shim.handlers.pane_closed or {} do handler({ pane = just_closed }, dismissed) end
Shim.commands.sidebar.run(dismissed)
Shim.settle()
assert(next(dismissed.native_panes) ~= nil and Shim.kv.sidebar == true,
	"Clicking immediately after X must reopen without waiting for focus reconciliation")

local parked = Shim.window_cx()
Shim.cx = parked
Shim.kv.sidebar, Shim.kv.surface = false, nil
Shim.commands.sidebar.run(parked)
Shim.settle()
local parked_id = next(parked.native_panes)
parked.layout:park(parked_id)
focus(parked)
assert(parked.native_panes[parked_id].info.parked and Shim.kv.sidebar == false,
	"Manually parking the sidebar must not make focus reconciliation unpark it")

local tab_closed = Shim.window_cx()
Shim.cx = tab_closed
Shim.kv.sidebar, Shim.kv.surface = false, nil
Shim.commands.sidebar.run(tab_closed)
Shim.settle()
local lost_id = next(tab_closed.native_panes)
tab_closed.native_panes[lost_id] = nil
tab_closed.tab = 8
tab_closed.session.tabs = function() return { { id = 8, session = 1 } } end
tab_closed.session.layout = function() return { root = { pane = 1 } } end
for _, handler in Shim.handlers.pane_closed or {} do handler({ pane = lost_id }, tab_closed) end
focus(tab_closed)
assert(next(tab_closed.native_panes) ~= nil and Shim.kv.sidebar == true,
	"Closing a whole tab must keep the enabled sidebar following the remaining tab")
print("native close and park remain hidden; closing a tab retains sidebar following")

-- Following a tab must not show the half-width split a move creates: the sidebar takes its width in the
-- same call as the move, before any measurement round trip (which Tern paints in between).
local follow = Shim.window_cx()
Shim.cx = follow
Shim.kv.sidebar, Shim.kv.surface, Shim.kv.sidebar_side = false, nil, nil
local TOTAL = 200
local function sidebar_pane() return next(follow.native_panes) end
-- Its own session: earlier scenarios leave a chosen width remembered for session 1.
follow.sessions.current = function() return { id = 3, host = 0, name = "Follow" } end
follow.session.tabs = function() return { { id = follow.tab or 7, session = 3 } } end
follow.session.layout = function(_, tab)
	local pane = sidebar_pane()
	local entry = pane and follow.native_panes[pane]
	if not entry or entry.info.tab ~= tab then return { root = { pane = 1 } } end
	local cols = (entry.state and entry.state.cols) or 80
	return { root = { split = "right", ratio = 1 - cols / TOTAL, { pane = 1 }, { pane = pane } } }
end
local follow_log = {}
local follow_event = follow.session.event
follow.session.event = function(self, pane, ev)
	if ev.act == "sidebar.measure" then table.insert(follow_log, "measure") end
	follow_event(self, pane, ev)
end
follow.layout.resize = function(_, pane, _, cells)
	local entry = follow.native_panes[pane]
	table.insert(follow_log, "resize " .. tostring(cells))
	panel.resize(entry.state, entry.state.cols + cells, 30, entry.cx)
	return true
end
Shim.commands.sidebar.run(follow)
Shim.settle()
local follow_entry = follow.native_panes[sidebar_pane()]
assert(follow_entry.state.cols == 46, "The sidebar starts at 46 columns")
local plain_move = follow.layout.move
follow.layout.move = function(self, pane, target, dir, opts)
	local ok = plain_move(self, pane, target, dir, opts)
	table.insert(follow_log, "move")
	-- A move splits its target in half.
	panel.resize(follow_entry.state, TOTAL / 2, 30, follow_entry.cx)
	return ok
end
table.clear(follow_log)
follow.tab = 8
focus(follow)
assert(follow_log[1] == "move" and follow_log[2] == "resize -54",
	"The sidebar must shrink to its width in the same call as the move, got " .. table.concat(follow_log, ", "))
assert(follow_entry.state.cols == 46, "Following a tab keeps 46 columns")
print("following a tab never shows the half-width split")
