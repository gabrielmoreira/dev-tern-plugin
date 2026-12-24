--!nonstrict
-- Workspace destinations in native Tern sessions. Every mutation follows an explicit user choice made on
-- fresh numeric session/tab identities. Observation covers only this window's current host and is never
-- complete, so a workspace without a tab is "not observed", not "closed".

local Store = require("./store")
local Redaction = require("./redaction")

local WorkspaceSessions = {}

local NEW_SESSION = "New session…"

local function trim(text: string): string
	return (string.gsub(string.gsub(text, "^%s+", ""), "%s+$", ""))
end

local function fail(cx, workspace, err)
	cx:toast("error", "Could not open " .. tostring(workspace.name), Redaction.text(tostring(err)))
end

-- Runs one callback stage; a failure is a redacted toast, never a half-reported state.
local function guarded(cx, workspace, fn)
	local ok, err = pcall(fn)
	if not ok then fail(cx, workspace, err) end
end

-- False once the caller's workspace list changed since the action started.
local function live(cx, workspace, opts): boolean
	if opts and opts.valid and not opts.valid() then
		cx:toast("info", "Workspace list changed", "Choose " .. tostring(workspace.name) .. " again.")
		return false
	end
	return true
end

-- The current session and every real session on its host, each once.
local function read_sessions(cx)
	local current = cx.sessions:current()
	local sessions, seen = {}, {}
	for _, session in cx.sessions:list() do
		if session.host == current.host and not seen[session.id] then
			seen[session.id] = true
			table.insert(sessions, session)
		end
	end
	if not seen[current.id] then table.insert(sessions, 1, current) end
	return current, sessions
end

-- Sessions of `host` as they are now, or nil when the current host moved.
local function fresh_sessions(cx, host)
	local current, sessions = read_sessions(cx)
	if current.host ~= host then return nil end
	return sessions
end

-- Only events carry a transition we can date. A first snapshot can show a running
-- agent, but tells us neither when it started nor why an idle agent stopped.
local transitions, sequence = {}, 0
function WorkspaceSessions.agent_event(ev)
	local state = ev.result or ev.new
	if state == "closed" or state == "exited" then
		transitions[ev.pane] = nil
	elseif state == "idle" then
		-- The idle notification can arrive on either side of agent_finished.
		local last = transitions[ev.pane]
		if last and not last.finished then transitions[ev.pane] = nil end
	else
		sequence += 1
		transitions[ev.pane] = { state = state, at = os.time(), sequence = sequence, finished = ev.result ~= nil }
	end
end

function WorkspaceSessions.seen(pane)
	local last = transitions[pane]
	if last and last.finished then last.seen = true end
end

-- [pane] = what the agent there and everything it started hold in memory, as text; set by `measure`.
local memory: { [number]: string } = {}

-- Coarse on purpose: a figure that changes with every sample would redraw the panel each time.
local function memory_text(bytes: number): string
	local mb = bytes / (1024 * 1024)
	return if mb < 1000 then string.format("%d MB", math.max(math.floor(mb / 10 + 0.5), 1) * 10) else string.format("%.1f GB", mb / 1024)
end

-- Samples the memory of every local agent, then `done(changed)`. Counts the process tree of its tab: the agent runs
-- under the shell, with its own workers and servers below it. A remote agent has no pid here and gets no figure.
function WorkspaceSessions.measure(cx, done: (changed: boolean, cx: any) -> ())
	cx.procs:list({ limit = 5000, sort = "memory" }):next(function(list, failure, c)
		local here = c or cx
		local ok, agents = pcall(function() return here.agents:list() end)
		if failure or not list or not ok then
			done(false, here)
			return
		end
		local by_pid, children = {}, {}
		for _, p in list.processes do
			by_pid[p.pid] = p
			if p.parent then
				children[p.parent] = children[p.parent] or {}
				table.insert(children[p.parent], p)
			end
		end
		local now, changed = {}, false
		for _, agent in agents do
			local top = agent.pid and by_pid[agent.pid]
			if top then
				local bytes, queue, seen = 0, { top }, { [top.pid] = true }
				while #queue > 0 do
					local p = table.remove(queue)
					bytes += p.memory
					for _, child in children[p.pid] or {} do
						-- Windows reuses pids: a "child" older than its parent belongs to a process that is gone.
						if not seen[child.pid] and (child.started or 0) >= (p.started or 0) then
							seen[child.pid] = true
							table.insert(queue, child)
						end
					end
				end
				now[agent.pane] = memory_text(bytes)
			end
			if now[agent.pane] ~= memory[agent.pane] then changed = true end
		end
		memory = now
		done(changed, here)
	end)
end

local function agent_status(pane, agent)
	local last = transitions[pane.pane]
	local state = agent.state
	if state == "idle" then
		-- Once you have seen how it ended it is idle again, dated by that end.
		if last and last.finished then
			if not last.seen then state = last.state end
		elseif pane.alert then
			state = "alert"
		end
	elseif state ~= "working" and state ~= "waiting_input" then
		return nil
	end
	if last and state ~= last.state and not (state == "idle" and last.finished) then last = nil end
	-- Do not copy prompts, replies, command arguments or model metadata into the host block.
	local command = if type(agent.command) == "string" then string.lower(agent.command) else ""
	-- An omp typed into a shell has no command here, only its session file.
	local name = if agent.omp_session_file or string.find(command, "%f[%w]omp%f[%W]") then "OMP" else "Agent"
	return { state = state, name = name, at = last and last.at, sequence = last and last.sequence, memory = memory[pane.pane] }
end

-- Root-independent snapshot of this window's current host; failures are unavailable, never empty-but-complete.
function WorkspaceSessions.observe(cx)
	local snapshot = { available = false, complete = false, host = nil, sessions = {}, tabs = {}, panes = {} }
	local ok, result = pcall(function()
		local current, sessions = read_sessions(cx)
		local out = { available = true, complete = false, host = current.host, sessions = {}, tabs = {}, panes = {} }
		local known = {}
		for _, session in sessions do
			known[session.id] = true
			table.insert(out.sessions, { id = session.id, host = session.host, name = session.name, current = session.id == current.id })
		end
		local tabs = {}
		for _, tab in cx.session:tabs() do
			if known[tab.session] then
				tabs[tab.id] = true
				table.insert(out.tabs, { id = tab.id, session = tab.session, name = tab.name, title = tab.title })
			end
		end
		local agents = {}
		if cx.agents then
			local listed, blocks = pcall(function() return cx.agents:list() end)
			if listed then
				for _, agent in blocks do agents[agent.pane] = agent end
			end
		end
		for _, pane in cx.session:panes() do
			if pane.tab and tabs[pane.tab] then
				local agent = agents[pane.pane]
				table.insert(out.panes, {
					pane = pane.pane, tab = pane.tab, kind = pane.kind, path = pane.path,
					cwd = if agent and agent.cwd and agent.cwd ~= "" then agent.cwd else pane.cwd,
					agent = if agent then agent_status(pane, agent) else nil,
					running = agent ~= nil and agent.state ~= "exited",
					block = pane.block, parked = pane.parked,
				})
			end
		end
		return out
	end)
	if ok then return result end
	return snapshot
end

-- Positive presence of `workspace` in `observation`, with nested roots owned by their deepest workspace.
local function presence(observation, workspace, opts)
	if not observation.available then return nil end
	local list, listed = {}, false
	local want = Store.norm(workspace.path)
	for _, entry in if opts and opts.workspaces then opts.workspaces else {} do
		table.insert(list, entry)
		if Store.norm(entry.path) == want then listed = true end
	end
	if not listed then table.insert(list, { name = workspace.name, path = workspace.path }) end
	return Store.match_presence(list, observation)[want]
end

local function focus_destination(cx, destination)
	cx.sessions:switch(destination.session)
	cx.layout:focus(destination.pane)
end

-- Shows the session, then focuses its observed tab or opens a new one at the workspace. Nothing moves or types.
local function open_in_session(cx, workspace, opts, host, session_id)
	guarded(cx, workspace, function()
		if not live(cx, workspace, opts) then return end
		local sessions = fresh_sessions(cx, host)
		local target
		for _, session in sessions or {} do
			if session.id == session_id then target = session end
		end
		if not target then
			cx:toast("warning", "Session is no longer available", "Choose a destination for " .. tostring(workspace.name) .. " again.")
			return
		end
		local entry = presence(WorkspaceSessions.observe(cx), workspace, opts)
		for _, destination in if entry then entry.destinations else {} do
			if destination.session == target.id then
				focus_destination(cx, destination)
				return
			end
		end
		cx.sessions:switch(target.id)
		if not cx.layout:new_tab({ cwd = workspace.path }) then error("the tab was not opened") end
	end)
end

local ask_name

local function resolve_collision(cx, workspace, opts, host, clash)
	cx:pick({
		items = {
			{ label = "Use existing “" .. clash.name .. "”", detail = "Open " .. tostring(workspace.name) .. " in that session", session = clash.id },
			{ label = "Choose another name", detail = "Keep sessions separate", again = true },
		},
		placeholder = "A session named “" .. clash.name .. "” exists",
		action = "choose",
	}):next(function(choice, failure, c)
		local here = c or cx
		if failure then fail(here, workspace, failure) return end
		if not choice then return end
		if choice.again then
			ask_name(here, workspace, opts, host)
		else
			open_in_session(here, workspace, opts, host, choice.session)
		end
	end)
end

function ask_name(cx, workspace, opts, host)
	cx:prompt({ placeholder = "Name for the new session", action = "create" }):next(function(text, failure, c)
		local here = c or cx
		if failure then fail(here, workspace, failure) return end
		if type(text) ~= "string" then return end
		local name = trim(text)
		if name == "" then
			here:toast("warning", "Session name needed", "Enter a name to create a session.")
			return
		end
		guarded(here, workspace, function()
			if not live(here, workspace, opts) then return end
			local sessions = fresh_sessions(here, host)
			if not sessions then
				here:toast("warning", "Session list changed", "Choose a destination for " .. tostring(workspace.name) .. " again.")
				return
			end
			local wanted = string.lower(name)
			for _, session in sessions do
				if string.lower(trim(session.name)) == wanted then
					resolve_collision(here, workspace, opts, host, session)
					return
				end
			end
			here.sessions:create({ name = name, cwd = workspace.path })
		end)
	end)
end

-- Always asks where to open: a real session on this host, or a session the user names.
function WorkspaceSessions.open(cx, workspace, opts)
	guarded(cx, workspace, function()
		if not live(cx, workspace, opts) then return end
		local current, sessions = read_sessions(cx)
		local host = current.host
		local counts = {}
		local entry = presence(WorkspaceSessions.observe(cx), workspace, opts)
		for _, destination in if entry then entry.destinations else {} do
			counts[destination.session] = (counts[destination.session] or 0) + 1
		end
		local names = {}
		for _, session in sessions do names[session.name] = (names[session.name] or 0) + 1 end
		local with, without = {}, {}
		for _, session in sessions do
			local parts = {}
			if session.id == current.id then table.insert(parts, "current") end
			if counts[session.id] then
				table.insert(parts, "has " .. tostring(workspace.name) .. " · " .. counts[session.id] .. (if counts[session.id] == 1 then " tab" else " tabs"))
			end
			if names[session.name] > 1 then table.insert(parts, "session " .. session.id) end
			local item = {
				label = session.name, detail = table.concat(parts, " · "), session = session.id,
				current = session.id == current.id, group = if counts[session.id] then "Open here" else "Sessions",
			}
			table.insert(if counts[session.id] then with else without, item)
		end
		local function by_destination(a, b)
			local ar = if a.label == "Default" then 0 elseif a.current then 1 else 2
			local br = if b.label == "Default" then 0 elseif b.current then 1 else 2
			if ar ~= br then return ar < br end
			local an, bn = string.lower(a.label), string.lower(b.label)
			if an ~= bn then return an < bn end
			return a.session < b.session
		end
		table.sort(with, by_destination)
		table.sort(without, by_destination)
		local items = {}
		for _, item in with do table.insert(items, item) end
		for _, item in without do table.insert(items, item) end
		table.insert(items, { label = NEW_SESSION, detail = "Name it yourself", group = "New", new = true })
		cx:pick({ items = items, placeholder = "Open " .. tostring(workspace.name) .. " in…", action = "open" }):next(function(choice, failure, c)
			local here = c or cx
			if failure then fail(here, workspace, failure) return end
			if not choice then return end
			if choice.new then
				if live(here, workspace, opts) then ask_name(here, workspace, opts, host) end
			else
				open_in_session(here, workspace, opts, host, choice.session)
			end
		end)
	end)
end

-- Focuses an agent already running in one of the workspace's tabs, idle ones included; otherwise opens a tab
-- running OMP there, in the current session.
function WorkspaceSessions.start_agent(cx, workspace, opts)
	guarded(cx, workspace, function()
		if not live(cx, workspace, opts) then return end
		local entry = presence(WorkspaceSessions.observe(cx), workspace, opts)
		if entry and entry.running then
			focus_destination(cx, entry.running)
			return
		end
		if not cx.layout:new_tab({ cwd = workspace.path, command = "omp" }) then error("the tab was not opened") end
		if opts and opts.opened then opts.opened(workspace) end
	end)
end

-- Focuses an observed tab of the workspace, asking when several exist. Never creates a session or tab.
function WorkspaceSessions.show_open(cx, workspace, opts)
	guarded(cx, workspace, function()
		if not live(cx, workspace, opts) then return end
		local observation = WorkspaceSessions.observe(cx)
		local entry = presence(observation, workspace, opts)
		if workspace.agent_pane then
			local target
			for _, agent in entry and entry.agents or {} do
				if agent.pane == tonumber(workspace.agent_pane) then target = agent end
			end
			if target then
				focus_destination(cx, target)
			else
				cx:toast("info", "Agent changed", "Choose " .. tostring(workspace.name) .. " again.")
			end
			return
		end
		local destinations = if entry then entry.destinations else {}
		if #destinations == 0 then
			if observation.available then
				cx:toast("info", tostring(workspace.name) .. " not observed", "No tab in this window's current host shows it. Other windows and hosts are unknown.")
			else
				cx:toast("info", "Open tabs unknown", "Tern's sessions and tabs could not be inspected.")
			end
			return
		end
		if #destinations == 1 then
			focus_destination(cx, destinations[1])
			return
		end
		local items = {}
		for _, destination in destinations do
			local tab = if type(destination.tab_name) == "string" and destination.tab_name ~= "" then destination.tab_name else "Tab " .. destination.tab
			table.insert(items, { label = tab, detail = destination.session_name, group = destination.session_name, destination = destination })
		end
		cx:pick({ items = items, placeholder = "Show " .. tostring(workspace.name) .. " in…", action = "show" }):next(function(choice, failure, c)
			local here = c or cx
			if failure then fail(here, workspace, failure) return end
			if not choice then return end
			guarded(here, workspace, function()
				if not live(here, workspace, opts) then return end
				-- Identities may have changed while the picker was open: refocus only the same tab in the same session.
				local observed = WorkspaceSessions.observe(here)
				local fresh = if observed.host == observation.host then presence(observed, workspace, opts) else nil
				for _, destination in if fresh then fresh.destinations else {} do
					if destination.tab == choice.destination.tab and destination.session == choice.destination.session then
						focus_destination(here, destination)
						return
					end
				end
				here:toast("warning", "That tab changed", "Choose " .. tostring(workspace.name) .. " again.")
			end)
		end)
	end)
end

return WorkspaceSessions
