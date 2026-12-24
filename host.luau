--!nonstrict
-- The navigator's service half, shared by sidebar and panel placements: it owns the data and every action, and
-- returns the node trees panel.luau draws. Window-only effects go through the `devcli://` route.

local Store = require("./store")
local View = require("./view")
local DevCli = require("./devcli")
local ShellEnv = require("./shellenv")
local Redaction = require("./redaction")
local Forms = require("./forms")
require("./lenses")

local ui = tern.ui
local POLL_MS = 60 * 1000
-- How often the block looks for a change another surface made (kv "changed", stamped by the window half).
local TICK_MS = 2 * 1000

local running: { [number]: any } = {}
local Panel
local settings_view, settings_event
local doctor_view, doctor_context_matches

local function encode(text: string): string
	return (string.gsub(text, "[^%w%-%._~]", function(c)
		return string.format("%%%02X", string.byte(c))
	end))
end

local function alive(state): boolean
	if running[state.cx.pane] ~= state then
		return false
	end
	for _, p in tern.pane.list() do
		if p.pane == state.cx.pane then
			return true
		end
	end
	running[state.cx.pane] = nil
	return false
end

local function field(state, key: string): string
	return state.fields[key].text
end

-- `n` counts the edits of the field this half has heard, so the panel can tell an older text from a new one.
local function input(state, key: string, placeholder: string, aria: string, icon: string?)
	return ui.node("input", { key = key, text = field(state, key), n = state.heard[key], placeholder = placeholder, aria = aria, icon = icon })
end

-- A wrapping multi-line field that holds one paragraph.
local function editor(state, key: string, placeholder: string)
	return ui.node("editor", { key = key, text = field(state, key), n = state.heard[key], placeholder = placeholder })
end

local function label(text: string)
	return ui.text(ui.span(text, "muted strong"))
end

local function choice(text: string, action: string, on: boolean, disabled: string?)
	return View.button(text, action, { on = on, variant = if on then "primary" else "default", disabled = disabled })
end

local form_values = Forms.values
local validate = Forms.validate
local submit = Forms.submit
local reset_form = Forms.reset
local set_field = Forms.set_field

-- The fields this screen draws, by key.
local function shown_fields(state): { [string]: boolean }
	local s = state.store
	local out = {}
	if state.settings then return out end
	local mode = s.modal
	if mode then
		return Forms.shown(state)
	elseif state.queries[s.screen] ~= nil then
		out.f_filter = true
		out.f_project = if s.screen == "prs" and s.prs_ui.picking then true else nil
	elseif s.screen == "search" then
		out.f_query = true
	end
	if not mode and s.ask and Store.question(s.ask.kind, s.ask.mount) then
		out.f_ask = true
	end
	return out
end

-- The field that takes typing on this screen: an asked value first, else the screen's own field.
local function focus_first(state)
	local s = state.store
	local screen = s.modal or s.screen
	local key = if state.settings then nil
		elseif s.modal then Forms.first(state)
		elseif s.ask then "f_ask"
		elseif screen == "search" then "f_query"
		elseif state.queries[screen] ~= nil then "f_filter"
		else nil
	Forms.focus(state, key)
end

-- After a click or key: a new question gets its field (prefilled) and the screen's field gets focus.
local function settle(state, before_screen: string, before_ask)
	local s = state.store
	Forms.sync(state)
	if s.screen ~= before_screen then
		if state.queries[before_screen] ~= nil then state.queries[before_screen] = field(state, "f_filter") end
		if state.queries[s.screen] ~= nil then set_field(state, "f_filter", state.queries[s.screen]) end
	end
	if s.ask and s.ask ~= before_ask then set_field(state, "f_ask", s.ask.value) end
	local dialog = if state.settings then "settings" else s.modal
	if dialog ~= state.dialog_seen then
		local closing = state.dialog_seen ~= nil and dialog == nil
		state.dialog_seen = dialog
		if closing and state.return_focus and shown_fields(state)[state.return_focus] then
			Forms.focus(state, state.return_focus)
		else
			focus_first(state)
		end
	elseif s.screen ~= before_screen or s.ask ~= before_ask then
		focus_first(state)
	end
end

-- Moves the keyboard selection over the workspace rows on screen; `step` is +1 or -1.
local function move_cursor(s, step: number)
	local order = View.order(s)
	if #order == 0 then
		s.cursor = nil
		return
	end
	local at = table.find(order, s.cursor or "")
	if not at then
		s.cursor = if step > 0 then order[1] else order[#order]
	else
		s.cursor = order[math.clamp(at + step, 1, #order)]
	end
end

-- Reloads when the window half stamped a change (a description saved there, a sidebar action), and at least
-- every POLL_MS.
local function poll(state)
	state.timer = tern.timer(TICK_MS, function()
		state.timer = nil
		if not alive(state) then
			return
		end
		local stamp = tern.kv.get("changed")
		if stamp ~= state.seen or tern.now() - state.polled >= POLL_MS then
			state.seen, state.polled = stamp, tern.now()
			Store.preferences(state.store, "list_style")
			Store.refresh(state.store, nil)
		elseif state.store.screen == "home" then
			-- Age only observed transitions. Reuse the block timer, never poll dev for time labels.
			local now = os.time()
			for _, entry in Store.presence_map(state.store) do
				local at = entry.agent and entry.agent.at
				if at and (now - at < 60 or (now - at) // 60 ~= ((state.age_tick or now) - at) // 60) then
					state.store.env.redraw(nil)
					break
				end
			end
			state.age_tick = now
		end
		poll(state)
	end)
end

-- A new split settles before the panel asks the window for anything.
local LAYOUT_SETTLE_MS = 120

Panel = {
	init = function(cx: BlockCx, args: { string }, _saved: any)
		local previous = running[cx.pane]
		if previous and previous.timer then
			previous.timer:cancel()
		end
		local state
		state = {
			cx = cx,
			queries = { home = "", worksets = "", mirrors = "", prs = "", wis = "" },
			fields = {
				f_filter = { text = "" },
				f_query = { text = "" },
				f_ask = { text = "" },
				f_project = { text = "" },
			},
			form = nil,
			validate = validate,
			form_values = form_values,
			seen = tern.kv.get("changed"), -- last change stamp this block reloaded for
			polled = tern.now(),
			heard = {}, -- [field] = number of its last edit that arrived
		}
		reset_form(state)
		state.store = Store.new({
			surface = "block",
			dev = DevCli,
			redraw = function(_)
				settle(state, state.store.screen, state.store.ask)
				if alive(state) then
					cx:render()
				end
			end,
			effect = function(_, kind: string, data)
				if kind == "settings" then
					state.settings = true
					settle(state, state.store.screen, state.store.ask)
					cx:render()
					return
				end
				if kind == "copy" then
					cx:copy(data.text)
					cx:toast("info", "Copied", Redaction.text(data.text))
					return
				end
				local query = {}
				for k, v in data do
					table.insert(query, encode(tostring(k)) .. "=" .. encode(tostring(v)))
				end
				table.sort(query)
				cx:open("devcli://" .. kind .. (if #query > 0 then "?" .. table.concat(query, "&") else ""))
			end,
		})
		running[cx.pane] = state
		local mode = args and args[1]
		if mode == "create" then
			state.store.modal = "create"
			state.store.after_load = function(c) Store.load_sources(state.store, c) end
		elseif mode == "add" and args[2] then
			state.store.modal_ws = args[2]
			state.store.modal = "add"
		elseif mode == "ws" and args[2] then
			state.store.selected = args[2]
			state.store.screen = "ws"
		elseif mode == "settings" then
			state.settings = true
		elseif mode == "search" then
			state.store.screen = "search"
			set_field(state, "f_query", args[2])
			if args[2] and args[2] ~= "" then
				state.store.after_load = function(c) Store.search(state.store, c, args[2]) end
			end
		end
		Store.refresh(state.store, nil)
		poll(state)
		-- A zero-delay callback can run before the host accepts events for this pane.
		-- Request the snapshot after the split settles.
		tern.timer(LAYOUT_SETTLE_MS, function()
			if alive(state) then cx:open("devcli://presence.refresh") end
		end)
		focus_first(state)
		return state
	end,

	title = function(state): string?
		local s = state.store
		if (s.screen == "ws" or s.screen == "add") and s.selected then
			return "dev · " .. tostring(s.selected)
		elseif s.screen == "create" then
			return "dev · new workspace"
		elseif s.screen == "search" then
			return "dev · search"
		end
		return "dev"
	end,

	model = function(state, _cx: BlockCx)
		local s = state.store
		s.filter = field(state, "f_filter")
		local opts = { leaves = {} }
		if state.queries[s.screen] ~= nil then
			local what = { home = "workspaces", worksets = "worksets", prs = "pull requests", wis = "work items", mirrors = "mirrors" }
			local hint = if s.screen ~= "prs" then "Filter " .. what[s.screen]
				elseif s.prs_ui.project then "Find in this project" else "Title, repo, person or number"
			opts.filter = input(state, "f_filter", hint, "Search collection", "search")
			if s.screen == "prs" and s.prs_ui.picking then
				s.prs_pick = field(state, "f_project")
				opts.projects = input(state, "f_project", "Find a project or repo", "Find a project or repo", "search")
			end
		elseif s.screen == "search" then
			opts.query = input(state, "f_query", "Search code, then Enter", "Search mirror contents", "search")
		end
		if s.ask then
			local q = Store.question(s.ask.kind, s.ask.mount)
			if q then
				opts.ask = input(state, "f_ask", q.example, q.text)
			end
		end
		local main = View.render(s, opts)
		local layer = ui.col({})
		if state.settings or s.modal then
			local body = if state.settings then settings_view(state) else Forms.render(state, input, editor)
			local children = {
				View.button("", "modal.close", { key = "close", icon = "x", variant = "quiet", title = "Close dialog" }),
				body,
			}
			if not state.settings then
				table.insert(children, View.with(ui.row(Forms.footer(state)), { key = "dialog-foot", role = View.role("dialog-foot") }))
			end
			layer = ui.col({ ui.node("overlay", {
				key = "dialog", role = View.role("dialog"), arrows = state.picker ~= nil,
				head = if state.settings then "Settings" else Forms.title(state),
				foot = not state.settings,
				actions = { close = "modal.close" },
			}, children) })
		end
		-- The keys the panel claims while it has focus. A text field keeps the ones that type.
		local keys = {}
		if not state.settings and not s.modal then
			table.insert(keys, "f5")
			if s.screen ~= "home" or s.ask or s.filter ~= "" then table.insert(keys, "escape") end
			if s.screen == "home" then
				for _, name in { "up", "down", "/", "n" } do table.insert(keys, name) end
			end
		end
		return {
			main = main, layer = layer, keys = keys, focus = state.focus,
			cursor = if s.screen == "home" and s.cursor then "ws:" .. s.cursor else nil,
			nativeLeaves = opts.leaves,
		}
	end,

	key = function(state, key: Key, cx: BlockCx): boolean?
		local s = state.store
		local screen, ask = s.screen, s.ask
		local name = key.name
		if not s.modal and not state.settings and screen == "home" and not (key.ctrl or key.alt or key.meta) then
			if name == "/" then
				focus_first(state)
				return true
			elseif name == "n" then
				reset_form(state)
				Store.dispatch(s, cx, "create", nil)
				settle(state, screen, ask)
				return true
			end
		end
		if s.modal and Forms.key(state, key, cx) then cx:render() return true end
		if name == "escape" or name == "esc" then
			if state.settings or s.modal then
				state.settings = nil
				Store.dispatch(s, cx, "modal.close", nil)
			elseif s.ask then
				s.ask = nil
			elseif s.screen == "home" and field(state, "f_filter") ~= "" then
				set_field(state, "f_filter", "")
				s.cursor = nil
			elseif s.screen == "home" then
				return false
			else
				Store.dispatch(s, cx, "back", nil)
			end
			settle(state, screen, ask)
			return true
		elseif name == "enter" and not state.settings and not s.modal and s.ask then
			Store.answer(s, cx, s.ask, field(state, "f_ask"))
			settle(state, screen, ask)
			return true
		elseif name == "enter" and s.modal then
			submit(state, cx)
			return true
		elseif name == "enter" and not state.settings and not s.modal and s.screen == "search" then
			Store.search(s, cx, field(state, "f_query"))
			return true
		elseif not state.settings and not s.modal and s.screen == "home" and (name == "up" or name == "down") and not (key.ctrl or key.alt or key.meta) then
			s.filter = field(state, "f_filter")
			move_cursor(s, if name == "down" then 1 else -1)
			return true
		elseif not state.settings and not s.modal and name == "enter" and s.screen == "home" then
			-- The selected row, else the first one on screen (type a few letters, Enter).
			s.filter = field(state, "f_filter")
			local order = View.order(s)
			local target = if s.cursor and table.find(order, s.cursor) then s.cursor else order[1]
			if not target then
				return false
			end
			Store.dispatch(s, cx, "ws", target)
			settle(state, screen, ask)
			return true
		elseif not state.settings and not s.modal and name == "enter" and s.screen == "ws" and s.selected and not (key.ctrl or key.alt or key.meta) then
			Store.dispatch(s, cx, "open", s.selected)
			return true
		elseif not state.settings and not s.modal and name == "f5" then
			Store.refresh(s, cx, true)
			return true
		end
		return false
	end,

	event = function(state, ev: UiEvent, cx: BlockCx)
		local s = state.store
		if ev.ev == "key" then
			if Panel.key(state, { name = ev.value }, cx) then cx:render() end
			return
		end
		-- The panel sends `act=value` in one string; the window half, through "message", sends the two apart.
		if ev.ev == "action" and ev.act == nil and type(ev.value) == "string" then
			local act, value = string.match(ev.value, "^([^=]*)=(.*)$")
			ev = { ev = "action", act = act or ev.value, value = value }
		end
		if ev.ev == "action" and ev.act == "presence.snapshot" then
			local ok, observation = pcall(tern.json.decode, ev.value)
			if not ok or type(observation) ~= "table"
				or (observation.available == true and (type(observation.sessions) ~= "table"
					or type(observation.tabs) ~= "table" or type(observation.panes) ~= "table")) then
				observation = { available = false, complete = false }
			end
			Store.set_presence(s, observation)
			cx:render()
			return
		end
		if ev.ev == "action" and ev.act == "active" then
			if Store.norm(ev.root) == Store.norm(s.active_root) then s.active_ws = ev.value cx:render() end
			return
		end
		local key = ev.key
		local f = type(key) == "string" and state.fields[key]
		local edit = string.match(ev.ev, "^input:(%d+)$")
		if edit then
			state.heard[key] = tonumber(edit)
			ev = { ev = "input", key = key, value = ev.value } -- the event Tern hands over is read-only
		end
		if f and not shown_fields(state)[key] then return end
		if f and ev.ev == "focus" then
			state.focus_field = key
			return
		elseif f and ev.ev == "input" and type(ev.value) == "string" then
			state.focus_field = key
			-- A trailing line break is the Return that submitted the form; a pasted one becomes a space.
			local text = string.gsub(string.gsub(ev.value, "[\r\n]+$", ""), "[\r\n]+", " ")
			if text == f.text then return end
			f.text = text
			Forms.changed(state, key)
			if key == "f_filter" then
				-- A new filter starts the selection over at the first match.
				s.cursor = nil
				s.pages[s.screen] = 1
			end
			-- What the form shows hangs on the text (Create enabled, the name-taken notice): draw it again.
			cx:render()
			return
		end
		if ev.ev ~= "action" or type(ev.act) ~= "string" then
			return
		end
		local act, value = ev.act, ev.value
		if act == "close" and (state.settings or s.modal) then
			state.settings = nil
			Store.dispatch(s, cx, "modal.close", nil)
			settle(state, s.screen, s.ask)
			cx:render()
			return
		end
		if state.settings then
			settings_event(state, ev, cx)
			settle(state, s.screen, s.ask)
			return
		end
		if s.modal == "create" and act == "ws" and value == field(state, "f_name") and Store.workspace(s, value) then
			Store.dispatch(s, cx, "modal.close", nil)
		end
		if s.modal and not Forms.allows(act) then return end
		local screen, ask = s.screen, s.ask
		if (act == "create" or act == "add" or act == "settings") and not s.modal then state.return_focus = state.focus_field end
		if act == "modal.close" then
			Store.dispatch(s, cx, "modal.close", nil)
		elseif act == "submit" then
			submit(state, cx)
			cx:render()
		elseif Forms.action(state, cx, act, value) then
			if act == "src" or not shown_fields(state)[state.focus_field] then focus_first(state) end
			cx:render()
		elseif act == "ask.submit" and s.ask then
			Store.answer(s, cx, s.ask, field(state, "f_ask"))
		elseif act == "search" and (value == nil or value == "") then
			-- The block has a field: the search screen instead of a question.
			s.screen = "search"
			s.ask = nil
			if s.search then
				set_field(state, "f_query", s.search.query)
			end
		else
			if act == "create" or act == "add" or act == "workset.new" or act == "workset.edit" or act == "workset.create" then
				reset_form(state)
			end
			if act == "prs.clear" then set_field(state, "f_filter", "") end
			Store.dispatch(s, cx, act, value)
			if act == "prs.picker" and s.prs_ui.picking then
				set_field(state, "f_project", "")
				Forms.focus(state, "f_project")
				cx:render()
			end
		end
		settle(state, screen, ask)
	end,
}

-- The plugin's settings: which surface "dev: Open" shows (the window half applies a change at once through
-- `devcli://surface`), and dev doctor's report of tools and providers.
doctor_view = function(d)
	if not d then
		return { View.hint("Checks git, bun and the optional tools, the root, and each provider's credentials.") }
	end
	local out = {}
	if d.loading then table.insert(out, ui.progress(nil, "Running dev doctor…")) end
	if d.error then table.insert(out, View.error_card("dev doctor failed", d.error, "doctor-error")) end
	if not d.data then return out end
	if d.loading or d.error then table.insert(out, View.hint("Last successful report, not a current health assessment.")) end
	local r = d.data
	local ok = r.status == "healthy"
	table.insert(out, ui.row({
		ui.badge(tostring(r.status or "?"), if ok then "success" elseif r.status == "error" then "error" else "warning"),
		ui.text(ui.span(tostring((r.root or {}).path or ""), "mono")),
	}))
	local root = r.root or {}
	if root.exists == false or root.hasDevDir == false then
		table.insert(out, View.hint(if root.exists == false then "The root folder does not exist." else "The root has no .dev folder: dev init sets it up."))
	end
	if type(r.checks) == "table" then
		table.insert(out, label("Checks"))
		for _, check in r.checks do
			local body = { ui.row({
				ui.text(ui.span(tostring(check.label or check.id), "strong")),
				ui.badge(tostring(check.status), if check.status == "ok" then "success" elseif check.status == "error" then "error" else "warning"),
				ui.text(ui.span(tostring(math.floor(tonumber(check.durationMs) or 0)) .. " ms", "muted")),
			}) }
			if check.message then table.insert(body, View.hint(Redaction.text(check.message))) end
			table.insert(out, View.with(ui.col(body), { key = tostring(check.id), role = View.role("plan-row") }))
		end
	else
	local tools = {}
	for _, t in r.tools or {} do
		local tone = if t.available then "success" elseif t.required then "error" else "muted"
		local state = if t.available then "found" elseif t.required then "missing" else "absent"
		table.insert(tools, View.with(ui.row({
			ui.text({ ui.span(tostring(t.name), "strong"), ui.span(if t.required then "" else "  optional", "muted") }),
			ui.text(ui.span(View.bounded(tostring(t.version or ""), 40), "muted")),
			ui.badge(state, tone),
		}), { key = "tool:" .. tostring(t.name), role = View.role("plan-row") }))
	end
	if #tools > 0 then
		table.insert(out, label("Tools"))
		table.insert(out, View.with(ui.col(tools), { key = "tools", role = View.role("list") }))
	end
	local providers = {}
	for _, p in r.providerList or {} do
		table.insert(providers, View.with(ui.row({
			ui.text({ ui.span(tostring(p.id), "strong"), ui.span("  " .. tostring(p.type) .. " · " .. Redaction.text(p.target or ""), "muted") }),
			ui.badge(if p.configured then tostring(p.credentialSource or "configured") else "not configured", if p.configured then "success" else "warning"),
		}), { key = "provider:" .. tostring(p.id), role = View.role("plan-row") }))
	end
	if #providers > 0 then
		table.insert(out, label("Providers"))
		table.insert(out, View.with(ui.col(providers), { key = "providers", role = View.role("list") }))
	end
	end
	for i, m in r.messages or {} do
		local text = Redaction.text(if type(m) == "table" then (m.message or m.text or tern.json.encode(m)) else m)
		table.insert(out, View.with(View.hint(text), { key = "doctor-msg" .. i }))
	end
	return out
end

doctor_context_matches = function(entry)
	return entry.root == tern.kv.get("root") and entry.revision == ShellEnv.config().revision
end

-- One preference: its name, the choices side by side, and what choosing means.
local function setting(title: string, act: string, current: string, choices, text: string)
	local buttons = {}
	for _, c in choices do
		table.insert(buttons, View.button(c[2], act .. "=" .. c[1], { variant = "seg", on = current == c[1] }))
	end
	return View.with(ui.col({
		View.with(ui.row({
			View.with(ui.text(ui.span(title)), { role = View.role("setting-name") }),
			View.with(ui.row(buttons), { class = "segments" }),
		}), { role = View.role("setting-top") }),
		View.hint(text),
	}), { role = View.role("setting"), key = "setting-" .. act })
end

local STYLES = { { "detailed", "Detailed" }, { "compact", "Compact" } }

settings_view = function(state)
	local stored, side = tern.kv.get("surface"), tern.kv.get("sidebar_side")
	local config = ShellEnv.config()
	local shell = config.mode == "shell"
	if state.doctor and not doctor_context_matches(state.doctor) then state.doctor = nil end
	local kids = {
		label("Lists"),
		setting("Workspace list", "list_style", Store.style("list_style"), STYLES,
			"Detailed shows repositories and every agent. Compact keeps one line per workspace and opens the rest in place."),
		setting("Status bar popup", "popup_style", Store.style("popup_style"), STYLES, "The same choice for the list above the status bar."),
		label("Opening dev"),
		setting("Status bar click", "widget_click", if tern.kv.get("widget_click") == "open" then "open" else "popup",
			{ { "popup", "Popup" }, { "open", "Open dev" } }, "Popup lists workspaces and their agents. Open dev goes straight to the view chosen below."),
		setting("Open as", "surface", if stored == "panel" or stored == "floating" then stored else "sidebar",
			{ { "sidebar", "Sidebar" }, { "panel", "Panel" }, { "floating", "Floating" } },
			"Sidebar follows you across tabs. Panel stays in the tab where it was opened. Floating opens over the tab."),
		setting("Sidebar side", "sidebar.side", if side == "left" then "left" else "right", { { "left", "Left" }, { "right", "Right" } },
			"Remembered across tabs. Other blocks keep their arrangement."),
		label("Environment"),
		View.with(ui.col({
			View.with(ui.row({
				View.with(ui.text(ui.span(if shell then tostring(config.kind) .. ", " .. tostring(config.shell) else "Inherited from Tern")), { role = View.role("setting-name") }),
				ui.row({
					View.button("", "environment.refresh", {
						icon = "refresh", variant = "quiet", title = "Refresh environment",
						disabled = if shell then nil else "Inherited mode uses Tern's current environment",
					}),
					View.button("Change…", "environment", { icon = "terminal", title = "Choose environment" }),
				}),
			}), { role = View.role("setting-top") }),
			View.hint(if shell then "Runs every startup command of this shell, credential tools included, in each command's folder. Variables stay in memory only."
				else "No shell profile runs. Choose a shell when dev needs variables that only your profile sets."),
			ui.kv({ { ui.span("dev", "muted"), ui.span(if shell then "DEV_TERN_BIN, then PATH of that shell" else DevCli.binary(), "mono") } }),
		}), { role = View.role("setting"), key = "setting-environment" }),
		View.with(ui.row({
			label("Health"),
			View.button(if state.doctor then "Run again" else "Run dev doctor", "doctor", {
				icon = "stethoscope", variant = "quiet", busy = state.doctor ~= nil and state.doctor.loading,
			}),
		}), { role = View.role("section"), key = "doctor-head" }),
	}
	for _, n in doctor_view(state.doctor) do
		table.insert(kids, n)
	end
	return View.with(ui.col(kids), { key = "settings", role = View.role("form") })
end

settings_event = function(state, ev: UiEvent, cx: BlockCx)
		if ev.ev ~= "action" then
			return
		end
		if ev.act == "modal.close" then state.settings = nil return end
		if ev.act == "widget_click" and (ev.value == "popup" or ev.value == "open") then
			tern.kv.set("widget_click", ev.value)
			cx:render()
		elseif ev.act == "surface" and (ev.value == "sidebar" or ev.value == "panel" or ev.value == "floating") then
			tern.kv.set("surface", ev.value)
			cx:open("devcli://surface?value=" .. ev.value)
			cx:render()
		elseif ev.act == "sidebar.side" and (ev.value == "left" or ev.value == "right") then
			tern.kv.set("sidebar_side", ev.value)
			cx:open("devcli://sidebar.side?value=" .. ev.value)
			cx:render()
		elseif (ev.act == "list_style" or ev.act == "popup_style") and (ev.value == "detailed" or ev.value == "compact") then
			tern.kv.set(ev.act, ev.value)
			state.store.list_style = Store.style("list_style")
			cx:render()
		elseif ev.act == "environment" then
			cx:open("devcli://environment")
		elseif ev.act == "environment.refresh" then
			state.doctor = nil
			cx:open("devcli://environment.refresh")
			cx:render()
		elseif ev.act == "doctor" and not (state.doctor and state.doctor.loading) then
			local previous = state.doctor
			local entry = {
				loading = true, root = tern.kv.get("root"), revision = ShellEnv.config().revision,
				data = if previous and doctor_context_matches(previous) then previous.data else nil,
			}
			state.doctor = entry
			cx:render()
			DevCli.doctor({ root = entry.root }, function(r, _)
				if state.doctor ~= entry or not doctor_context_matches(entry) or not alive(state) then return end
				entry.loading = false
				if r.ok then
					entry.data = r.value
				else
					entry.error = r.error
				end
				if state.doctor == entry then
					cx:render()
				end
			end)
		end
end

tern.block.define("panel", Panel)

-- What the window half tells one panel; false when that panel is not running (yet).
tern.on("message", function(ev)
	local state = running[ev.data.pane]
	if not state or not alive(state) then return false end
	Panel.event(state, ev.data.event, state.cx)
	state.cx:render()
	return true
end)
