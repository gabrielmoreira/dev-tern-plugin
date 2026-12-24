--!nonstrict
-- Text entry in the panel's native fields, and secrets in diagnostic text. Run from the plugin root:
--   lune run test/native-input.luau
-- Tern edits the field itself; panel.luau reports each edit with its count ("input:N") and the host answers with a
-- model that says how many edits it has heard, so an answer that is already late never puts older text back.
local process = require("@lune/process")
local serde = require("@lune/serde")
local Shim = require("./shim")
local base = string.gsub(process.cwd, "\\", "/")
base = string.gsub(base, "/$", "")

local failures = {}
local function check(name: string, ok: boolean, detail: any?)
	if ok then
		print("PASS " .. name)
	else
		table.insert(failures, name)
		print("FAIL " .. name .. (if detail ~= nil then ": " .. tostring(detail) else ""))
	end
end

-- dev itself is out of scope here: every read answers at once with an empty, healthy result.
local Dev = Shim.load(base .. "/devcli.luau")
local function answers(value)
	return function(_, done)
		done({ ok = true, value = value }, nil)
	end
end
Dev.roots = answers({})
Dev.current = answers({ root = "C:/dev-root", source = "default" })
Dev.workspaces = answers({})
Dev.mirrors = answers({})
Dev.status = answers({ mounts = {} })
Dev.worksets = answers({})
Dev.labels = answers({})
Dev.catalog = answers({})

Shim.load(base .. "/host.luau")
Shim.load(base .. "/window.luau")
local panel = Shim.blocks.panel

local next_pane = 800
Shim.panes = {}
local function open(args)
	next_pane += 1
	local cx = {
		pane = next_pane,
		renders = 0,
		frames = {},
		render = function(self)
			self.renders += 1
		end,
		frame = function(self, ops)
			table.insert(self.frames, ops)
		end,
		open = function() end,
		copy = function() end,
		toast = function() end,
	}
	table.insert(Shim.panes, { pane = cx.pane })
	local state = panel.init(cx, args, nil)
	return state, cx
end

local function find(node, pred)
	if type(node) ~= "table" then
		return nil
	end
	if pred(node) then
		return node
	end
	for _, child in node.c or {} do
		local found = find(child, pred)
		if found then
			return found
		end
	end
	return nil
end

-- The input/editor node the user sees for a field key.
local function shown(state, cx, key: string)
	local model = panel.model(state, cx)
	local function is_field(n)
		return (n.k == "input" or n.k == "editor") and n.p and n.p.key == key
	end
	return find(model.main, is_field) or find(model.layer, is_field)
end

local function press(state, cx, name: string, mods)
	local key = { name = name, ctrl = false, alt = false, shift = false, meta = false }
	for k, v in mods or {} do
		key[k] = v
	end
	return panel.key(state, key, cx)
end

-- One edit as the bundle reports it: the whole text and which edit of that field this is.
local function edit(state, cx, key: string, text: string)
	local count = (state.heard[key] or 0) + 1
	panel.event(state, table.freeze({ ev = "input:" .. count, key = key, value = text }), cx)
end

-- Filter field on the home screen --------------------------------------------------------------------------------
do
	local state, cx = open(nil)
	check("the filter has the keyboard after the panel opens", panel.model(state, cx).focus.key == "f_filter")
	edit(state, cx, "f_filter", "ab")
	local node = shown(state, cx, "f_filter")
	check("the field answers with the typed text and the edits heard", node.p.text == "ab" and node.p.n == 1, serde.encode("json", node.p))
	check("typing draws the panel again", cx.renders > 0)
	edit(state, cx, "f_filter", "abé😀")
	node = shown(state, cx, "f_filter")
	check("Unicode text is kept whole, one more edit heard", node.p.text == "abé😀" and node.p.n == 2, serde.encode("json", node.p))
	check("the filter drives the store", state.store.filter == "abé😀", state.store.filter)
	edit(state, cx, "f_filter", "novo\r\nnome\n")
	check("a pasted line break becomes a space, a trailing one goes", state.fields.f_filter.text == "novo nome", state.fields.f_filter.text)

	state.store.pages.home, state.store.cursor = 3, "some"
	edit(state, cx, "f_filter", "x")
	check("a new filter starts over at the first page and row", state.store.pages.home == 1 and state.store.cursor == nil)

	check("Escape is claimed while there is a filter to clear", table.find(panel.model(state, cx).keys, "escape") ~= nil)
	check("Escape clears the filter", press(state, cx, "escape") == true and shown(state, cx, "f_filter").p.text == "")
	check("Escape with nothing to clear is left to Tern", press(state, cx, "escape") == false
		and table.find(panel.model(state, cx).keys, "escape") == nil)
	check("a chord on a letter is not a shortcut", press(state, cx, "n", { ctrl = true }) == false and state.store.modal == nil)
	press(state, cx, "n")
	check("n opens the create dialog", state.store.modal == "create", state.store.modal)
end

-- Create form -----------------------------------------------------------------------------------------------------
do
	local state, cx = open({ "create" })
	check("the name has the keyboard on the create form", panel.model(state, cx).focus.key == "f_name")
	local function submit()
		return find(panel.model(state, cx).layer, function(n)
			return n.p and n.p.actions and n.p.actions.click == "submit"
		end)
	end
	check("Create starts disabled", submit() and submit().p.disabled ~= nil)
	edit(state, cx, "f_name", "meu-ws")
	check("the name takes the typed text", shown(state, cx, "f_name").p.text == "meu-ws")
	check("typing a name enables Create", submit() and submit().p.disabled == nil, submit() and tostring(submit().p.disabled))
	panel.event(state, { ev = "focus", key = "f_desc" }, cx)
	check("a click on the description moves the keyboard there", state.focus_field == "f_desc", state.focus_field)
	edit(state, cx, "f_desc", "linha um\r\nlinha dois")
	check("paste into the description keeps one paragraph", state.fields.f_desc.text == "linha um linha dois", state.fields.f_desc.text)
	check("the name is unchanged by typing elsewhere", state.fields.f_name.text == "meu-ws")
	edit(state, cx, "f_filter", "late")
	check("an edit of a field the dialog covers is dropped", state.fields.f_filter.text == "", state.fields.f_filter.text)
end

-- Search screen ----------------------------------------------------------------------------------------------------
do
	local state, cx = open({ "search" })
	check("the search field has the keyboard", panel.model(state, cx).focus.key == "f_query")
	edit(state, cx, "f_query", "dev ws")
	check("the search field shows its text", shown(state, cx, "f_query").p.text == "dev ws")
end

-- Collection scope controls must reach the query, while modal controls remain an unapplied draft.
do
	Dev.pull_requests = function(input, done)
		done({ ok = true, value = if input.scope == "all" then { { id = 2, title = "Other author" } } else { { id = 1, title = "Mine" } } }, nil)
	end
	local state, cx = open(nil)
	state.store.screen = "prs"
	panel.event(state, { ev = "action", act = "prs.scope", value = "all" }, cx)
	check("All PRs on the native collection commits its scope", state.store.pr_query.scope == "all")
	check("All PRs shows the other author's cached result", state.store.prs and state.store.prs[1].id == 2)
	local scope = find(panel.model(state, cx).main, function(n) return n.p and n.p.actions and n.p.actions.click == "prs.scope=all" end)
	check("the collection shows All as the applied scope", scope ~= nil and scope.p.on == true)
	panel.event(state, { ev = "action", act = "prs.filters" }, cx)
	panel.event(state, { ev = "action", act = "prs.scope", value = "mine" }, cx)
	panel.event(state, { ev = "action", act = "prs.status", value = "closed" }, cx)
	check("filter choices remain a draft before Apply", state.store.pr_query.scope == "all" and state.store.pr_query.status == "open" and state.store.prs[1].id == 2)
	panel.event(state, { ev = "action", act = "submit" }, cx)
	check("Apply commits the modal scope and status together", state.store.pr_query.scope == "mine" and state.store.pr_query.status == "closed" and state.store.prs and state.store.prs[1].id == 1)
end

-- Opening an editor from a fresh panel must populate its repository chooser from cache.
do
	Dev.catalog = answers({
		{ name = "api", url = "https://example.test/north/api", project = "North" },
		{ name = "api", url = "https://example.test/south/api", project = "South" },
	})
	Dev.workset = answers({ name = "recipe", members = {} })
	for _, action in { "workset.new", "workset.edit", "add" } do
		local state, cx = open(nil)
		state.store.workspaces = { { name = "fixture", path = "C:/dev-root/ws/fixture" } }
		panel.event(state, { ev = "action", act = action, value = if action == "add" then "fixture" else "recipe" }, cx)
		if action ~= "add" then panel.event(state, { ev = "action", act = "member.new", value = "repository" }, cx) end
		panel.event(state, { ev = "action", act = "select.open", value = if action == "add" then "add.repo" else "member.source" }, cx)
		local visible = serde.encode("json", panel.model(state, cx).layer)
		check(action .. " offers both cached homonymous repositories", string.find(visible, "https://example.test/north/api", 1, true) ~= nil and string.find(visible, "https://example.test/south/api", 1, true) ~= nil)
	end
end

-- Secrets in diagnostic text -------------------------------------------------------------------------------------------
do
	local secrets = { "ghp_abcdefghijklmnop", "hunter2", "abc.def.ghi", "s3cr3t" }
	local function leaks(text: string): string?
		for _, secret in secrets do
			if string.find(text, secret, 1, true) then
				return secret
			end
		end
		return nil
	end

	Dev.doctor = function(_, done)
		done({
			ok = true,
			value = {
				status = "degraded",
				root = { path = "C:/dev-root", exists = true, hasDevDir = true },
				checks = {
					{ id = "gh", label = "gh", status = "error", durationMs = 12, message = "auth failed: token=ghp_abcdefghijklmnop for https://me:s3cr3t@github.com/x" },
				},
				messages = { "Authorization: Bearer abc.def.ghi", { message = "password=hunter2" } },
			},
		}, nil)
	end
	local state, cx = open(nil)
	panel.event(state, { ev = "action", act = "settings" }, cx)
	panel.event(state, { ev = "action", act = "doctor" }, cx)
	local encoded = serde.encode("json", panel.model(state, cx).layer)
	check("settings show the doctor report", string.find(encoded, "auth failed", 1, true) ~= nil, encoded)
	check("settings never print a credential from a doctor check or message", leaks(encoded) == nil, leaks(encoded))

	local wcx = Shim.window_cx()
	Shim.cx = wcx
	Dev.set_description = function(_, done)
		done({ ok = false, error = { message = "Could not write token=ghp_abcdefghijklmnop", detail = "https://me:s3cr3t@github.com/x password=hunter2" } }, nil)
	end
	wcx.prompt_answer = "new text"
	Shim.route({ url = "devcli://describe?ws=alpha&path=C%3A%2Fdev-root%2Falpha&text=old" }, wcx)
	local toast = wcx.record.toasts[#wcx.record.toasts]
	check("a failed description save raises an error toast", toast ~= nil and toast.level == "error", toast and serde.encode("json", toast))
	check("the toast never prints a credential", toast ~= nil and leaks(tostring(toast.text) .. "\n" .. tostring(toast.sub)) == nil, toast and serde.encode("json", toast))
end

print(string.format("\n%d failed", #failures))
if #failures > 0 then
	for _, name in failures do
		print("  - " .. name)
	end
	process.exit(1)
end
