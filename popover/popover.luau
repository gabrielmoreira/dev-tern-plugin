-- dev's workspaces popup. A pure UI program: it draws the model window.luau mounts (dev's) and sends
-- clicks back as (action, "act", id); it has no I/O.
local actions: { [string]: { string } } = {}
local generation = 0
local last_data, query, first = nil, "", nil

local function matches(r): boolean
	if query == "" then return true end
	if string.find(string.lower(r.name), query, 1, true) then return true end
	for _, a in r.agents do
		if string.find(string.lower(a.name), query, 1, true) then return true end
	end
	return false
end

local function el(ui, key: string, parent: string, tag: string, classes: string?, text: string?)
	ui.el(key, parent, tag)
	if classes then ui.classes(key, classes) end
	if text then ui.text(key, text) end
end

local function button(ui, key: string, parent: string, label: string, act: string, value: string, classes: string?)
	el(ui, key, parent, "button", "dv-btn" .. (if classes then " " .. classes else ""), label)
	ui.bind(key, "click")
	actions[key] = { act, value }
end

local function icon(ui, key: string, parent: string, name: string, classes: string?)
	el(ui, key, parent, "span", "dv-ic" .. (if classes then " " .. classes else ""))
	ui.icon(key, name)
end

local function sorts(ui, data)
	for _, s in data.sorts do
		ui.classes("sort-" .. s.id, "dv-seg-btn" .. (if s.id == data.sort then " on" else ""))
	end
end

local function body(ui, data)
	if generation > 0 then ui.remove("body" .. generation) end
	generation += 1
	local root = "body" .. generation
	el(ui, root, "pop", "div", "dv-body")
	ui.insert(root, "pop", "foot")
	for k in actions do
		if string.sub(k, 1, 5) ~= "sort-" and k ~= "all" and k ~= "panel" then actions[k] = nil end
	end
	if data.loading then
		el(ui, root .. "-loading", root, "p", "dv-empty", "Loading workspaces…")
		return
	end
	if #data.groups == 0 then
		el(ui, root .. "-empty", root, "p", "dv-empty", "No workspaces yet.")
		return
	end
	first = nil
	for gi, g in data.groups do
		local visible = {}
		for _, r in g.rows do
			if matches(r) then table.insert(visible, r) end
		end
		if #visible == 0 then continue end
		local gk = root .. "-g" .. gi
		el(ui, gk, root, "section", "dv-group")
		if g.title then el(ui, gk .. "-t", gk, "h3", "dv-group-title tone-" .. g.tone, g.title) end
		for _, r in visible do
			first = first or { if r.observed then "go" else "open", r.id }
			local rk = root .. "-" .. r.id
			el(ui, rk, gk, "div", "dv-ws" .. (if r.current then " current" else ""))
			local line = rk .. "-line"
			el(ui, line, rk, "div", "dv-line")
			icon(ui, line .. "-ic", line, if r.observed then "layers" else "folder", if r.observed then "observed" else nil)
			el(ui, line .. "-name", line, "span", "dv-name", r.name)
			if r.root then el(ui, line .. "-root", line, "span", "dv-root", r.root) end
			el(ui, line .. "-status", line, "span", "dv-status tone-" .. r.tone, r.status)
			button(ui, line .. "-go", line, if r.observed then "Go to" else "Open", if r.observed then "go" else "open", r.id)
			button(ui, line .. "-omp", line, "+ OMP", "omp", r.id, "subtle")
			for ai, a in r.agents do
				local ak = rk .. "-a" .. ai
				el(ui, ak, rk, "div", "dv-line dv-agent" .. (if ai == #r.agents then " last" else ""))
				icon(ui, ak .. "-ic", ak, "sparkle")
				el(ui, ak .. "-name", ak, "span", "dv-name", a.name)
				el(ui, ak .. "-age", ak, "span", "dv-age", a.age or "")
				el(ui, ak .. "-status", ak, "span", "dv-status tone-" .. a.tone, a.status)
				button(ui, ak .. "-go", ak, "Go to", "agent", a.id)
			end
		end
	end
	if not first then el(ui, root .. "-none", root, "p", "dv-empty", "No workspace matches “" .. query .. "”.") end
end

local function update(ui, data)
	last_data = data
	sorts(ui, data)
	body(ui, data)
	ui.text("summary", data.summary)
end

return {
	mount = function(ui, data)
		el(ui, "pop", "", "section", "dv-pop")
		el(ui, "head", "pop", "header", "dv-head")
		icon(ui, "head-ic", "head", "layers")
		el(ui, "title", "head", "span", "dv-title", "Workspaces")
		el(ui, "seg", "head", "div", "dv-seg")
		for _, s in data.sorts do
			button(ui, "sort-" .. s.id, "seg", s.label, "sort", s.id, "dv-seg-btn")
		end
		el(ui, "filter", "pop", "input", "dv-filter")
		ui.attr("filter", "placeholder", "Filter workspaces or agents…")
		ui.bind("filter", "input")
		ui.bind("filter", "keydown")
		el(ui, "foot", "pop", "footer", "dv-foot")
		el(ui, "summary", "foot", "span", "dv-summary")
		button(ui, "all", "foot", "All workspaces…", "all", "", "subtle")
		button(ui, "panel", "foot", "Open dev", "panel", "")
		update(ui, data)
		ui.focus("filter")
	end,
	update = update,
	event = function(ui, ev)
		if ev.key == "filter" then
			if ev.ev == "input" then
				query = string.lower(ev.value)
				body(ui, last_data)
			elseif ev.ev == "keydown" and ev.value == "Enter" and first then
				ui.send(first[1], "act", first[2])
			end
			return
		end
		if ev.ev ~= "click" then return end
		local a = actions[ev.key]
		if a then ui.send(a[1], "act", a[2]) end
	end,
}
