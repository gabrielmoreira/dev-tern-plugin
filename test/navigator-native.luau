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
state.store.screen = "prs"
state.fields.f_filter = { text = "review é😀" }
panel.event(state, { ev = "action", act = "create" }, cx)
assert(state.store.screen == "prs", "Opening New must not replace the inspected pull-request collection")
assert(#panel.model(state, cx).layer.c > 0, "New must be a floating dialog above the existing collection")
panel.key(state, { name = "escape" }, cx)
assert(state.store.modal == nil, "Escape must dismiss New")
assert(state.store.screen == "prs", "Cancel must return to the inspected pull-request collection")
assert(state.fields.f_filter.text == "review é😀", "Cancel must preserve the collection query, including Unicode")
panel.event(state, { ev = "action", act = "settings" }, cx)
assert(#panel.model(state, cx).layer.c > 0, "Settings must float over the same inspected collection")
panel.key(state, { name = "escape" }, cx)
assert(#panel.model(state, cx).layer.c == 0 and state.store.screen == "prs", "Escape must clear the dialog region without navigation")
for _ = 1, 3 do
	panel.event(state, { ev = "action", act = "settings" }, cx)
	panel.event(state, { ev = "action", act = "modal.close" }, cx)
	assert(#panel.model(state, cx).layer.c == 0, "Closing Settings must publish an empty layer, not retain its sheet")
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
local sheet = panel.model(state, settings_cx).layer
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

-- Tabs `total` cells wide whose layout answers like Tern's: a split keeps shares, a resize shows at once, and the
-- block hears nothing about its size.
local function geometry(window, session: number, total: number)
	local g = { total = total, cols = 0, side = "right", rate = 1, log = {} }
	window.sessions.current = function() return { id = session, host = 0, name = "Sized" } end
	window.session.tabs = function() return { { id = window.tab or 7, session = session } } end
	window.session.layout = function(_, tab)
		local pane, entry = next(window.native_panes)
		if not entry or entry.info.tab ~= tab then return { root = { pane = 1 } } end
		local share = g.cols / g.total
		return { root = if g.side == "right" then { split = "right", ratio = 1 - share, { pane = 1 }, { pane = pane } }
			else { split = "right", ratio = share, { pane = pane }, { pane = 1 } } }
	end
	local new_block, move = window.new_block, window.layout.move
	window.new_block = function(self, kind, args, how, opts)
		g.cols, g.side = opts.ratio * g.total, opts.dir
		table.insert(g.log, "new")
		return new_block(self, kind, args, how, opts)
	end
	window.layout.move = function(self, pane, target, dir, opts)
		g.cols, g.side = g.total / 2, dir -- a move splits its target in half
		table.insert(g.log, "move")
		return move(self, pane, target, dir, opts)
	end
	window.layout.resize = function(_, _pane, dir, cells)
		assert(cells == math.floor(cells) and cells ~= 0, "Tern resizes by whole cells")
		g.cols += (if dir == (if g.side == "right" then "left" else "right") then cells else -cells) * g.rate
		table.insert(g.log, "resize")
		return true
	end
	return g
end
local function near(g, want: number, message: string)
	assert(math.abs(g.cols - want) <= 0.51, message .. ", got " .. tostring(g.cols))
end

local sized = Shim.window_cx()
local tabs = geometry(sized, 4, 200)
Shim.cx = sized
Shim.kv.sidebar, Shim.kv.surface, Shim.kv.sidebar_side = false, nil, nil
Shim.commands.sidebar.run(sized)
-- Before any settle: Tern paints as soon as the call returns.
near(tabs, 46, "A new sidebar must be 46 cells wide in the call that opens it")
Shim.settle()
table.clear(tabs.log)
sized.tab = 8
focus(sized)
assert(tabs.log[1] == "move" and tabs.log[2] == "resize", "Following a tab must size the sidebar right after the move")
near(tabs, 46, "Following a tab keeps 46 cells")
-- A wider window keeps the share, not the cells. That is not a choice of width.
tabs.total, tabs.cols = 400, tabs.cols * 2
sized.tab = 9
focus(sized)
near(tabs, 46, "A resized window must not be taken for a dragged divider")
tabs.total, tabs.cols = 200, tabs.cols / 2
sized.tab = 10
focus(sized)

tabs.cols = 61 -- the user drags the divider
table.clear(tabs.log)
focus(sized)
assert(#tabs.log == 0 and tabs.cols == 61, "Ordinary focus must leave a dragged divider alone")
sized.tab = 11
focus(sized)
near(tabs, 61, "Moving to another tab must preserve the width the user chose")
Shim.route({ url = "devcli://sidebar.side?value=left" }, sized)
Shim.settle()
assert(tabs.side == "left", "Choosing Left must move the sidebar")
near(tabs, 61, "Changing sides must preserve the width the user chose")
tabs.rate = 1.3 -- Tern may convert cells against an older geometry
sized.tab = 12
focus(sized)
near(tabs, 61, "Sizing must correct itself when a cell is worth more than expected")
tabs.rate = 1
tabs.cols = 59
Shim.commands.sidebar.run(sized)
focus(sized)
assert(next(sized.native_panes) == nil, "A focus event must not restore a hidden sidebar or leave a deck card")
Shim.commands.sidebar.run(sized)
near(tabs, 59, "Reopening must restore the width dragged just before it was hidden")
assert(tabs.side == "left", "Reopening must restore the edge")
Shim.settle()
Shim.commands.sidebar.run(sized)

local stuck = Shim.window_cx()
local wall = geometry(stuck, 5, 60)
stuck.layout.resize = function() table.insert(wall.log, "resize") return true end
Shim.cx = stuck
Shim.kv.sidebar, Shim.kv.sidebar_side = false, nil
Shim.commands.sidebar.run(stuck)
assert(#wall.log == 2, "A divider that does not move must not be pushed again")
Shim.settle()
Shim.commands.sidebar.run(stuck)
print("sidebar is 46 cells wide in the call that places it, and keeps a dragged width")

-- A command of the window reaches a panel that is already open, through the host half.
local told = Shim.window_cx()
Shim.cx = told
Shim.kv.sidebar, Shim.kv.surface = false, nil
Shim.commands.sidebar.run(told)
Shim.settle()
local told_pane, told_entry = next(told.native_panes)
assert(not told_entry.state.settings, "The panel opens on its list")
Shim.commands.settings.run(told)
assert(next(told.native_panes) == told_pane and told_entry.state.settings and told_entry.model.layer,
	"The Settings command must open Settings in the panel already open")
local answer
told.hosts:send(nil, { pane = 99999, event = { ev = "action", act = "settings" } }):next(function(value) answer = value end)
assert(answer == false, "A panel that is not running must say so instead of losing the message")
Shim.commands.sidebar.run(told)
print("window commands reach an open panel")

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
