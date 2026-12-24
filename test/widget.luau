--!nonstrict
-- The widget switches existing destinations across roots; it never opens a replacement tab.
local process = require("@lune/process")
local Shim = require("./shim")
local base = string.gsub(process.cwd, "\\", "/")
local Dev = Shim.load(base .. "/devcli.luau")
local alpha = { name = "alpha", path = "/widget-default/alpha" }
local nested = { name = "nested", path = "/widget-default/alpha/nested" }
local beta = { name = "alpha", path = "/widget-extra/alpha" }
local closed = { name = "not-observed", path = "/widget-default/not-observed" }
Dev.roots = function(_, done)
	done({ ok = true, value = { { path = "/widget-default" }, { path = "/widget-extra" } } }, nil)
end
Dev.workspaces = function(input, done)
	done({ ok = true, value = if input.root == "/widget-extra" then { beta } else { alpha, nested, closed } }, nil)
end
Shim.load(base .. "/window.luau")
local function world()
	local cx = Shim.window_cx()
	local state = { current = 1, focused = 100, tabs = { { id = 10, session = 1 }, { id = 20, session = 2 } }, panes = {
		{ pane = 100, tab = 10, kind = "terminal", cwd = alpha.path .. "/src" },
		{ pane = 200, tab = 20, kind = "agent", cwd = beta.path },
	} }
	cx.sessions.current = function() return { id = state.current, host = 0, name = "Session " .. state.current } end
	cx.sessions.list = function() return { { id = 1, host = 0, name = "First" }, { id = 2, host = 0, name = "Second" } } end
	cx.sessions.switch = function(_, id) state.current = id end
	cx.session.tabs = function() return state.tabs end
	-- The world's panes plus the blocks the plugin opened into it, so placement finds an anchor in every tab.
	local native_tab_of, native_pane = cx.session.tab_of, cx.session.pane
	local function world_pane(id) for _, p in state.panes do if p.pane == id then return p end end return nil end
	cx.session.panes = function()
		local out = table.clone(state.panes)
		for _, entry in cx.native_panes do table.insert(out, entry.info) end
		return out
	end
	cx.session.pane = function(self, id) return world_pane(id) or native_pane(self, id) end
	cx.session.tab_of = function(self, id)
		local p = world_pane(id)
		return if p then p.tab else native_tab_of(self, id)
	end
	cx.session.layout = function(_, tab)
		for _, p in state.panes do if p.tab == tab then return { root = { pane = p.pane } } end end
		return nil
	end
	cx.session.focused = function() return state.focused end
	cx.layout.focus = function(_, pane)
		state.focused = pane
		local p = world_pane(pane)
		if p then cx.tab = p.tab end
	end
	cx.layout.new_tab = function() error("The widget must not create a tab") end
	cx.sessions.create = function() error("The widget must not create a session") end
	return cx, state
end
local function menu(cx)
	Shim.commands.menu.run(cx)
end
local failures = 0
local function test(name, fn)
	local ok, why = pcall(fn)
	if ok then print("PASS " .. name) else failures += 1 print("FAIL " .. name .. ": " .. tostring(why)) end
end

local function preview()
	return Shim.widgets.dev.render(nil).card
end

local function press(cx, row, action)
	for _, button in row.actions do
		if button.id == action then
			local event = { widget = "dev", row = row.id, act = action }
			assert(Shim.handlers.widget_action[1](event, cx), "Unhandled hover action: " .. action)
			return
		end
	end
	error("Missing hover action: " .. action)
end

test("a reloaded widget VM prepares its preview without window_start", function()
	Shim.cx = world()
	Shim.settle()
	assert(#preview() == 5, "A reloaded VM must show all four workspaces without a new window_start event")
end)

test("hover previews all roots from cache with observed workspaces first", function()
	local cx, state = world()
	Shim.cx = cx
	Shim.kv.sidebar = false
	local current, mirrors = Dev.current, Dev.mirrors
	Dev.current = function(_, done) done({ ok = true, value = { root = "/widget-default" } }, cx) end
	Dev.mirrors = function(_, done) done({ ok = true, value = {} }, cx) end
	for _, handler in Shim.handlers.window_start do handler(cx) end
	Shim.settle()
	Dev.current, Dev.mirrors = current, mirrors
	local roots, workspaces = Dev.roots, Dev.workspaces
	Dev.roots = function() error("Rendering a cached preview must not read roots") end
	Dev.workspaces = function() error("Rendering a cached preview must not read workspaces") end
	local ok, why = pcall(function()
		local card = preview()
		assert(card[1].text == "Current" and card[2].text == "1 tab", "Focused and observed workspaces must lead")
		assert(card[1].label ~= card[2].label and string.find(card[2].label, "widget-extra", 1, true),
			"Identical names on different roots must be distinguishable")
		assert(card[3].text == nested.name and card[4].text == closed.name, "Unobserved workspaces must remain available")
		assert(#cx.record.picks == 0, "Loading the hover preview must not open a picker")
		state.panes[1].cwd = closed.path
		for _, handler in Shim.handlers.cwd do handler({}, cx) end
		Shim.settle()
		assert(preview()[1].label == closed.name, "A CWD change should promote the new current workspace")
	end)
	Dev.roots, Dev.workspaces = roots, workspaces
	assert(ok, why)
end)

test("hover actions target the displayed workspace even across roots and reordering", function()
	local cx, state = world()
	menu(cx)
	local card = preview()
	press(cx, card[4], "open")
	assert(cx.record.picks[2].placeholder == "Open not-observed in…", "Open must offer a destination session")
	press(cx, card[2], "go")
	assert(state.current == 2 and state.focused == 200, "Go to must focus the observed workspace on the other root")
	local opened = nil
	cx.layout.new_tab = function(_, launch)
		opened = launch
		return 900
	end
	local touched = {}
	local touch = Dev.touch
	Dev.touch = function(i) table.insert(touched, i) end
	press(cx, card[2], "omp")
	assert(opened and opened.cwd == beta.path and opened.command == "omp",
		"OMP must open in the displayed workspace, not the same name on the default root")
	assert(#touched == 1 and touched[1].ws == beta.name and touched[1].root == "/widget-extra",
		"Opening OMP must mark the displayed workspace as used on its own root")
	opened = nil
	-- An unchanged reread (focus, poll, the picker) keeps the open card's rows.
	menu(cx)
	press(cx, card[2], "omp")
	assert(opened and opened.cwd == beta.path, "An unchanged inventory must keep the open card working")
	opened = nil
	-- An idle agent is still running: focus it instead of starting a second one.
	cx.agents = { list = function() return { { pane = 200, state = "idle", command = "omp" } } end }
	state.current, state.focused = 1, 100
	press(cx, card[2], "omp")
	assert(not opened, "A running agent must not be duplicated")
	assert(#touched == 2, "Focusing a running agent is not a new use")
	Dev.touch = touch
	assert(state.current == 2 and state.focused == 200, "The running agent's tab must be focused")
	cx.agents = nil
	local workspaces = Dev.workspaces
	local gamma = { name = "gamma", path = "/widget-extra/gamma" }
	Dev.workspaces = function(i, done)
		done({ ok = true, value = if i.root == "/widget-extra" then { beta, gamma } else { alpha, nested, closed } }, nil)
	end
	press(cx, card[5], "all")
	Dev.workspaces = workspaces
	assert(#cx.record.picks[4].items == 5, "All workspaces must reach the full picker")
	press(cx, card[2], "omp")
	assert(not opened, "An old card must not start OMP against a replacement inventory")
end)

test("the hidden sidebar tracks attention across splits and Go to focuses the exact agent", function()
	local cx, state = world()
	Shim.cx, Shim.kv.sidebar = cx, false
	table.insert(state.panes, { pane = 201, tab = 20, kind = "agent", cwd = beta.path })
	local first = { pane = 200, state = "working", command = "omp", last_message = "private" }
	local second = { pane = 201, state = "waiting_input", command = "omp" }
	cx.agents = { list = function() return { first, second } end }
	menu(cx)
	local function emit(name, event)
		for _, handler in Shim.handlers[name] do handler(event, cx) end
		Shim.settle()
	end
	local function badge() return Shim.widgets.dev.render(nil).text end
	assert(badge() == "dev ①" and preview()[1].text == "Waiting")
	press(cx, preview()[1], "go")
	assert(state.current == 2 and state.focused == 201)
	emit("focus", { pane = 201 })
	assert(badge() == "dev ①", "Focus does not answer an input request")
	first.state = "idle"
	emit("agent_finished", { pane = 200, result = "done" })
	emit("agent_state", { pane = 200, old = "working", new = "idle" })
	assert(badge() == "dev ②" and preview()[1].text == "Finished")
	press(cx, preview()[1], "go")
	assert(state.focused == 200)
	emit("focus", { pane = 200 })
	assert(badge() == "dev ①" and preview()[1].text == "Waiting")
	second.state = "working"
	emit("agent_state", { pane = 201, old = "waiting_input", new = "working" })
	assert(badge() == "dev" and preview()[1].text == "Working")
	second.state = "idle"
	emit("agent_finished", { pane = 201, result = "failed" })
	assert(badge() == "dev ①" and preview()[1].text == "Failed")
	table.remove(state.panes)
	press(cx, preview()[1], "go")
	assert(state.focused == 200 and #cx.record.toasts > 0, "A removed agent must not redirect to another split")
	emit("pane_closed", { pane = 201 })
	assert(badge() == "dev")
end)

test("the hover preview stays short when many workspaces are registered", function()
	local cx = world()
	local many = {}
	for i = 1, 12 do
		table.insert(many, { name = string.format("ws-%02d", i), path = "/widget-default/ws-" .. i })
	end
	local workspaces = Dev.workspaces
	Dev.workspaces = function(_, done) done({ ok = true, value = many }, nil) end
	cx.pick = function(_, opts) return { next = function() end } end
	menu(cx)
	Dev.workspaces = workspaces
	local card = preview()
	assert(#card == 9 and card[9].text == "+4 more", "The card must cap the list and count the hidden workspaces")
end)

test("selecting another root's open workspace focuses its existing pane", function()
	local cx, state = world()
	cx.pick = function(_, opts)
		table.insert(cx.record.picks, opts)
		local chosen
		for _, item in opts.items do if string.find(item.detail or "", beta.path, 1, true) then chosen = item end end
		assert(chosen, "The selector omitted an open workspace outside the default root")
		return { next = function(_, fn) fn(chosen, nil, cx) end }
	end
	menu(cx)
	assert(state.current == 2 and state.focused == 200, "The existing workspace destination was not focused")
	assert(#state.tabs == 2, "Switching duplicated a workspace tab")
end)

test("the selector lists every registered workspace with active and observed ones first", function()
	local cx = world()
	menu(cx)
	local items = cx.record.picks[1].items
	assert(#items == 4, "The menu omitted registered workspaces that are not open")
	assert(items[1].current == true and string.find(items[1].detail, alpha.path, 1, true), "The active workspace must lead the workspace choices")
	assert(items[2].observed == true, "Other open workspaces must precede unobserved workspaces")
	local found = false
	for _, item in items do if item.label == closed.name then found = true end end
	assert(found, "A registered workspace was omitted merely because it is not open")
end)

test("nested workspace ownership marks only the deepest workspace as observed", function()
	local cx, state = world()
	state.panes[1].cwd = nested.path .. "/src"
	state.panes[2] = nil
	menu(cx)
	local items = cx.record.picks[1].items
	assert(items[1].label == nested.name and items[1].observed == true, "The nested workspace must be recognized as open")
	for _, item in items do
		if item.workspace.path == alpha.path then assert(item.observed == false, "The parent was incorrectly recognized as open") end
	end
end)

test("a destination closed while the picker is open is not replaced", function()
	local cx, state = world()
	local selected, pending
	cx.pick = function(_, opts)
		for _, item in opts.items do if string.find(item.detail or "", beta.path, 1, true) then selected = item end end
		return { next = function(_, fn) pending = fn end }
	end
	menu(cx)
	assert(selected and pending, "No open destination was offered")
	state.tabs[2], state.panes[2] = nil, nil
	pending(selected, nil, cx)
	assert(state.current == 1 and state.focused == 100, "A stale destination changed the active workspace")
end)

test("a CLI callback uses its live context after the click context expires", function()
	local clicked, state = world()
	local live = world()
	live.session.tabs = clicked.session.tabs
	live.session.panes = clicked.session.panes
	live.session.focused = clicked.session.focused
	live.sessions.current = clicked.sessions.current
	live.sessions.list = clicked.sessions.list
	live.sessions.switch = clicked.sessions.switch
	live.layout.focus = clicked.layout.focus
	local pending
	local roots = Dev.roots
	Dev.roots = function(_, done) pending = done end
	menu(clicked)
	Dev.roots = roots
	clicked.session = setmetatable({}, { __index = function() error("userdata has been destructed") end })
	clicked.sessions = clicked.session
	clicked.pick = function() error("userdata has been destructed") end
	pending({ ok = true, value = { { path = "/widget-default" } } }, live)
	assert(#live.record.picks == 1, "The selector used the expired click context")
	assert(state.current == 1, "Opening the selector must not switch sessions")
end)

test("the widget toggles immediately while CLI inventory is still pending", function()
	local cx = Shim.window_cx()
	Shim.cx = cx
	Shim.kv.sidebar, Shim.kv.surface = false, nil
	local roots = Dev.roots
	Dev.roots = function() end
	local view = Shim.widgets.dev.render(nil)
	local id = string.match(view.command, "^plugin%.devcli%.(.+)$")
	Shim.commands[id].run(cx)
	Dev.roots = roots
	assert(next(cx.native_panes) ~= nil and Shim.kv.sidebar == true,
		"Widget click waited for CLI inventory instead of opening the sidebar immediately")
	assert(#cx.record.picks == 0, "Widget click must not open an intermediate Show/Hide picker")
	local old = cx:new_block("devcli.panel", nil, "beside", {})
	cx.layout:park(old)
	local other = cx:new_block("other.panel", nil, "beside", {})
	Shim.commands[id].run(cx)
	assert(Shim.kv.sidebar == false, "The next widget click must hide the sidebar")
	assert(cx.session:pane(other), "Hide must not close unrelated panes")
	for _, info in cx.session:panes() do
		assert(info.block ~= "devcli.panel", "A hidden widget must leave no live navigator in the session deck")
	end
	cx.layout:close(other)
	Shim.commands[id].run(cx)
	local pane, entry = next(cx.native_panes)
	assert(entry and entry.info.tab == 7 and not entry.info.parked and not next(cx.native_panes, pane),
		"Another widget click must show exactly one docked navigator")
end)

-- Popup mode: this package's own [ui.popover] bundle, mounted over the status bar.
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
local function click(cx)
	local id = string.match(Shim.widgets.dev.render(nil).command, "^plugin%.devcli%.(.+)$")
	Shim.commands[id].run(cx)
end
local function send(cx, ev, value)
	local _, spec = next(mounts)
	spec.event(table.freeze({ key = "f_filter", ev = ev, value = value }), cx)
end
local function drawn(model)
	local rows, actions, texts = {}, {}, {}
	local function walk(n)
		local p = n.p or {}
		if type(p.key) == "string" and string.sub(p.key, 1, 3) == "ws:" then table.insert(rows, string.sub(p.key, 4)) end
		if p.actions and p.actions.click then actions[p.actions.click] = true end
		for _, span in p.spans or {} do table.insert(texts, span.t or "") end
		for _, child in n.c or {} do walk(child) end
	end
	walk(model.main)
	return rows, actions, table.concat(texts, "\n")
end
local function popup_world()
	local cx, state = world()
	Shim.cx, Shim.kv.sidebar, Shim.kv.surface, Shim.kv.widget_click = cx, false, nil, nil
	table.clear(mounts)
	menu(cx)
	return cx, state
end

test("a widget click opens the popup with every root's workspaces, a second click closes it", function()
	local cx, state = popup_world()
	table.insert(state.panes, { pane = 201, tab = 20, kind = "agent", cwd = beta.path })
	cx.agents = { list = function() return { { pane = 201, state = "waiting_input", command = "omp" } } end }
	for _, handler in Shim.handlers.agent_state do handler({ pane = 201, old = "working", new = "waiting_input" }, cx) end
	Shim.settle()
	click(cx)
	local _, spec = next(mounts)
	assert(spec and spec.slot == "statusbar.popover" and spec.ui == "popover", "The popup mounts over the status bar")
	assert(next(cx.native_panes) == nil and Shim.kv.sidebar == false, "The popup must not open the dev block")
	local rows, _, text = drawn(spec.model)
	assert(#rows == 4, "Every registered workspace reaches the popup")
	assert(string.find(text, "Needs you", 1, true) and string.find(text, "Waiting for input", 1, true), "The agent that waits is named")
	assert(spec.model.popover and spec.model.focus.key == "f_filter", "The popup takes the keyboard into its filter")
	click(cx)
	assert(next(mounts) == nil and Shim.kv.sidebar == false, "The second click closes it and opens nothing")
end)

test("an idle agent reaches the card and the popup without raising the badge, and a second agent can be reached", function()
	local cx, state = popup_world()
	table.insert(state.panes, { pane = 201, tab = 20, kind = "agent", cwd = beta.path })
	cx.agents = { list = function() return {
		{ pane = 200, state = "working", command = "omp", pid = 10 }, { pane = 201, state = "idle", omp_session_file = "/private/session.jsonl", pid = 20 },
	} end }
	local asked = 0
	local function proc(pid, parent, mb) return { pid = pid, parent = parent, memory = mb * 1024 * 1024 } end
	cx.procs = { list = function()
		asked += 1
		return { next = function(_, done)
			done({ processes = { proc(10, 1, 50), proc(11, 10, 400), proc(12, 11, 600), proc(20, 1, 104), proc(30, 1, 9000) } }, nil, cx)
		end }
	end }
	menu(cx)
	assert(Shim.widgets.dev.render(nil).text == "dev", "Idle is not a call for attention")
	assert(asked == 0, "Memory is not sampled while nothing shows it")
	click(cx)
	Shim.settle()
	local _, actions, text = drawn(updates[#updates])
	assert(asked == 1, "Opening the popup samples memory once")
	assert(string.find(text, "Working\n1.0 GB", 1, true) and string.find(text, "OMP\n  Idle\n100 MB", 1, true),
		"Each agent counts what its own tab started, and nothing else")
	local second = nil
	for action in actions do if string.find(action, "^agent=201|") then second = action end end
	send(cx, "action", second)
	Shim.settle()
	assert(state.current == 2 and state.focused == 201, "The second agent of a workspace is a destination too")
	cx.procs, cx.agents = nil, nil
end)

test("typing filters, and an answer says how many edits it has heard", function()
	local cx = popup_world()
	click(cx)
	send(cx, "input:1", "not")
	send(cx, "input:2", "not-obs")
	local model = updates[#updates]
	local rows = drawn(model)
	assert(#rows == 1, "Only the matching workspace stays")
	local field
	local function walk(n) if n.p and n.p.key == "f_filter" then field = n.p end for _, c in n.c or {} do walk(c) end end
	walk(model.main)
	assert(field.text == "not-obs" and field.n == 2, "The bundle needs the count to keep what was typed since")
	send(cx, "input:3", "nothing like it")
	assert(#(drawn(updates[#updates])) == 0, "No match leaves no stale rows")
	local before = #updates
	send(cx, "key", "enter")
	assert(next(mounts) ~= nil and #updates == before, "Return without a match does nothing")
	click(cx)
end)

test("Go to closes the popup and focuses the existing destination on another root", function()
	local cx, state = popup_world()
	click(cx)
	local _, spec = next(mounts)
	local id
	local function walk(n)
		local p = n.p or {}
		if string.find(tostring(p.title), beta.path, 1, true) and string.sub(tostring(p.key), 1, 3) == "ws:" then id = string.sub(p.key, 4) end
		for _, child in n.c or {} do walk(child) end
	end
	walk(spec.model.main)
	local _, actions = drawn(spec.model)
	assert(id and actions["presence=" .. id], "The observed workspace on the other root offers Go to")
	send(cx, "action", "presence=" .. id)
	assert(next(mounts) == nil, "The destination takes over from the popup")
	assert(state.current == 2 and state.focused == 200, "Go to must focus the existing destination")
end)

test("the order chosen in the popup is dev's own preference and keeps the popup open", function()
	local cx = popup_world()
	click(cx)
	send(cx, "action", "ws.sort=name")
	assert(Shim.kv.workspace_sort == "name" and next(mounts) ~= nil, "Sort is shared with the panel")
	local rows = drawn(updates[#updates])
	assert(#rows == 4, "Another order hides nothing")
	Shim.kv.workspace_sort = nil
	click(cx)
end)

test("Open dev from the popup shows dev and never hides it", function()
	local cx = popup_world()
	click(cx)
	send(cx, "action", "panel")
	local shown = next(cx.native_panes)
	assert(shown and Shim.kv.sidebar == true and next(mounts) == nil, "Open dev shows the full dev")
	click(cx)
	send(cx, "action", "panel")
	assert(cx.native_panes[shown] and Shim.kv.sidebar == true, "Asking again keeps it")
end)

test("a dismissed popup opens again on the next click", function()
	local cx = popup_world()
	click(cx)
	local id, spec = next(mounts)
	mounts[id] = nil
	spec.closed("dismissed", nil, cx)
	click(cx)
	assert(next(mounts) ~= nil, "Escape or a press outside must not eat the next click")
	click(cx)
end)

test("without popup support a click opens dev", function()
	local cx = popup_world()
	local mount = Shim.tern.ui.mount
	Shim.tern.ui.mount = function() error("unknown slot") end
	click(cx)
	Shim.tern.ui.mount = mount
	assert(next(mounts) == nil and Shim.kv.sidebar == true, "The click must still do something")
end)

test("the click can open dev directly, as a panel or floating", function()
	local cx = popup_world()
	Shim.kv.surface, Shim.kv.widget_click = "panel", "open"
	click(cx)
	local pane = next(cx.native_panes)
	assert(pane and next(mounts) == nil and Shim.kv.sidebar == false, "Open mode shows the panel")
	cx.layout:close(pane)
	Shim.kv.surface = "floating"
	click(cx)
	local floating = next(cx.native_panes)
	assert(floating and cx.record.floats[1].pane == floating, "Floating opens the dev block floating")
	for _, handler in Shim.handlers.focus or {} do handler({}, cx) end
	Shim.settle()
	click(cx)
	assert(cx.native_panes[floating] and not next(cx.native_panes, floating) and #cx.record.floats == 1,
		"Focus and another click keep the one floating block")
	Shim.kv.surface, Shim.kv.widget_click = nil, nil
end)

assert(failures == 0, tostring(failures) .. " widget scenarios failed")
