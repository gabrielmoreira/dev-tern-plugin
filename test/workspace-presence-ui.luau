--!nonstrict
-- Presence is observed state, independent of health, selection and presentation paging.
local process = require("@lune/process")
local Shim = require("./shim")
local base = string.gsub(process.cwd, "\\", "/")
local Store = Shim.load(base .. "/store.luau")
local View = Shim.load(base .. "/view.luau")
local failed = 0
local function test(name, fn)
	local ok, why = pcall(fn)
	if ok then print("PASS " .. name) else failed += 1 print("FAIL " .. name .. ": " .. tostring(why)) end
end
local function state()
	local s = Store.new({ surface = "block", dev = {}, redraw = function() end, effect = function() end })
	s.active_root = "/work"
	s.workspaces = {
		{ name = "alpha", path = "/work/alpha", mountCount = 1 },
		{ name = "zulu", path = "/work/zulu", mountCount = 1 },
	}
	s.presence = {
		available = true, complete = false, host = 0,
		sessions = { { id = 1, host = 0, name = "Default" }, { id = 2, host = 0, name = "Review" } },
		tabs = { { id = 10, session = 2, name = "API" }, { id = 20, session = 1, name = "Tests" } },
		panes = {
			{ pane = 100, tab = 10, kind = "agent", cwd = "/work/zulu/src" },
			{ pane = 101, tab = 10, kind = "terminal", cwd = "/work/zulu" },
			{ pane = 200, tab = 20, kind = "terminal", cwd = "/work/zulu/tests" },
		},
	}
	return s
end
local function inspect(s)
	local main = View.render(s, {})
	local rows, texts, actions = {}, {}, {}
	local function walk(n)
		if type(n) ~= "table" then return end
		local p = n.p or {}
		if type(p.key) == "string" and string.sub(p.key, 1, 3) == "ws:" then rows[string.sub(p.key, 4)] = n end
		for _, span in p.spans or {} do table.insert(texts, span.t or "") end
		if p.text then table.insert(texts, p.text) end
		if p.title then table.insert(texts, p.title) end
		for _, action in p.actions or {} do if type(action) == "string" then actions[action] = n end end
		for _, child in n.c or {} do walk(child) end
	end
	walk(main)
	return rows, table.concat(texts, "\n"), actions
end

test("workspaces with observed tabs precede other workspaces", function()
	local s = state()
	local rows = View.filtered(s, "home")
	assert(rows[1].name == "zulu" and rows[2].name == "alpha", "Observed workspaces must be ordered before alphabetically earlier unobserved ones")
end)

test("presence exposes destinations and distinct tabs without counting splits twice", function()
	local _, text, actions = inspect(state())
	assert(actions["presence=zulu"], "An open workspace needs a separate presence action")
	assert(string.find(text, "Review", 1, true) and string.find(text, "Default", 1, true), "Presence must say where the workspace is open")
	assert(string.find(text, "2 tabs", 1, true), "Two panes in one tab must not inflate the tab count")
end)

test("the list groups observed workspaces without calling the rest closed", function()
	local rows, text = inspect(state())
	assert(rows.zulu and rows.alpha and string.find(text, "Open in Tern", 1, true) and string.find(text, "Not open", 1, true))
	assert(not string.find(string.lower(text), "closed", 1, true), "Incomplete coverage cannot label workspaces closed")
end)

test("unobserved workspace presence remains explicitly uncertain", function()
	local rows = inspect(state())
	local row = rows.alpha
	local title = ""
	local function walk(n)
		if n.p and n.p.title then title ..= " " .. n.p.title end
		for _, c in n.c or {} do walk(c) end
	end
	walk(row)
	local t = string.lower(title)
	assert(string.find(t, "not observed", 1, true) or string.find(t, "unknown", 1, true), "A workspace unseen by this snapshot must not look globally confirmed closed")
end)

test("search still includes observed and unobserved matching workspaces", function()
	local s = state()
	s.filter = "alpha"
	local rows = View.filtered(s, "home")
	assert(#rows == 1 and rows[1].name == "alpha", "Presence must not hide matching unobserved workspaces")
end)

test("workspace names reach layout intact instead of being cut at a fixed length", function()
	local s = state()
	local name = "a-workspace-name-longer-than-thirty-two-characters-é-中文"
	s.workspaces = { { name = name, path = "/work/long", mountCount = 1 } }
	local rows = inspect(s)
	local names = {}
	local function walk(n)
		if n.p and n.p.class == "item-title cut" then for _, span in n.p.spans or {} do table.insert(names, span.t) end end
		for _, c in n.c or {} do walk(c) end
	end
	walk(rows[name])
	assert(table.concat(names) == name, "The renderer truncated the name before the layout could use available width")
end)

test("unobserved rows offer a real destination, not a question mark", function()
	local _, _, actions = inspect(state())
	assert(actions["open=alpha"] and not actions["presence=alpha"], "An unseen workspace should open the session picker")
	assert(string.find(actions["presence=zulu"].p.title, "^Go to\n"), "An observed workspace should offer its existing tabs")
end)

test("activity groups sort before paging and retain truthful filtered counts", function()
	local s = state()
	local now = os.time()
	local function add(name, pane, status, seconds, created)
		table.insert(s.workspaces, { name = name, path = "/work/" .. name, createdAt = created })
		table.insert(s.presence.panes, {
			pane = pane, tab = 10, kind = "agent", cwd = "/work/" .. name,
			agent = { state = status, name = "OMP", at = if seconds then now - seconds else nil },
		})
	end
	add("api", 111, "done", 122, "2026-03-01T10:00:00Z")
	add("web", 112, "waiting_input", 12, "2026-01-01T10:00:00Z")
	s.workspaces[1].createdAt = "2026-02-01T10:00:00Z"
	add("ops", 113, "working", 241)
	add("app", 114, "working")
	assert(table.concat(View.order(s), ",") == "web,api,ops,app,zulu,alpha")
	local _, text = inspect(s)
	for _, part in { "Needs you", "\nWorking\n", "OMP\n  Waiting for input\n<1m", "OMP\n  Finished\n2m", "OMP\n  Working\n4m" } do
		assert(string.find(text, part, 1, true), part)
	end
	assert(not string.find(text, "Working\n0", 1, true) and not string.find(text, "Working\n<1m", 1, true), "Do not date a preexisting snapshot")
	local _, _, choices = inspect(s)
	assert(choices["ws.sort=name"] and choices["ws.sort=created"] and choices["ws.sort=recent"] and choices["ws.sort=status"])
	Store.dispatch(s, nil, "ws.sort", "name")
	assert(table.concat(View.order(s), ",") == "alpha,api,app,ops,web,zulu")
	Store.dispatch(s, nil, "ws.sort", "created")
	assert(table.concat(View.order(s), ",") == "api,alpha,web,app,ops,zulu")
	local _, flat = inspect(s)
	assert(not string.find(flat, "Needs you", 1, true) and string.find(flat, "OMP\n  Finished", 1, true))
	Store.dispatch(s, nil, "ws.sort", "status")
	s.filter = "web"
	local _, filtered = inspect(s)
	assert(string.find(filtered, "1 of 6 workspaces", 1, true) and string.find(filtered, "Needs you", 1, true) and not string.find(filtered, "\nWorking\n", 1, true))
end)

test("an idle agent is shown, but is neither work nor something that needs you", function()
	local s = state()
	local function add(name, pane, agent)
		table.insert(s.workspaces, { name = name, path = "/work/" .. name })
		table.insert(s.presence.panes, { pane = pane, tab = 10, kind = "agent", cwd = "/work/" .. name, agent = agent })
	end
	add("rest", 121, { state = "idle", name = "OMP", memory = "1.2 GB" })
	add("busy", 122, { state = "working", name = "OMP" })
	add("busy", 123, { state = "idle", name = "OMP" })
	table.remove(s.workspaces)
	assert(table.concat(View.order(s), ",") == "busy,rest,zulu,alpha", "Working, idle, open without an agent, not open")
	local _, text, actions = inspect(s)
	local working, idle, open = string.find(text, "\nWorking\n", 1, true), string.find(text, "\nAgent idle\n", 1, true), string.find(text, "\nOpen in Tern\n", 1, true)
	assert(working and idle and open and working < idle and idle < open, "Idle has its own group between work and plain tabs")
	assert(not string.find(text, "Needs you", 1, true), "Idle asks for nothing")
	assert(string.find(text, "OMP\n  Idle\n1.2 GB", 1, true), "The row says how much memory the agent holds")
	local click = nil
	for name, node in actions do if string.find(name, "^agent=121|") then click = node end end
	assert(click and string.find(click.p.title, "Memory 1.2 GB", 1, true), "The tooltip explains the number")
	s.list_style = "compact"
	local _, compact = inspect(s)
	assert(string.find(compact, "Idle", 1, true), "Compact names the state too")
end)

test("agent ages give whole minutes, then rounded hours and days", function()
	local now = os.time()
	local cases = {
		{ 0, "<1m" }, { 59, "<1m" }, { 60, "1m" }, { 59 * 60 + 59, "59m" },
		{ 3600, "1h" }, { 3 * 3600 + 29 * 60, "3h" }, { 3 * 3600 + 50 * 60, "4h" },
		{ 23 * 3600 + 40 * 60, "1d" }, { 2 * 86400 + 3600, "2d" },
	}
	for _, case in cases do
		local got = View.agent_age(now - case[1])
		assert(got == case[2], tostring(case[1]) .. "s should read " .. case[2] .. ", got " .. tostring(got))
	end
	assert(View.agent_age(nil) == nil, "An agent seen before the window loaded has no known age")
	local s = state()
	table.insert(s.workspaces, { name = "long", path = "/work/long" })
	table.insert(s.presence.panes, {
		pane = 120, tab = 10, kind = "agent", cwd = "/work/long",
		agent = { state = "working", name = "OMP", at = now - (3 * 3600 + 50 * 60) },
	})
	local _, text = inspect(s)
	assert(string.find(text, "Working\n4h", 1, true), "The row shows how long the agent has been in its state")
end)

process.exit(if failed == 0 then 0 else 1)
