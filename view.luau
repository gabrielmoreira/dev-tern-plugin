--!nonstrict
-- Node trees for the navigator block. An icon rail beside a fixed header, the collection filter and the alerts, above one
-- scrolling `devcli.body`. The host hands in the native inputs (`opts.filter`, `opts.query`, `opts.ask`);
-- New, Add and Settings are composed by the host into the block's overlay, never into this tree. Every click is
-- an action `name` or `name=value`; Tern splits `=` into `act` and `value`.

local Store = require("./store")
local Redaction = require("./redaction")
local Moments = require("./moments")

local ui = tern.ui
local View = {}

local PAGE = 50 -- rows per presentation page; filtering always runs over the whole inventory first
local MAX_DESC = 160 -- one line of a row; the panel's width shortens it further, this only bounds the text sent
local DIR_PAGE = 100 -- entries drawn per folder page; Prev/Next reach the rest

-- What an action names a workspace by. The panel shows one root, so its name; the popup lists every root, so its row id.
function View.id(w): string
	return tostring(w.row_id or w.name)
end

local function role(name: string): string
	return "devcli." .. name
end

local function with(node, props: { [string]: any })
	local p = node.p or {}
	for k, v in props do
		p[k] = v
	end
	node.p = p
	return node
end

-- Cuts at a code point boundary so multi-byte names never end in a broken character.
local function bounded(text: string?, limit: number): string
	local value = tostring(text or "")
	local n = utf8.len(value)
	if n == nil then
		return if #value <= limit then value else string.sub(value, 1, limit) .. "…"
	end
	if n <= limit then
		return value
	end
	return string.sub(value, 1, (utf8.offset(value, limit + 1) :: number) - 1) .. "…"
end

local function act(name: string, value: string?): string
	if value then
		return name .. "=" .. value
	end
	return name
end

local function plural(n: number, one: string, many: string): string
	return string.format("%d %s", n, if n == 1 then one else many)
end

-- A plain node, not ui.button: panel.luau draws it and knows variants and marks (seg, tab, tick, tone) Tern's own does not.
local function button(text: string, action: string?, props: { [string]: any }?)
	local p = { text = text, actions = { click = action }, size = "sm" }
	if props then
		for k, v in props do
			p[k] = v
		end
	end
	return ui.node("button", p)
end

local function short_sha(sha: string?): string
	return if type(sha) == "string" then string.sub(sha, 1, 8) else ""
end

local function card(head, children, props)
	return ui.card(head, children, props or {})
end

local function hint(text: string)
	return with(ui.text(ui.span(text, "muted")), { role = role("hint") })
end


local function safe_detail(text: string): string
	local out = {}
	local count = 0
	for line in string.gmatch(text, "[^\r\n]+") do
		count += 1
		if count > 8 then
			table.insert(out, "…")
			break
		end
		local scrubbed = Redaction.text(line)
		table.insert(out, if #scrubbed > 240 then string.sub(scrubbed, 1, 240) .. "…" else scrubbed)
	end
	return table.concat(out, "\n")
end

local ERROR_CONTEXT_FIELDS = {
	{ "Operation", "operation" }, { "Executable", "executable" }, { "Directory", "cwd" },
	{ "Root", "root" }, { "Environment", "environment" }, { "Shell", "shell" },
}

-- Copy only presentation-safe fields, never arbitrary provider details or a captured environment.
local function error_text(title: string, e): string
	local lines = { title, "Code: " .. tostring(e.code or "ERROR"), tostring(e.message or "The operation failed.") }
	local c = e.context
	if type(c) == "table" then
		for _, field in ERROR_CONTEXT_FIELDS do
			if c[field[2]] ~= nil then table.insert(lines, field[1] .. ": " .. tostring(c[field[2]])) end
		end
		if c.durationMs then table.insert(lines, "Elapsed: " .. tostring(math.floor(c.durationMs)) .. " ms") end
	end
	local details = e.details
	if type(details) == "table" then
		if type(details.field) == "string" then table.insert(lines, "Required input: " .. details.field) end
		if type(details.choices) == "table" then
			local choices = {}
			for _, choice in details.choices do
				if type(choice) == "string" then table.insert(choices, choice) end
			end
			if #choices > 0 then table.insert(lines, "Choices: " .. table.concat(choices, ", ")) end
		end
	end
	if e.detail and e.detail ~= "" then table.insert(lines, "Details:\n" .. safe_detail(tostring(e.detail))) end
	if e.nextStep and e.nextStep ~= "" then table.insert(lines, "Suggested next step (not run):\n" .. tostring(e.nextStep)) end
	return Redaction.text(table.concat(lines, "\n"))
end

-- Safe execution facts, never the child's environment or a profile's captured output.
local function error_body(e)
	local body = { ui.text(Redaction.text(e.message or "The operation failed.")) }
	local c = e.context
	if type(c) == "table" then
		local facts = {}
		for _, field in ERROR_CONTEXT_FIELDS do
			local value = c[field[2]]
			if value ~= nil then table.insert(facts, { ui.span(field[1], "muted"), ui.span(Redaction.text(value), "mono") }) end
		end
		if c.durationMs then table.insert(facts, { ui.span("Elapsed", "muted"), ui.span(tostring(math.floor(c.durationMs)) .. " ms") }) end
		table.insert(body, ui.kv(facts))
	end
	if e.detail and e.detail ~= "" then
		local detail = safe_detail(tostring(e.detail))
		if detail ~= "" then table.insert(body, ui.code(detail)) end
	end
	if e.nextStep and e.nextStep ~= "" then
		table.insert(body, hint("Suggested next step (not run):"))
		table.insert(body, ui.text(Redaction.text(e.nextStep)))
	end
	return body
end

local function error_card(title: string, e, key: string)
	local body = error_body(e)
	table.insert(body, ui.row({
		button("Copy error details", act("copy", error_text(title, e)), { variant = "quiet", icon = "copy" }),
	}))
	return with(card({ ui.span(title, "strong") }, body, {
		icon = "warn", meta = { ui.span(tostring(e.code or "ERROR"), "muted") },
	}), { key = key, tone = "error" })
end

-- Busy work, the last result, a refusal and a pending confirmation, in that order.
local function banners(s): { any }
	local out = {}
	local busy = {}
	for _, label in s.busy do
		table.insert(busy, label)
	end
	table.sort(busy)
	for i, label in busy do
		table.insert(out, with(ui.progress(nil, label), { key = "busy" .. i }))
	end
	if s.confirm then
		local c = s.confirm
		local lines = {}
		for _, line in c.lines do
			table.insert(lines, ui.text(Redaction.text(line)))
		end
		local input = table.clone(c.input or {})
		if input.root == nil then input.root = s.active_root end
		table.insert(lines, ui.code(Redaction.text(c.cmd or s.dev.describe(c.op, input)), "sh"))
		table.insert(lines, ui.row({
			button("Confirm", "confirm.yes", { variant = c.variant or "primary" }),
			button("Cancel", "confirm.no", { variant = "quiet" }),
		}))
		table.insert(out, with(card({ ui.span(c.title, "strong") }, lines, { icon = "warn" }), {
			key = "confirm",
			tone = c.tone or "warning",
		}))
	end
	if s.failure then
		local f = s.failure
		local e = f.error
		local body = error_body(e)
		local actions = {
			button("Copy error details", act("copy", error_text(f.label .. " failed", e)), { variant = "quiet", icon = "copy" }),
		}
		for i, r in f.remedies do
			table.insert(actions, button(r.label, act("remedy", tostring(i)), { variant = r.variant or "default" }))
		end
		if e.nextStep then
			table.insert(actions, button("Copy suggestion", act("copy", Redaction.text(e.nextStep)), { variant = "quiet", icon = "copy" }))
		end
		table.insert(actions, button("Dismiss", "dismiss", { variant = "quiet" }))
		table.insert(body, ui.row(actions))
		table.insert(out, with(card({ ui.span(f.label .. " failed", "strong") }, body, {
			icon = "warn",
			meta = { ui.span(e.code, "muted") },
		}), { key = "failure", tone = "error" }))
	elseif s.notice then
		local n = s.notice
		local spans = { ui.span(Redaction.text(n.text), n.tone or "success") }
		if n.sub then
			table.insert(spans, ui.span("  " .. Redaction.text(n.sub), "muted"))
		end
		table.insert(out, with(ui.row({ ui.text(spans), button("", "dismiss", { icon = "x", variant = "quiet", title = "Dismiss" }) }), {
			key = "notice",
			role = role("notice"),
		}))
	end
	return out
end

-- Screens that list a paged collection, and the top-level destination each screen belongs to.
local COLLECTION = { home = "home", worksets = "worksets", mirrors = "mirrors", prs = "prs", wis = "wis" }
local TOP = { home = "home", ws = "home", worksets = "worksets", mirrors = "mirrors", mirror = "mirrors", search = "mirrors", prs = "prs", pr = "prs", wis = "wis", wi = "wis" }
local NAV = {
	{ "Workspaces", "home", "layers" }, { "Pull requests", "prs", "merge" }, { "Work items", "wis", "list-checks" },
	{ "Mirrors", "mirrors", "database" }, { "Worksets", "worksets", "grid" },
}

-- The icon rail: the top-level collections, and Settings at the bottom. The only loud count is agents waiting for you.
local function rail(s)
	local top = TOP[s.screen]
	local waiting = 0
	for _, entry in Store.presence_map(s) do waiting += entry.attention end
	local kids = {}
	for _, item in NAV do
		local count = if item[2] == "home" then waiting elseif item[2] == "prs" and s.prs then #s.prs else 0
		local note = if count == 0 then "" elseif item[2] == "home"
			then "\n" .. plural(count, "agent needs you", "agents need you") else "\n" .. tostring(count) .. " loaded"
		table.insert(kids, button("", item[2], {
			icon = item[3], variant = "quiet", on = top == item[2], title = item[1] .. note, key = "nav-" .. item[2],
			tone = if item[2] == "home" then "warning" else nil,
			count = if count == 0 then nil elseif count > 99 then "99+" else count,
		}))
	end
	table.insert(kids, with(ui.col({}), { role = role("rail-gap") }))
	table.insert(kids, button("", "settings", { icon = "sliders", variant = "quiet", title = "Settings", key = "settings" }))
	return with(ui.col(kids), { role = role("rail"), key = "rail" })
end

local function reload_button(s)
	local worksets = s.screen == "worksets"
	return button("", if worksets then "worksets.refresh" else "refresh", {
		icon = "refresh", variant = "quiet", key = "reload",
		title = "Reload from dev" .. (if s.loaded_at then "\nLast read at " .. os.date("%H:%M", s.loaded_at) else ""),
		busy = if worksets then s.busy.worksets ~= nil else s.loading,
	})
end

-- The fixed header of a collection: its name, the root it reads, everything rarely needed in one menu, reload and New.
local function header(s)
	local entry = Store.root_entry(s, s.active_root)
	local is_default = entry ~= nil and entry.isDefault == true
	local title = "Workspaces"
	for _, item in NAV do
		if item[2] == s.screen then title = item[1] end
	end
	local new = if s.screen == "worksets" then { "workset.new", "New workset" }
		elseif s.screen == "mirrors" then { "mirror.add", "Add a mirror (dev mirror add)" }
		else { "create", "New workspace" }
	return with(ui.row({
		with(ui.text(ui.span(title)), { role = role("screen") }),
		with(ui.row({
			button(if entry then tostring(entry.alias) else "root", "roots", {
				variant = "quiet", key = "root-badge", tone = if is_default or not entry then nil else "warning",
				title = "dev root: " .. tostring(s.active_root or "?")
					.. (if is_default then " (default)" elseif entry then " (not the default)" else "") .. "\nClick to choose another root",
			}),
			ui.node("menu", { key = "tools", icon = "more", title = "More" }, {
				button("Sync providers", "sync.data", {
					icon = "download", variant = "quiet", key = "sync",
					title = "dev sync data: repository lists, pull requests and work items",
				}),
				button("Search code", "search", { icon = "search", variant = "quiet", title = "Search the code in your mirrors (dev qmd search)" }),
				button("Choose dev root", "roots", { icon = "database", variant = "quiet" }),
			}),
			reload_button(s),
			button("", new[1], { icon = "plus", variant = "default", title = new[2], key = "new" }),
		}), { role = role("tools") }),
	}), { role = role("header"), key = "header" })
end

local DETAIL_BACK = { ws = "home", mirror = "mirrors", search = "mirrors", pr = "back", wi = "back", roots = "home" }
local DETAIL_TITLE = { pr = "Pull request", wi = "Work item", search = "Search mirrors", roots = "Dev roots" }

-- The header of every screen that is not a collection: back, what is open, its own menu and reload.
local function crumb(s, title: string, menu)
	local tools = { reload_button(s) }
	if menu then table.insert(tools, 1, menu) end
	return with(ui.row({
		button("", DETAIL_BACK[s.screen] or "home", { icon = "back", variant = "quiet", title = "Back", key = "back" }),
		with(ui.text(ui.span(title)), { role = role("screen"), title = title }),
		with(ui.row(tools), { role = role("tools") }),
	}), { role = role("header"), key = "header" })
end

local function section(title: string, count: number?, tail)
	local spans = { ui.span(title, "muted") }
	if count then table.insert(spans, ui.span("  " .. tostring(count), "muted")) end
	local kids = { with(ui.text(spans), { class = "cut" }) }
	if tail then table.insert(kids, tail) end
	return with(ui.row(kids), { role = role("section"), key = "sec-" .. title })
end

-- One quiet line of a row, shortened by the panel's width: the left part gives way, the right part never does.
local function sub(left, right: string?)
	local kids = { with(ui.text(left), { class = "cut" }) }
	if right then table.insert(kids, with(ui.text(ui.span(right, "muted")), { class = "side" })) end
	return with(ui.row(kids), { class = "item-sub" })
end

-- A list row: its title, what matters about it on the right, quiet lines below. `open` is what a click does; `tools` are
-- icon buttons that show over the right side while the row is hovered or focused; `stay` are always there; `tip` is the
-- tooltip and carries in full whatever the row shortens.
local function item(p)
	local top = {}
	if p.lead then table.insert(top, p.lead) end
	table.insert(top, with(ui.text(p.title), { class = "item-title cut" }))
	if p.state then table.insert(top, with(ui.text(p.state), { class = "side" })) end
	for _, node in p.stay or {} do table.insert(top, node) end
	local kids = { with(ui.row(top), { class = "item-top" }) }
	for _, node in p.lines or {} do table.insert(kids, node) end
	if p.tools and #p.tools > 0 then table.insert(kids, with(ui.row(p.tools), { class = "item-tools" })) end
	return with(ui.col(kids), {
		class = "item" .. (if p.stay then " stay" else ""), key = p.key, role = role(p.role), title = p.tip,
		actions = if p.open then { click = p.open } else nil,
	})
end

-- The rows of one page under their headings. A heading is drawn when it changes, so a page never starts without one.
local function list(key: string, rows, headings, draw)
	local kids, last = {}, nil
	for _, x in rows do
		local title = headings and headings[x]
		if title and title ~= last then
			last = title
			table.insert(kids, with(ui.text(ui.span(title, if title == "Needs you" then "warning" else "muted")), {
				role = role("group"), key = "group:" .. title,
			}))
		end
		table.insert(kids, draw(x))
	end
	return with(ui.col(kids), { key = key, role = role("list") })
end

local function lower(value: any): string
	return string.lower(tostring(value or ""))
end

-- Lowercased scalar fields of `t`: the searchable metadata of an item.
local function scalars(t, out: { string })
	if type(t) ~= "table" then return end
	for _, v in t do
		local kind = type(v)
		if kind == "string" or kind == "number" then table.insert(out, lower(v)) end
	end
end

-- Everything loaded about a workspace: its own fields, health, mounts (path, revision, branch) and extra folders.
local function workspace_text(s, w): string
	local out = {}
	scalars(w, out)
	for _, a in (Store.presence_for(s, w) or {}).agents or {} do table.insert(out, lower(a.name)) end
	table.insert(out, lower((Store.health(s, w))))
	local st = s.status[w.name]
	local mounts = if st and type(st.data) == "table" and type(st.data.mounts) == "table" then st.data.mounts else {}
	for _, m in mounts do
		scalars(m, out)
		if type(m.desired) == "table" then
			scalars(m.desired, out)
			scalars(m.desired.revision, out)
		end
		if type(m.observed) == "table" then scalars(m.observed.currentRevision, out) end
	end
	for _, f in (s.folders[w.name] or {}) do
		table.insert(out, lower(f.name))
	end
	return table.concat(out, "\n")
end

local function pr_text(pr): string
	local out = {}
	for _, v in { pr.title, pr.id, pr.repository, pr.project, pr.author, pr.sourceBranch, pr.targetBranch, pr.status } do
		table.insert(out, lower(v))
	end
	return table.concat(out, "\n")
end

local function wi_text(w): string
	local out = {}
	for _, v in { w.id, w.title, w.type, w.state, w.assignedTo } do
		if v ~= tern.json.null then table.insert(out, lower(v)) end
	end
	return table.concat(out, "\n")
end

-- Parse an ISO-8601 timestamp without relying on local timezone or accepting provider sentinels.
local function timestamp(value): number?
	if type(value) ~= "string" then return nil end
	local y, m, d, h, minute, second, tail = string.match(value,
		"^(%d%d%d%d)%-(%d%d)%-(%d%d)[Tt](%d%d):(%d%d):(%d%d)(.*)$")
	if not y then return nil end
	local zone = string.match(tail, "^([Zz])$")
	if not zone then zone = string.match(tail, "^([+-]%d%d:%d%d)$") end
	if not zone then
		local fraction = string.match(tail, "^%.%d+([Zz])$")
		if not fraction then fraction = string.match(tail, "^%.%d+([+-]%d%d:%d%d)$") end
		zone = fraction
	end
	if not zone then return nil end
	y, m, d, h, minute, second = tonumber(y), tonumber(m), tonumber(d), tonumber(h), tonumber(minute), tonumber(second)
	if y == 1 or y < 1970 or m < 1 or m > 12 or h > 23 or minute > 59 or second > 59 then return nil end
	local month_days = { 31, if y % 4 == 0 and (y % 100 ~= 0 or y % 400 == 0) then 29 else 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }
	if d < 1 or d > month_days[m] then return nil end
	local year = y - (if m <= 2 then 1 else 0)
	local era = math.floor(year / 400)
	local yoe = year - era * 400
	local shifted_month = m + (if m > 2 then -3 else 9)
	local doy = math.floor((153 * shifted_month + 2) / 5) + d - 1
	local days = era * 146097 + yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy - 719468
	local offset = 0
	if string.upper(zone) ~= "Z" then
		local sign, zh, zm = string.match(zone, "^([+-])(%d%d):(%d%d)$")
		if not sign or tonumber(zh) > 23 or tonumber(zm) > 59 then return nil end
		offset = (tonumber(zh) * 60 + tonumber(zm)) * 60 * (if sign == "+" then 1 else -1)
	end
	return days * 86400 + h * 3600 + minute * 60 + second - offset
end

local function age(value): string?
	local then_at = timestamp(value)
	if not then_at then return nil end
	local seconds = math.max(0, os.time() - then_at)
	if seconds < 3600 then return tostring(math.floor(seconds / 60)) .. "m" end
	if seconds < 86400 then return tostring(math.floor(seconds / 3600)) .. "h" end
	if seconds < 604800 then return tostring(math.floor(seconds / 86400)) .. "d" end
	return tostring(math.floor(seconds / 604800)) .. "w"
end

-- Time an agent has been in its current state: exact minutes, then hours and days rounded to the nearest and
-- marked `~`. Nil when the window did not see the state begin.
function View.agent_age(at: number?): string?
	if not at then return nil end
	local seconds = math.max(0, os.time() - at)
	if seconds < 60 then return "<1m" end
	if seconds < 3600 then return tostring(math.floor(seconds / 60)) .. "m" end
	local hours = math.floor(seconds / 3600 + 0.5)
	if hours < 24 then return tostring(hours) .. "h" end
	return tostring(math.floor(seconds / 86400 + 0.5)) .. "d"
end

local statuses = {
	waiting_input = "Waiting for input", done = "Finished", failed = "Failed",
	working = "Working", alert = "Unread alert",
}

function View.agent_status(agent)
	return if agent.state == "waiting_input" then "Waiting" else statuses[agent.state]
end

function View.agent_label(agent)
	return agent.name .. " · " .. statuses[agent.state]
end

-- Agents first, then tabs without one ("Open in Tern"), then everything else; the activity sort keeps this order.
local function group_of(entry)
	if not entry then return "other" end
	if not entry.agent then return "open" end
	return if entry.attention > 0 then "attention" else "working"
end


-- "3d ago, 2026-12-20 13:57 UTC" for a provider's ISO timestamp; the caller has checked that `age` can read it.
local function pr_date_facts(pr)
	local items = {}
	for _, field in { { "Created", pr.createdAt }, { "Updated", pr.updatedAt } } do
		local relative = age(field[2])
		if relative then
			local day, clock, zone = string.match(field[2], "^(%d+%-%d+%-%d+)T(%d+:%d+)[%d:.]*(.*)$")
			local exact = if day then day .. " " .. clock .. (if zone == "Z" then " UTC" elseif zone ~= "" then " " .. zone else "") else field[2]
			table.insert(items, { field[1], relative .. " ago, " .. exact })
		elseif field[1] == "Updated" then
			table.insert(items, { "Updated", "Not reported" })
		end
	end
	return items
end


local function decoded(text: string): string
	return (string.gsub(text, "%%(%x%x)", function(hex) return string.char(tonumber(hex, 16) :: number) end))
end

-- Who a mirror belongs to: its GitHub owner, or its Azure DevOps project with the organization. Read from the source
-- URL (never shown: it may carry credentials), else from the checkout's place under mirrors/<host>/. Nil when unknown.
local function mirror_owner(m): (string?, string?)
	local url = tostring(m.sourceUrl or "")
	local host, path = string.match(url, "^%a[%w+.-]*://([^/]+)/(.*)$")
	if not host then host, path = string.match(url, "^([^/:]+@[^/:]+):(.+)$") end
	if not host then
		host, path = string.match((string.gsub(tostring(m.path or ""), "\\", "/")), "/mirrors/([^/]+)/(.+)$")
	end
	if not host then return nil end
	host = string.gsub(string.lower(string.match(host, "([^@]*)$") :: string), ":%d+$", "")
	local parts = {}
	for part in string.gmatch(path, "[^/]+") do table.insert(parts, decoded(part)) end
	if host == "github.com" then return if #parts >= 2 then parts[1] else nil end
	local organization, project
	if host == "dev.azure.com" then
		organization, project = parts[1], parts[2]
		if project == "_git" then project = parts[3] end -- the project's own repository
	elseif host == "ssh.dev.azure.com" or host == "vs-ssh.visualstudio.com" then
		organization, project = parts[2], parts[3]
	else
		organization = string.match(host, "^([^.]+)%.visualstudio%.com$")
		if not organization then return nil end
		local at = if string.lower(parts[1] or "") == "defaultcollection" then 2 else 1
		project = parts[at]
		if project == "_git" then project = parts[at + 1] end
	end
	if not organization or not project then return nil end
	return project, organization
end

-- The heading of every mirror. Two owners with one name stay apart: the Azure ones then also name their organization.
local function mirror_headings(mirrors): { [any]: string }
	local owner, homes, first = {}, {}, {}
	for _, m in mirrors do
		local name, organization = mirror_owner(m)
		if name then
			local id = lower(name) .. "\n" .. lower(organization)
			owner[m] = { id = id, name = name, organization = organization }
			first[id] = first[id] or name
			homes[lower(name)] = homes[lower(name)] or {}
			homes[lower(name)][id] = true
		end
	end
	local out = {}
	for _, m in mirrors do
		local o = owner[m]
		if not o then
			out[m] = "Other mirrors"
		else
			local same = homes[lower(o.name)]
			out[m] = first[o.id] .. (if o.organization and next(same, next(same)) ~= nil then " (" .. o.organization .. ")" else "")
		end
	end
	return out
end

local function mirror_text(m): string
	local out = {}
	local name, organization = mirror_owner(m)
	for _, v in { m.name, m.branch, m.path, name or "", organization or "" } do
		table.insert(out, lower(v))
	end
	return table.concat(out, "\n")
end

local function by_name(a, b): boolean
	local x, y = lower(a.name), lower(b.name)
	if x ~= y then return x < y end
	return tostring(a.name) < tostring(b.name)
end

-- Workspaces in the chosen order, and the date the two date orders use. Shared with the status-bar popup.
-- Status: agents that need you, agents at work, open in Tern, the rest. Recent: the last use or agent activity.
function View.sort_workspaces(workspaces, seen, sort: string?): ({ any }, { [any]: number })
	local out, date = table.clone(workspaces), {}
	if sort == "recent" or sort == "created" then
		for _, w in out do
			local created = timestamp(w.createdAt)
			if sort == "created" then
				date[w] = created
			else
				local entry = seen[Store.norm(w.path)]
				local used, agent = timestamp(w.lastUsedAt), nil
				for _, a in entry and entry.agents or {} do
					if a.at and a.at > (agent or 0) then agent = a.at end
				end
				date[w] = if used and agent then math.max(used, agent) else used or agent or created
			end
		end
		table.sort(out, function(a, b)
			local x, y = date[a] or 0, date[b] or 0
			if x ~= y then return x > y end
			return by_name(a, b)
		end)
	elseif sort == "name" then
		table.sort(out, by_name)
	else
		table.sort(out, function(a, b)
			local x, y = seen[Store.norm(a.path)], seen[Store.norm(b.path)]
			if not x or not y then
				if x ~= y then return x ~= nil end
			else
				if Store.agent_before(x.agent, y.agent) then return true end
				if Store.agent_before(y.agent, x.agent) then return false end
			end
			return by_name(a, b)
		end)
	end
	return out, date
end

local GROUPS = { attention = "Needs you", working = "Working", open = "Open in Tern", other = "Not open" }

-- The heading of every workspace in `sorted`, or nil when this order has none. Always over the whole inventory, so a filter
-- or a page never renames a group.
function View.workspace_headings(sorted, seen, date, sort: string?, moments: boolean?)
	if sort == "name" then return nil end
	if sort == "recent" or sort == "created" then
		return if moments == false then nil else Moments.headings(sorted, date, os.time())
	end
	if next(seen) == nil then return nil end
	local out = {}
	for _, w in sorted do out[w] = GROUPS[group_of(seen[Store.norm(w.path)])] end
	return out
end

-- Every loaded item of `collection` ("home" workspaces, "mirrors", "prs", "wis") whose metadata contains every
-- word of `s.filter`, then the headings and dates of its items when it has them. Pure: runs over the whole inventory,
-- before and independent of presentation paging.
function View.filtered(s, collection: string): ({ any }, { [any]: string }?, { [any]: number }?)
	local source, text, headings, date
	if collection == "home" or collection == "workspaces" then
		local seen = Store.presence_map(s)
		source, date = View.sort_workspaces(s.workspaces, seen, s.workspace_sort)
		headings = View.workspace_headings(source, seen, date, s.workspace_sort, s.workspace_moments)
		text = function(w) return workspace_text(s, w) end
	elseif collection == "worksets" then
		source = table.clone(s.worksets or {})
		table.sort(source, by_name)
		text = function(w) return string.lower(tostring(w.name) .. " " .. tostring(w.description or "")) end
	elseif collection == "mirrors" then
		source, headings = table.clone(s.mirrors), mirror_headings(s.mirrors)
		table.sort(source, function(a, b)
			local x, y = headings[a], headings[b]
			if x ~= y then
				if x == "Other mirrors" or y == "Other mirrors" then return y == "Other mirrors" end
				if lower(x) ~= lower(y) then return lower(x) < lower(y) end
				return x < y
			end
			return by_name(a, b)
		end)
		text = mirror_text
	elseif collection == "prs" then
		source, text = table.clone(s.prs or {}), pr_text
	elseif collection == "wis" then
		source, text = table.clone(s.wis or {}), wi_text
	else
		return {}
	end
	local words = {}
	for word in string.gmatch(lower(s.filter), "%S+") do
		table.insert(words, word)
	end
	if #words == 0 then
		return source, headings, date
	end
	local out = {}
	for _, item in source do
		local hay = text(item)
		local all = true
		for _, word in words do
			if not string.find(hay, word, 1, true) then
				all = false
				break
			end
		end
		if all then table.insert(out, item) end
	end
	return out, headings, date
end

-- The page on screen: `rows` (at most PAGE of the filtered items), its number clamped into range, the page count,
-- the matches (`total`) and the whole collection (`of`).
function View.page(s, collection: string)
	local key = if collection == "workspaces" then "home" else collection
	local all, headings, date = View.filtered(s, key)
	local pages = math.max(1, math.ceil(#all / PAGE))
	local want = math.floor(tonumber((s.pages or {})[key]) or 1)
	local n = math.clamp(want, 1, pages)
	local first, last = (n - 1) * PAGE + 1, math.min(#all, n * PAGE)
	local of = if key == "home" then #s.workspaces elseif key == "mirrors" then #s.mirrors else #(s[key] or {})
	return {
		rows = table.move(all, first, last, 1, {}), headings = headings, date = date or {},
		page = n, pages = pages, total = #all, of = of, first = first, last = last,
	}
end

-- Ids of the workspace rows on screen, top to bottom (what the arrow keys walk).
function View.order(s): { string }
	local out = {}
	for _, w in View.page(s, "home").rows do
		table.insert(out, View.id(w))
	end
	return out
end

local function pager(collection: string, p)
	if p.pages <= 1 then return nil end
	return with(ui.row({
		button("Previous", act("page", collection .. ":" .. tostring(p.page - 1)), {
			variant = "quiet",
			disabled = if p.page <= 1 then "This is the first page" else nil,
		}),
		with(ui.text(ui.span(string.format("%d–%d of %d", p.first, p.last, p.total), "muted")), {
			role = role("pager-count"), title = string.format("Page %d of %d", p.page, p.pages),
		}),
		button("Next", act("page", collection .. ":" .. tostring(p.page + 1)), {
			variant = "quiet",
			disabled = if p.page >= p.pages then "This is the last page" else nil,
		}),
	}), { role = role("pager"), key = "pager-" .. collection })
end

-- "12 workspaces", or "3 of 12 workspaces" while a filter is typed.
local function counted(p, one: string, many: string): string
	return if p.total ~= p.of then string.format("%d of %s", p.total, plural(p.of, one, many)) else plural(p.of, one, many)
end

-- Nothing to list: what this place is for, and the way out of it.
local function empty(icon: string, title: string, text: string, action)
	local kids = {
		ui.node("icon", { name = icon }), with(ui.text(ui.span(title, "strong")), { class = "empty-title" }), hint(text),
	}
	if action then table.insert(kids, action) end
	return with(ui.col(kids), { class = "empty", role = role("empty"), key = "empty" })
end

local function tab_count(n: number): string
	return string.format("%d %s", n, if n == 1 then "tab" else "tabs")
end

-- What the window's last snapshot says about `w`. Only a positive entry is a claim; every other state is
-- "not observed" or "unknown" because the snapshot covers one native window, never every Tern window.
local function presence_text(s, w): string
	local entry = Store.presence_for(s, w)
	if entry then
		local lines = { "Open in Tern · " .. tab_count(entry.count) }
		for i, d in entry.destinations do
			if i > 8 then
				table.insert(lines, string.format("… and %d more", #entry.destinations - 8))
				break
			end
			table.insert(lines, string.format("• %s › %s", tostring(d.session_name), tostring(d.tab_name)))
		end
		table.insert(lines, "Go to an existing tab or session")
		return table.concat(lines, "\n")
	elseif type(s.presence) == "table" and s.presence.available == true then
		return "Not observed in this window's sessions (other windows are not checked)"
	end
	return "Open tabs unknown: the window has not reported its sessions"
end

local function workspace_status(s, w)
	local label, tone = Store.health(s, w)
	if label == "empty" then return "No repositories", tone end
	if label == "unchecked" or label == "?" then return "Not checked", tone end
	return label, tone
end

-- What a repository needs, in words, its tone, and whether someone has to act on it.
local function mount_state(m): (string, string, boolean)
	local o = m.observed or {}
	local function n(value) return tonumber(value) or 0 end
	local state = tostring(m.state or "?")
	if state == "clean" then return "Clean", "muted", false end
	if state == "missing" then return "Missing", "error", true end
	if state == "diverged" then return "Diverged", "error", true end
	if state == "wrong_revision" then return "Wrong revision", "warning", true end
	if state == "dirty" then
		local changed = n(o.modifiedFiles) + n(o.untrackedFiles)
		return if changed > 0 then changed .. " changed" else "Changed", "warning", true
	end
	if state == "behind" then return if n(o.behindCount) > 0 then n(o.behindCount) .. " behind" else "Behind", "accent", true end
	if state == "ahead" then return if n(o.aheadCount) > 0 then n(o.aheadCount) .. " to push" else "To push", "accent", true end
	return state, "muted", false
end

-- "3 repos", then the one repository that needs something, or how many do.
local function repos_text(s, w): string
	local mounts = tonumber(w.mountCount) or 0
	if mounts == 0 then return "No repositories" end
	local text = plural(mounts, "repo", "repos")
	local st = s.status[w.name]
	local needs = {}
	for _, m in st and type(st.data) == "table" and st.data.mounts or {} do
		local what, _, needed = mount_state(m)
		if needed then table.insert(needs, tostring(m.path) .. " " .. lower(what)) end
	end
	if #needs == 0 then return text end
	return text .. ", " .. (if #needs == 1 then needs[1] else tostring(#needs) .. " need attention")
end

local function agent_tone(a): string
	return if a.state == "working" then "accent" elseif a.state == "done" then "success" elseif a.state == "failed" then "error" else "warning"
end

local function dot(tone: string?)
	return with(ui.text(ui.span("")), { class = "dot " .. (if tone then "tone-" .. tone else "off") })
end

-- Every agent the window sees in `w`, most urgent first. A click goes to that agent, not just to the workspace.
local function agent_rows(w, entry)
	local agents = table.clone((entry and entry.agents) or {})
	if #agents == 0 then return nil end
	table.sort(agents, Store.agent_before)
	local kids = {}
	for _, a in agents do
		local row = {
			dot(agent_tone(a)),
			with(ui.text({ ui.span(tostring(a.name or "Agent")), ui.span("  " .. (statuses[a.state] or ""), agent_tone(a)) }), { class = "cut" }),
		}
		if a.at then table.insert(row, with(ui.text(ui.span(View.agent_age(a.at), "muted")), { class = "side" })) end
		table.insert(kids, with(ui.row(row), {
			class = "agent", key = "agent:" .. View.id(w) .. ":" .. tostring(a.pane), title = "Go to this agent",
			actions = { click = act("agent", tostring(a.pane) .. "|" .. View.id(w)) },
		}))
	end
	return with(ui.col(kids), { class = "agents", role = role("agents"), key = "agents:" .. View.id(w) })
end

local function go_button(s, w, entry, text: string?)
	return if entry
		then button(text or "", act("presence", View.id(w)), {
			icon = "open", variant = "quiet", key = "presence:" .. View.id(w), title = "Go to\n" .. presence_text(s, w),
		})
		else button(text or "", act("open", View.id(w)), {
			icon = "open", variant = "quiet", key = "open:" .. View.id(w), title = "Open\nChoose a session for " .. w.name,
		})
end

local function start_button(w, text: string?)
	return button(text or "", act("start", View.id(w)), {
		icon = "play", variant = "quiet", key = "start:" .. View.id(w), title = "Start OMP\nFocus this workspace's agent, or open OMP in a new tab",
	})
end

-- Detailed: name, repositories, every agent. Compact: one line, and the chevron opens the rest in place. In the panel a
-- click opens the workspace's page; in the popup (`s.popup`) it goes to the workspace, and a name two roots share says its root.
function View.workspace_row(s, w, date: number?)
	local name, id = tostring(w.name), View.id(w)
	local active, cursor = s.active_ws == id, s.cursor == id
	local entry = Store.presence_for(s, w)
	local agent = entry and entry.agent
	local compact = s.list_style == "compact"
	local open = compact and s.peek == id
	local tip = name .. "\n" .. tostring(w.path) .. "\n"
		.. (if s.popup then "" elseif (tonumber(w.mountCount) or 0) > 0 then "Git status: " .. (workspace_status(s, w)) .. "\n" else "No repositories\n")
		.. presence_text(s, w)
		.. (if active then "\nThe focused pane is in this workspace" else "")
		.. (if not s.popup then "\nClick to inspect" elseif entry then "" else "\nClick to open")
	local about = repos_text(s, w)
	if w.description and w.description ~= "" then
		about ..= "  ·  " .. bounded((string.gsub(tostring(w.description), "%s+", " ")), MAX_DESC)
	end
	local title = { ui.span(name, "strong") }
	if s.twins and s.twins[lower(name)] then table.insert(title, ui.span("  " .. tostring(w.root_label), "muted")) end
	local state
	if compact and agent then
		state = ui.span((View.agent_status(agent) or "") .. (if agent.at then " " .. View.agent_age(agent.at) else ""), agent_tone(agent))
	elseif entry and not agent then
		state = ui.span(tab_count(entry.count), "muted")
	elseif date and not agent then
		state = ui.span(View.agent_age(date), "muted")
	end
	local lines = {}
	if not compact or open then
		table.insert(lines, sub(ui.span(about, "muted")))
		local agents = agent_rows(w, entry)
		if agents then table.insert(lines, agents) end
	end
	if open then
		local st = s.status[w.name]
		for _, m in st and type(st.data) == "table" and st.data.mounts or {} do
			local what, tone = mount_state(m)
			local branch = ((m.observed or {}).currentRevision or {}).branch
			table.insert(lines, with(ui.row({
				with(ui.text({ ui.span(tostring(m.path)), ui.span(tostring(branch or ""), "mono muted") }), { class = "cut" }),
				with(ui.text(ui.span(what, tone)), { class = "side" }),
			}), { class = "peek-repo", key = "peek-repo:" .. id .. ":" .. tostring(m.path) }))
		end
		if st and st.loading and not st.data then table.insert(lines, ui.progress(nil, "Reading mount status…")) end
		table.insert(lines, with(ui.row({ go_button(s, w, entry, if entry then "Go to" else "Open"), start_button(w, "Start OMP") }), { class = "peek" }))
	end
	return item({
		key = "ws:" .. id, title = title, state = state, lines = lines, tip = tip,
		open = act(if not s.popup then "ws" elseif entry then "presence" else "open", id),
		role = if cursor and active then "ws-cursor-active" elseif cursor then "ws-cursor" elseif active then "ws-active" else "ws",
		lead = if compact then dot(if agent then agent_tone(agent) elseif entry then "muted" else nil) else nil,
		tools = if compact then nil else { start_button(w), go_button(s, w, entry) },
		stay = if compact then { button("", act("ws.peek", id), {
			icon = if open then "chev-up" else "chev", variant = "quiet", key = "peek:" .. id,
			title = if open then "Close" elseif s.popup then "Show agents" else "Show agents and repositories",
		}) } else nil,
	})
end

-- A mirror: a click browses its real checked-out tree; Git and sync act on this mirror alone.
local function mirror_row(m)
	local name, path = tostring(m.name), tostring(m.path)
	if m.linked == false then
		return item({
			key = "mirror:" .. name, role = "mirror", title = ui.span(name, "strong"), state = ui.span("Unlinked", "error"),
			lines = { sub(ui.span("Repository data missing, dev cannot sync it", "muted")) }, open = act("mirror.browse", name),
			tip = path .. "\nIts repository under .dev/repos is gone. Files are untouched: copy what you need, move the folder aside, then dev mirror add <repository>."
				.. "\nClick to browse the files",
		})
	end
	local ahead, behind = tonumber(m.ahead) or 0, tonumber(m.behind) or 0
	local drift = {}
	if not m.isClean then table.insert(drift, "edited") end
	if ahead > 0 then table.insert(drift, ahead .. " ahead") end
	if behind > 0 then table.insert(drift, behind .. " behind") end
	local state = if #drift > 0 then table.concat(drift, ", ") else "Clean"
	state = string.upper(string.sub(state, 1, 1)) .. string.sub(state, 2)
	return item({
		key = "mirror:" .. name, role = "mirror", title = ui.span(name, "strong"),
		state = ui.span(state, if #drift > 0 then "warning" else "muted"),
		lines = { sub(ui.span(tostring(m.branch or "?"), "mono muted")) }, open = act("mirror.browse", name),
		tip = path .. "\nBranch " .. tostring(m.branch or "?") .. ", " .. lower(state) .. "\nClick to browse the files",
		tools = {
			button("", act("git", path), { icon = "git-branch", variant = "quiet", title = "Open Git for this mirror" }),
			button("", act("mirror.sync", name), { icon = "refresh", variant = "quiet", title = "Sync this mirror (keeps local edits)" }),
		},
	})
end

local function problem(s)
	local e = s.load_error
	local body = error_body(e)
	table.insert(body, ui.row({ button("Settings", "settings", { icon = "sliders", variant = "quiet" }) }))
	table.insert(body, ui.row({ button("Reload", "refresh", { variant = "primary" }) }))
	return with(card({ ui.span("dev is not answering", "strong") }, body, { icon = "warn", meta = { ui.span(e.code, "muted") } }), {
		key = "problem",
		tone = "error",
	})
end

local function worksets(s)
	local p = View.page(s, "worksets")
	local kids = {}
	if s.worksets_error then
		table.insert(kids, error_card("Could not read worksets", s.worksets_error, "worksets-error"))
		if s.worksets then table.insert(kids, hint("Showing the last successful list, not current observations.")) end
	end
	if s.worksets == nil then
		-- Not read yet, or the read failed: neither says the root has none.
		if not s.worksets_error then table.insert(kids, ui.progress(nil, "Reading worksets…")) end
		return kids
	elseif p.of == 0 then
		table.insert(kids, empty("grid", "No worksets yet", "A workset saves the repositories a kind of task needs, so the next workspace starts from it.",
			button("New workset", "workset.new", { icon = "plus" })))
		return kids
	elseif p.total == 0 then
		table.insert(kids, empty("search", "No matching worksets", "Clear the search to see all " .. tostring(p.of) .. "."))
		return kids
	end
	table.insert(kids, section(counted(p, "workset", "worksets")))
	table.insert(kids, list("workset-list", p.rows, nil, function(w)
		local name = tostring(w.name)
		local about = if w.description and w.description ~= "" then bounded((string.gsub(tostring(w.description), "%s+", " ")), MAX_DESC) else nil
		return item({
			key = "workset:" .. name, role = "workset", title = ui.span(name, "strong"),
			state = ui.span(plural(tonumber(w.memberCount) or 0, "repo or label", "repos or labels"), "muted"),
			lines = if about then { sub(ui.span(about, "muted")) } else nil,
			open = act("workset.edit", name), tip = name .. (if about then "\n" .. tostring(w.description) else "") .. "\nClick to edit",
			tools = { button("Create workspace", act("workset.create", name), { icon = "plus", variant = "quiet", title = "Start a workspace from " .. name }) },
		})
	end))
	local controls = pager("worksets", p)
	if controls then table.insert(kids, controls) end
	return kids
end

function View.sort_menu(s)
	local sort = s.workspace_sort
	local options = {}
	for _, key in Store.workspace_sort_order do
		table.insert(options, button(Store.workspace_sorts[key], act("ws.sort", key), { variant = "quiet", tick = key == sort, key = "sort-" .. key }))
	end
	table.insert(options, ui.node("sep", {}))
	local dated = sort == "recent" or sort == "created"
	table.insert(options, button("Group by moment", "ws.moments", {
		variant = "quiet", tick = s.workspace_moments ~= false, key = "sort-moments",
		title = "Split the list where nothing happened for a while",
		disabled = if dated then nil else "Applies to Recent activity and Date created",
	}))
	return ui.node("menu", { key = "ws-sort", role = role("ws-sort"), text = Store.workspace_sorts[sort], title = "Order of the list" }, options)
end

local function home(s)
	local kids = {}
	if s.load_error then
		table.insert(kids, problem(s))
		if #s.workspaces == 0 then return kids end
	end
	if s.workspaces_stale then table.insert(kids, hint("Showing the last successful workspace list. It is stale until a refresh succeeds.")) end
	if #s.workspaces == 0 then
		table.insert(kids, if s.loading then ui.progress(nil, "Reading workspaces…")
			else empty("layers", "No workspaces yet", "A workspace holds the repositories of one task, each on its own branch.",
				button("New workspace", "create", { icon = "plus", variant = "primary" })))
		return kids
	end
	local p = View.page(s, "home")
	table.insert(kids, section(counted(p, "workspace", "workspaces"), nil, View.sort_menu(s)))
	if p.total == 0 then
		table.insert(kids, empty("search", "No matching workspaces", "The filter looks at names, descriptions, branches and repositories."))
		return kids
	end
	table.insert(kids, list("ws-list", p.rows, p.headings, function(w) return View.workspace_row(s, w, p.date[w]) end))
	local pg = pager("home", p)
	if pg then table.insert(kids, pg) end
	return kids
end

local ACTION_TEXT = {
	create = { "create", "accent" },
	checkout = { "checkout", "accent" },
	fast_forward = { "fast-forward", "accent" },
	rebase = { "rebase", "warning" },
	up_to_date = { "up to date", "success" },
	skipped = { "skip", "warning" },
}

local REASON_TEXT = {
	dirty_worktree = "uncommitted changes",
	ahead_commits = "local commits not pushed",
	diverged_history = "diverged from remote",
	not_a_worktree = "folder is not a worktree",
	no_local_mirror = "no local mirror",
	readonly = "read-only mount",
	not_tracking_branch = "not tracking a branch",
}


-- A folder dev does not track: what it is and whether it holds work that exists nowhere else (`risk`).
local function folder_detail(f): (string, boolean)
	if not f.git then
		return "plain folder · not in ws.md", false
	end
	local r = f.repo
	if not r then
		return "git repository · not in ws.md", false
	end
	local parts = {}
	if not r.commits then
		table.insert(parts, "nothing committed")
	elseif not r.remote then
		table.insert(parts, "local only, no remote")
	elseif not r.upstream then
		table.insert(parts, (if r.branch then "branch " .. r.branch else "detached HEAD") .. " not pushed")
	elseif (r.ahead or 0) > 0 then
		table.insert(parts, plural(r.ahead, "commit", "commits") .. " not pushed")
	end
	if r.changes > 0 then
		table.insert(parts, plural(r.changes, "uncommitted change", "uncommitted changes"))
	end
	if #parts == 0 then
		return "git repository · nothing unpushed · not in ws.md", false
	end
	return "git repository · " .. table.concat(parts, " · "), true
end

local function plan_card(s)
	local p = s.plan
	local data = p.data or {}
	local rows = {}
	local dirty, diverged, changes = false, false, 0
	for _, m in (data.mounts or {}) do
		local a = ACTION_TEXT[m.action] or { tostring(m.action), "muted" }
		local spans = { ui.span(tostring(m.path), "strong") }
		if m.action == "skipped" and m.reason then
			table.insert(spans, ui.span("  " .. (REASON_TEXT[m.reason] or tostring(m.reason)), "muted"))
		end
		if m.reason == "dirty_worktree" then
			dirty = true
		elseif m.reason == "diverged_history" then
			diverged = true
		end
		if m.action ~= "up_to_date" and m.action ~= "skipped" then
			changes += 1
		end
		table.insert(rows, with(ui.row({ ui.text(spans), ui.badge(a[1], a[2]) }), { key = "plan:" .. tostring(m.path), role = role("plan-row") }))
	end
	local sum = data.summary or {}
	local skipped = tonumber(sum.skipped) or 0
	if #rows == 0 then
		table.insert(rows, ui.text("ws.md lists no repositories yet, so there is nothing to update."))
		local extra = s.folders[p.ws] or {}
		if #extra > 0 then
			table.insert(rows, hint("This workspace still holds folders ws.md does not list; dev leaves them alone:"))
			for _, f in extra do
				local detail, risk = folder_detail(f)
				local spans = { ui.span(f.name, "strong"), ui.span("  " .. detail, if risk then "warning" else "muted") }
				table.insert(rows, with(ui.text(spans), { key = "plan-folder:" .. f.name, role = role("plan-row") }))
			end
		end
	elseif changes == 0 then
		table.insert(rows, hint(if skipped > 0 then "Nothing would change: the skipped mounts need attention first." else "Everything already matches ws.md."))
	end
	local actions = {}
	if changes > 0 then
		table.insert(rows, ui.code(s.dev.describe("update", { ws = p.ws }), "sh"))
		table.insert(actions, button("Apply", "apply", { variant = "primary" }))
	elseif #(data.mounts or {}) == 0 then
		table.insert(actions, button("Add repo", act("add", p.ws), { variant = "primary", icon = "plus" }))
	end
	if dirty then
		table.insert(rows, hint("--autostash stashes uncommitted changes, fast-forwards, then applies them back; the stash stays as a backup."))
		table.insert(actions, button("Apply with --autostash", act("apply", "autostash")))
	end
	if diverged then
		table.insert(rows, hint("--rebase rebases diverged mounts onto the remote branch and aborts on conflict."))
		table.insert(actions, button("Apply with --rebase", act("apply", "rebase")))
	end
	table.insert(actions, button("Close", "plan.close", { variant = "quiet" }))
	table.insert(rows, ui.row(actions))
	return with(card({ ui.span("Update plan", "strong") }, rows, {
		icon = "download",
		meta = {
			ui.span(string.format("%d to change · %d up to date · %d skipped", changes, tonumber(sum.upToDate) or 0, skipped), "muted"),
		},
	}), { key = "plan" })
end


local function revision_text(desired): (string, string)
	local r = (desired or {}).revision or {}
	local mode = tostring(r.mode or "?")
	if mode == "track" then
		return "track", tostring(r.branch or "?")
	elseif r.tag then
		return mode, tostring(r.tag)
	elseif r.commit then
		return mode, short_sha(r.commit)
	end
	return mode, ""
end

-- A repository of the workspace: where it is and what it needs. Everything that changes it sits in its own menu.
local function mount_row(ws: string, m, stale: boolean?)
	local o = m.observed or {}
	local mode, target = revision_text(m.desired)
	local cur = o.currentRevision or {}
	local path = tostring(m.path)
	local where = tostring(cur.branch or "") .. (if cur.commitSha then (if cur.branch then " @ " else "") .. short_sha(cur.commitSha) else "")
	local facts = {}
	for _, f in { { o.aheadCount, "to push" }, { o.behindCount, "behind" }, { o.modifiedFiles, "modified" }, { o.untrackedFiles, "untracked" } } do
		if (tonumber(f[1]) or 0) > 0 then table.insert(facts, tostring(f[1]) .. " " .. f[2]) end
	end
	local what, tone = mount_state(m)
	local wants = if mode == "track" then (if target == cur.branch then nil else "follows " .. target)
		else "locked" .. (if target ~= "" then " to " .. target else "")
	local lines = { sub(ui.span(if where ~= "" then where else target, "mono muted"), wants) }
	for _, msg in m.messages or {} do table.insert(lines, hint(tostring(msg))) end
	local pair = ws .. "|" .. path
	local blocked = if stale then "Refresh the workspace status before changing this mount" else nil
	local menu = {}
	local here = o.exists and o.path
	if here then
		table.insert(menu, button("Open Git", act("git", o.path), { icon = "git-branch", variant = "quiet" }))
		table.insert(menu, button("Copy path", act("copy", o.path), { icon = "copy", variant = "quiet" }))
		table.insert(menu, ui.node("sep", {}))
	end
	if mode == "track" then
		table.insert(menu, button("Lock", act("lock", pair), { icon = "lock", variant = "quiet", title = "Freeze this mount at its current commit", disabled = blocked }))
	else
		table.insert(menu, button("Unlock", act("unlock", pair), { icon = "key", variant = "quiet", title = "Track a branch again", disabled = blocked }))
	end
	table.insert(menu, button("Track a branch…", act("track", pair), { icon = "git-branch", variant = "quiet", title = "dev ws track: check out and follow another branch", disabled = blocked }))
	table.insert(menu, button("Pin to a tag…", act("tag", pair), { icon = "tag", variant = "quiet", title = "dev ws tag: pin this mount to a tag", disabled = blocked }))
	table.insert(menu, ui.node("sep", {}))
	table.insert(menu, button("Remove…", act("remove", pair), { icon = "trash", variant = "danger", title = "Remove mount…", disabled = blocked }))
	return item({
		key = "mount:" .. path, role = "mount", title = ui.span(path, "strong"),
		state = ui.span((if stale then "Was " .. lower(what) else what), if stale then "muted" else tone), lines = lines,
		tip = path .. "\n" .. where .. (if #facts > 0 then "\n" .. table.concat(facts, ", ") else "")
			.. "\n" .. mode .. (if target ~= "" then " " .. target else ""),
		stay = { ui.node("menu", { key = "mount-menu:" .. path, icon = "more", title = "Repository actions" }, menu) },
	})
end

local function reason(e): string
	if type(e) == "table" then
		return Redaction.text(e.message or e.code or "unknown error")
	end
	return Redaction.text(e or "unknown error")
end

local function stamp(t: any): string?
	if type(t) == "number" then
		return os.date("%Y-%m-%d %H:%M", t)
	end
	return nil
end

-- The folder tree of `files` (`{ root, open, dirs }`): only folders a person opened are drawn, each read lazily by
-- the data layer. Folders toggle, files open.
local function file_tree(files)
	local dirs, openset = files.dirs or {}, files.open or {}
	local function level(dir: string): { any }
		local d = dirs[dir]
		if d == nil then
			return { ui.progress(nil, "Reading folder…") }
		end
		-- `d.entries` is only the page on screen (the sorted listing sliced by the data layer); `d.offset` is its start.
		local entries = d.entries or {}
		local out = {}
		if d.error then
			table.insert(out, hint("Could not read this folder: " .. reason(d.error)))
		end
		local total = math.max(tonumber(d.total) or 0, #entries)
		if total == 0 then
			if not d.error then table.insert(out, if d.loading then ui.progress(nil, "Reading folder…") else hint("Empty folder.")) end
			return out
		end
		local offset = math.max(tonumber(d.offset) or 0, 0)
		local pages = math.ceil(total / DIR_PAGE)
		local page = math.clamp(math.floor(offset / DIR_PAGE) + 1, 1, pages)
		local function dir_pager(where: string)
			if pages <= 1 then return end
			table.insert(out, with(ui.row({
				button("Previous", act("files.page", dir .. ":" .. tostring(page - 1)), { variant = "quiet", busy = d.loading, disabled = if page <= 1 then "This is the first page" else nil }),
				with(ui.text(ui.span(string.format("%d–%d of %d", offset + 1, offset + #entries, total), "muted")), { role = role("pager-count") }),
				button("Next", act("files.page", dir .. ":" .. tostring(page + 1)), { variant = "quiet", busy = d.loading, disabled = if page >= pages then "This is the last page" else nil }),
			}), { key = "pager:" .. where .. ":" .. dir, role = role("pager") }))
		end
		dir_pager("top")
		if d.loading then
			table.insert(out, ui.progress(nil, "Reading this folder…"))
		end
		for _, e in entries do
			local path = tostring(e.path)
			local when = stamp(e.modifiedAt)
			local note = if e.broken then "\nBroken link: its target is gone" elseif e.link then "\nSymbolic link" else ""
			local mark = if e.link then " ↗" else ""
			if e.directory then
				local opened = openset[path] == true
				table.insert(out, with(ui.row({
					ui.node("icon", { name = if opened then "chev" else "chev-r", small = true }),
					with(ui.text({ ui.span(tostring(e.name), "mono strong"), ui.span(mark, "muted") }), { role = role("file-name") }),
				}), {
					key = "dir:" .. path,
					role = role("dir"),
					title = path .. note .. (if when then "\nModified " .. when else ""),
					actions = { click = act("files.toggle", path) },
				}))
				if opened then
					table.insert(out, with(ui.col(level(path)), { key = "kids:" .. path, role = role("tree-kids") }))
				end
			else
				local props = {
					key = "file:" .. path,
					role = role("file"),
					title = path .. note .. (if when then "\nModified " .. when else "") .. (if e.broken then "" else "\nClick to open in the editor"),
				}
				if not e.broken then props.actions = { click = act("files.open", path) } end
				table.insert(out, with(ui.row({
					ui.node("icon", { name = "file", small = true }),
					with(ui.text({ ui.span(tostring(e.name), if e.broken then "mono muted" else "mono"), ui.span(if e.broken then " (broken link)" else mark, "muted") }), { role = role("file-name") }),
				}), props))
			end
		end
		dir_pager("bottom")
		return out
	end
	return with(ui.col(level(files.root)), { key = "tree", role = role("tree") })
end

-- Repository commit timestamps are useful context; workspace creation and ws.md metadata are not an activity feed.
local function activity_section(files)
	local rows = {}
	for i, commit in (files and files.activity) or {} do
		if commit.kind == "commit" then
			local path = tostring(commit.path)
			local when = if type(commit.modifiedAt) == "number" then View.agent_age(commit.modifiedAt) else nil
			table.insert(rows, with(ui.row({
				with(ui.text(ui.span(tostring(commit.name))), { class = "cut" }),
				with(ui.text(ui.span(when or "time unknown", "muted")), { class = "side" }),
			}), { key = "commit:" .. i .. ":" .. path, role = role("plan-row"), title = path .. "\n" .. (stamp(commit.modifiedAt) or "time unknown") }))
		end
	end
	if #rows == 0 then return nil end
	return { section("Last commits"), with(ui.col(rows), { key = "repository-activity" }) }
end

-- ws.md's body as Markdown, without the YAML front matter (its description and mounts are shown elsewhere).
local function strip_frontmatter(text: string): string
	local t = string.gsub(text, "^\239\187\191", "")
	local rest = string.match(t, "^%-%-%-[ \t]*\r?\n(.*)$")
	if rest then
		local after = string.match(rest, "^%-%-%-[ \t]*\r?\n(.*)$")
		if after then return after end
		if string.match(rest, "^%-%-%-[ \t]*$") then return "" end
		after = string.match(rest, "^.-\r?\n%-%-%-[ \t]*\r?\n(.*)$")
		if after then return after end
		if string.match(rest, "^.-\r?\n%-%-%-[ \t]*$") then return "" end
	end
	return t
end

-- A folder by the end of its path, which is the part that tells it apart; the tooltip and the copy carry all of it.
local function folder_row(path: string)
	local tail = string.match(string.gsub(path, "\\", "/"), "([^/]+/[^/]+/[^/]+)/?$")
	return with(ui.row({
		with(ui.text(ui.span(if tail then "…/" .. tail else path, "mono")), { class = "cut" }),
		button("", act("copy", path), { icon = "copy", variant = "quiet", title = "Copy path" }),
	}), { role = role("folder-path"), title = path })
end

local WS_TABS = { { "overview", "Overview" }, { "repositories", "Repositories" }, { "files", "Files" } }

local function workspace_tab(s, name: string): string
	local tab = (s.workspace_tabs or {})[name]
	for _, t in WS_TABS do
		if t[1] == tab then return tab end
	end
	return "overview"
end

local function workspace_menu(s)
	local w = Store.workspace(s, s.selected)
	if not w then return nil end
	return ui.node("menu", { key = "ws-menu", icon = "more", title = "Workspace options and preferences" }, {
		button("Edit ws.md", act("manifest", w.name), { variant = "quiet", icon = "pencil" }),
		button("Edit description", act("describe", w.name), { variant = "quiet", icon = "note" }),
		button("Copy path", act("copy", tostring(w.path)), { variant = "quiet", icon = "copy", title = "Copy workspace path" }),
		ui.node("sep", {}),
		button("Settings", "settings", { variant = "quiet", icon = "sliders" }),
	})
end

-- The action bar and tab strip of the selected workspace; the render keeps them outside the scrolling body.
local function workspace_chrome(s): { any }
	local w = Store.workspace(s, s.selected)
	if not w then return {} end
	local entry = Store.presence_for(s, w)
	local active = workspace_tab(s, w.name)
	local tabs = {}
	for _, t in WS_TABS do
		table.insert(tabs, button(t[2], act("ws.tab", t[1]), {
			variant = "tab", on = active == t[1], key = "tab-" .. t[1],
			count = if t[1] == "repositories" and (tonumber(w.mountCount) or 0) > 0 then tonumber(w.mountCount) else nil,
		}))
	end
	local actions = {}
	if entry then
		table.insert(actions, button("Go to", act("presence", w.name), { variant = "primary", icon = "open", title = presence_text(s, w), size = "md" }))
	end
	table.insert(actions, button(if entry then "Open again" else "Open", act("open", w.name), {
		variant = if entry then "default" else "primary", icon = if entry then "plus" else "open", title = "Choose a Tern session or start a new one", size = "md",
	}))
	table.insert(actions, button("Start OMP", act("start", w.name), { icon = "play", title = "Focus this workspace's agent, or open OMP in a new tab", size = "md" }))
	return {
		with(ui.row(actions), { role = role("workspace-actions"), key = "workspace-actions" }),
		with(ui.row(tabs), { role = role("workspace-tabs"), key = "workspace-tabs" }),
	}
end

-- Full Markdown context is the last section of Overview, never mixed with repository or file navigation.
local function notes_section(files, leaves)
	local manifest = files and files.manifest
	if manifest == nil then
		return { section("Notes"), ui.progress(nil, "Reading ws.md…") }
	end
	if manifest.error then
		return { section("Notes"), hint("ws.md could not be read: " .. reason(manifest.error)) }
	end
	local when = stamp(manifest.modifiedAt)
	local out = { section("Notes", nil, if when then with(ui.text(ui.span("ws.md, " .. when, "muted")), { class = "side" }) else nil) }
	local body = string.gsub(strip_frontmatter(tostring(manifest.text or "")), "^%s+", "")
	body = string.gsub(body, "%s+$", "")
	if body == "" then
		table.insert(out, hint("ws.md has no notes beyond its repository list."))
	else
		-- Tern draws the document itself; panel.luau embeds the leaf named `notes`.
		leaves.notes = { kind = "markdown", text = Redaction.text(body) }
		table.insert(out, with(ui.node("md", { token = "notes" }), { key = "notes", role = role("notes") }))
	end
	return out
end

local function workspace(s, leaves)
	local w = Store.workspace(s, s.selected)
	if not w then
		return { hint("This workspace is gone. Go back and reload.") }
	end
	local files = (s.files or {})[w.name]
	local mounts = tonumber(w.mountCount) or 0
	local tab = workspace_tab(s, w.name)
	local st = s.status[w.name]
	local stale = st ~= nil and (st.stale or st.loading or st.error ~= nil) or s.workspaces_stale
	local checked = s.checked[w.name]
	local kids = {}
	-- The result of Update… is shown on every tab so it is never lost behind another one.
	if s.plan and s.plan.ws == w.name then
		table.insert(kids, plan_card(s))
	end

	if tab == "files" then
		if files and files.root then
			table.insert(kids, file_tree(files))
		else
			table.insert(kids, ui.progress(nil, "Reading files…"))
		end
		return kids
	end

	if tab == "repositories" then
		local none = if mounts == 0 then "ws.md lists no repositories" else nil
		local can_remove = not none and st and not stale and type(st.data) == "table" and #(st.data.mounts or {}) > 0
		local menu = {
			button("Check remotes", act("check", w.name), { icon = "cloud", variant = "quiet", title = "Fetch the remotes and compare revisions", disabled = none }),
		}
		if can_remove then
			table.insert(menu, ui.node("sep", {}))
			table.insert(menu, button("Remove all…", act("remove.all", w.name), { icon = "trash", variant = "danger", title = "Remove every mount, one at a time; stops at the first refusal" }))
		end
		table.insert(kids, with(ui.row({
			with(ui.text(ui.span(if checked then "Checked at " .. os.date("%H:%M", checked) else "Not checked yet", "muted")), { class = "cut" }),
			with(ui.row({
				button("Add", act("add", w.name), { icon = "plus", variant = "quiet", title = "Add a repository" }),
				button("Update…", act("update", w.name), { icon = "download", variant = "quiet", title = "Review the update plan before applying", disabled = none }),
				ui.node("menu", { key = "repositories-menu", icon = "more", title = "More for all repositories" }, menu),
			}), { role = role("tools") }),
		}), { role = role("section"), key = "repository-actions" }))
		if none then
			table.insert(kids, empty("branch", "No repositories yet", "Add one to start working. dev checks it out on the branch you choose.",
				button("Add repository", act("add", w.name), { icon = "plus", variant = "primary" })))
		else
			if st and st.error then table.insert(kids, error_card("Status unavailable", st.error, "status-error")) end
			if st and st.data then
				if stale then
					table.insert(kids, hint("Showing stale mount observations" .. (if checked then " from " .. os.date("%H:%M:%S", checked) else "") .. ". Refresh status before changing mounts."))
				end
				if st.loading then table.insert(kids, ui.progress(nil, "Refreshing mount status…")) end
				table.insert(kids, list("mounts", st.data.mounts or {}, nil, function(m) return mount_row(w.name, m, stale) end))
			elseif not st or st.loading then
				table.insert(kids, ui.progress(nil, "Reading mount status…"))
			end
		end
		local extra = s.folders[w.name] or {}
		if #extra > 0 then
			table.insert(kids, section("Other folders", #extra))
			table.insert(kids, list("folders", extra, nil, function(f)
				local detail, risk = folder_detail(f)
				-- A remote URL may carry credentials (https://user:token@host/...); show it without them.
				local remote = f.repo and f.repo.remote and string.gsub(f.repo.remote, "^(%a[%w+.-]*://)[^/@]*@", "%1")
				return item({
					key = "folder:" .. f.name, role = "folder", title = ui.span(f.name, "strong"),
					lines = { with(ui.text(ui.span(detail, if risk then "warning" else "muted")), { class = "wrap" }) },
					tip = f.path .. (if remote then "\nremote: " .. remote else ""),
					tools = { button("", act("copy", f.path), { icon = "copy", variant = "quiet", title = "Copy path" }) },
				})
			end))
			table.insert(kids, hint("dev does not track these: update, status and remove leave them alone."))
		end
		return kids
	end

	-- Overview: what it is for, who works in it, its facts, its last commits, then the full rendered notes.
	if w.description and w.description ~= "" then
		table.insert(kids, with(ui.text(bounded(w.description, 400)), { role = role("lede") }))
	end
	local agents = agent_rows(w, Store.presence_for(s, w))
	if agents then
		table.insert(kids, section("Agents"))
		table.insert(kids, with(agents, { class = "agents flat" }))
	end
	local observed = st and type(st.data) == "table" and st.data.mounts or {}
	table.insert(kids, section("Repositories", nil, if checked then with(ui.text(ui.span("Checked at " .. os.date("%H:%M", checked), "muted")), { class = "side" }) else nil))
	if st and st.error then
		table.insert(kids, error_card("Status unavailable", st.error, "status-error"))
	end
	if #observed > 0 then
		table.insert(kids, list("overview-mounts", observed, nil, function(m)
			local what, tone = mount_state(m)
			local cur = (m.observed or {}).currentRevision or {}
			local _, target = revision_text(m.desired)
			return item({
				key = "overview-mount:" .. tostring(m.path), role = "overview-mount", title = ui.span(tostring(m.path), "strong"),
				state = ui.span(if stale then "Was " .. lower(what) else what, if stale then "muted" else tone),
				lines = { sub(ui.span(tostring(cur.branch or target), "mono muted")) },
				tip = "Show the repositories of this workspace", open = act("ws.tab", "repositories"),
			})
		end))
	elseif mounts > 0 and (not st or st.loading) then
		table.insert(kids, ui.progress(nil, "Reading mount status…"))
	else
		table.insert(kids, hint(repos_text(s, w)))
	end
	table.insert(kids, section("Folder"))
	table.insert(kids, folder_row(tostring(w.path)))
	local activity = activity_section(files)
	if activity then
		for _, n in activity do table.insert(kids, n) end
	end
	for _, n in notes_section(files, leaves) do table.insert(kids, n) end
	return kids
end


-- The mirror whose checked-out tree `s.browse` shows.
local function browsed_mirror(s)
	local b = s.browse
	for _, m in s.mirrors do
		if b and b.name and m.name == b.name then return m end
	end
	for _, m in s.mirrors do
		if b and b.root and Store.norm(m.path) == Store.norm(b.root) then return m end
	end
	for _, m in s.mirrors do
		if m.name == s.selected then return m end
	end
	return nil
end

local function mirror_detail(s)
	local b = s.browse
	local m = browsed_mirror(s)
	if not b and not m then
		return { hint("This mirror is gone. Go back and reload.") }
	end
	local kids = {}
	local path = tostring((b and b.root) or (m and m.path) or "")
	if m then
		local ahead, behind = tonumber(m.ahead) or 0, tonumber(m.behind) or 0
		local status = if m.linked == false then "Unlinked" elseif m.isClean then "Clean" else "Edited"
		local tone = if m.linked == false then "error" elseif m.isClean then "success" else "warning"
		local owner = mirror_owner(m)
		local facts_rows = {}
		if owner then table.insert(facts_rows, { ui.span("Owner", "muted"), ui.span(owner) }) end
		table.insert(facts_rows, { ui.span("Branch", "muted"), ui.span(tostring(m.branch or "?"), "mono") })
		table.insert(facts_rows, { ui.span("Status", "muted"), {
			ui.span(status, tone), ui.span(if ahead > 0 or behind > 0 then "  " .. ahead .. " ahead, " .. behind .. " behind" else "", "muted"),
		} })
		table.insert(kids, ui.kv(facts_rows))
		local tools = {}
		if m.linked ~= false then
			table.insert(tools, button("Sync", act("mirror.sync", tostring(m.name)), { icon = "refresh", title = "Sync this mirror (keeps local edits)", size = "md" }))
			table.insert(tools, button("Open Git", act("git", tostring(m.path)), { icon = "git-branch", title = "Open Git for this mirror", size = "md" }))
		end
		if #tools > 0 then table.insert(kids, with(ui.row(tools), { key = "mirror-actions", role = role("actions") })) end
	end
	table.insert(kids, section("Folder"))
	table.insert(kids, folder_row(path))
	table.insert(kids, section("Files"))
	if b and b.root then
		table.insert(kids, file_tree(b))
	else
		table.insert(kids, ui.progress(nil, "Reading files…"))
	end
	local activity = activity_section(b)
	if activity then
		for _, n in activity do table.insert(kids, n) end
	end
	return kids
end

local function mirrors(s)
	local p = View.page(s, "mirrors")
	local kids = {}
	if s.mirrors_error then table.insert(kids, error_card("Could not refresh mirrors", s.mirrors_error, "mirrors-error"))
	elseif s.load_error then table.insert(kids, problem(s)) end
	if #s.mirrors == 0 and #kids > 0 then return kids end
	if s.mirrors_stale and #s.mirrors > 0 then table.insert(kids, hint("Showing the last successful mirror list, not current observations.")) end
	if #s.mirrors == 0 then
		table.insert(kids, if s.loading then ui.progress(nil, "Reading mirrors…")
			else empty("database", "No mirrors in this root", "A mirror is a read copy of a repository that new workspaces start from.",
				button("Add a mirror", "mirror.add", { icon = "plus", variant = "primary" })))
		return kids
	end
	table.insert(kids, section(counted(p, "mirror", "mirrors"), nil, with(ui.row({
		button("", "search", { icon = "code", variant = "quiet", title = "Search the mirrors' code (dev qmd search)" }),
		button("Sync all", act("mirror.sync", ""), { icon = "refresh", variant = "quiet", title = "Sync every mirror (keeps local edits)" }),
	}), { role = role("tools") })))
	if #p.rows == 0 then
		table.insert(kids, empty("search", "No matching mirrors", "The filter looks at names, owners, projects, branches and paths."))
		return kids
	end
	table.insert(kids, list("mirror-all", p.rows, p.headings, mirror_row))
	local pg = pager("mirrors", p)
	if pg then table.insert(kids, pg) end
	return kids
end

-- What narrows the loaded pull requests beyond Mine and All, as chips that open the filters; nil when nothing does.
local function pr_chips(query)
	local chips = {}
	for _, f in {
		{ "", if query.status ~= "open" then query.status else nil }, { "Repository ", query.repo }, { "Provider ", query.provider },
		{ "Project ", query.project }, { "Workspace ", query.ws }, { "Label ", query.label },
	} do
		if f[2] ~= nil and f[2] ~= "" then
			local text = f[1] .. tostring(f[2])
			table.insert(chips, with(ui.badge(string.upper(string.sub(text, 1, 1)) .. string.sub(text, 2), "accent"), {
				actions = { click = "prs.filters" }, title = "Change the filters",
			}))
		end
	end
	if #chips == 0 then return nil end
	table.insert(chips, button("Clear", "prs.filters.reset", { variant = "quiet", title = "Back to your open pull requests" }))
	return with(ui.row(chips), { role = role("chips"), key = "pr-chips" })
end

-- Source and target are separate nodes so each one is shortened to the panel width on its own (panel.css).
local function pr_branches(source: string, target: string)
	return with(ui.row({
		with(ui.text(ui.span(source, "mono")), { role = role("pr-branch") }),
		with(ui.text(ui.span("→", "muted")), { role = role("pr-arrow") }),
		with(ui.text(ui.span(target, "mono")), { role = role("pr-branch") }),
	}), { role = role("pr-branches"), key = "branches", title = source .. " → " .. target })
end

local function pr_row(pr, index: number)
	local source, target = tostring(pr.sourceBranch or "?"), tostring(pr.targetBranch or "?")
	local id = "#" .. tostring(pr.id or "?")
	local where = id .. "  " .. tostring(pr.repository or "?")
	if type(pr.author) == "string" and pr.author ~= "" then where ..= ", " .. pr.author end
	local tip = { id .. " " .. tostring(pr.title or ""), source .. " → " .. target }
	for _, field in { { "Created", pr.createdAt }, { "Updated", pr.updatedAt } } do
		local relative = age(field[2])
		if relative then table.insert(tip, field[1] .. " " .. relative .. " ago: " .. field[2]) end
	end
	local updated = age(pr.updatedAt)
	local url = if type(pr.url) == "string" then pr.url else nil
	if url then table.insert(tip, "Click for details") end
	return item({
		key = "pr:" .. tostring(pr.tenant or pr.organization or "") .. ":" .. tostring(pr.provider or "") .. ":" .. tostring(pr.project or "") .. ":" .. tostring(pr.repository or "") .. ":" .. tostring(pr.id or index),
		role = "pr", title = ui.span(bounded(pr.title, 200), "strong"), state = if pr.isDraft then ui.span("Draft", "muted") else nil,
		lines = {
			sub(ui.span(where, "muted"), if updated then "Updated " .. updated else "Updated not reported"),
			pr_branches(source, target),
		},
		tip = table.concat(tip, "\n"), open = if url then act("pr", url) else nil,
		tools = if url then {
			button("", act("pr.checkout", url), { icon = "branch", variant = "quiet", title = "Check out as workspace" }),
			button("", act("url", url), { icon = "open", variant = "quiet", title = "Open in the browser" }),
		} else nil,
	})
end

local function prs(s)
	local p = View.page(s, "prs")
	local query = s.pr_query or {}
	local busy = if s.busy.pull_requests ~= nil then "Pull requests are loading" else nil
	local all = query.scope == "all"
	local count = if not s.prs then nil elseif p.total ~= p.of then string.format("%d of %d", p.total, p.of) else p.of
	local kids = {
		with(ui.row({
			with(ui.row({
				button("Mine", "prs.scope=mine", { variant = "seg", on = not all, count = if all then nil else count, title = "Pull requests associated with me", disabled = busy }),
				button("All", "prs.scope=all", { variant = "seg", on = all, count = if all then count else nil, title = "Every pull request dev knows", disabled = busy }),
			}), { class = "segments" }),
			with(ui.row({
				button("", "prs.filters", { icon = "filter", variant = "quiet", title = "Filters", disabled = busy }),
				button("Fetch live", "prs.live", {
					icon = "cloud", variant = "quiet", disabled = busy,
					title = "This list is what dev cached. Fetch pull requests from the providers now (network)",
				}),
			}), { role = role("tools") }),
		}), { role = role("section"), key = "pr-controls" }),
	}
	local chips = pr_chips({
		status = query.status or "open", repo = query.repo, provider = query.provider, project = query.project, ws = query.ws, label = query.label,
	})
	if chips then table.insert(kids, chips) end
	if s.prs_error then
		table.insert(kids, error_card("Could not read pull requests", s.prs_error, "prs-error"))
		if s.prs then table.insert(kids, hint("Showing the last successful pull request list, not current observations.")) end
	end
	if s.prs_warning then
		table.insert(kids, error_card("Incomplete pull request list", s.prs_warning, "prs-warning"))
		table.insert(kids, hint("Showing pull requests from the providers that responded."))
	end
	if not s.prs then
		if not s.prs_error and not s.busy.pull_requests then table.insert(kids, ui.progress(nil, "Reading the cache…")) end
		return kids
	end
	if #s.prs == 0 then
		table.insert(kids, empty("merge", "No pull requests", if chips then "Nothing in dev's cache matches these filters."
			else "Nothing in dev's cache. Fetch live asks the providers."))
		return kids
	end
	if #p.rows == 0 then
		table.insert(kids, empty("search", "No matching pull requests", "The filter only looks at the " .. tostring(p.of) .. " loaded here."))
		return kids
	end
	local index = 0
	table.insert(kids, list("pr-list", p.rows, nil, function(pr)
		index += 1
		return pr_row(pr, index)
	end))
	local pg = pager("prs", p)
	if pg then table.insert(kids, pg) end
	return kids
end

local function roots(s)
	local kids = { hint("Only this plugin reads another root: it does not run dev use. Picking the default root goes back to following dev.") }
	if s.roots_error then
		table.insert(kids, hint("dev roots failed: " .. tostring(s.roots_error.message)))
	end
	local active = Store.root_entry(s, s.active_root)
	table.insert(kids, list("root-list", s.roots, nil, function(r)
		local here = r == active
		return item({
			key = "root:" .. tostring(r.path), role = if here then "ws-active" else "ws", title = ui.span(tostring(r.alias), "strong"),
			state = { ui.span(if here then "In use" else "", "accent"), ui.span(if r.isDefault then (if here then ", default" else "Default") else "", "muted") },
			lines = { sub(ui.span(tostring(r.path), "mono muted")) }, open = act("root", tostring(r.path)),
			tip = tostring(r.path) .. "\n" .. (if here then "This panel reads this root" else "Click to read this root instead"),
		})
	end))
	return kids
end

-- HTML from Azure DevOps fields as plain text.
local function plain(text: any): string
	local t = tostring(text or "")
	t = string.gsub(t, "<[Bb][Rr]%s*/?>", "\n")
	t = string.gsub(t, "</?[Pp]>", "\n")
	t = string.gsub(t, "<[^>]+>", "")
	t = string.gsub(t, "&nbsp;", " ")
	t = string.gsub(t, "&lt;", "<")
	t = string.gsub(t, "&gt;", ">")
	t = string.gsub(t, "&quot;", '"')
	t = string.gsub(t, "&amp;", "&")
	t = string.gsub(t, "\n%s*\n+", "\n\n")
	return (string.gsub(t, "^%s*(.-)%s*$", "%1"))
end

-- `fields`: { { label, value } } with nil or empty values left out.
local function facts(fields)
	local items = {}
	for _, f in fields do
		local v = f[2]
		if v ~= nil and v ~= "" and v ~= tern.json.null then
			table.insert(items, { ui.span(f[1], "muted"), ui.span(tostring(v)) })
		end
	end
	return ui.kv(items)
end

-- A detail record (`s.pr` / `s.wi`) still loading or failed; nil when its data is there.
local function pending(entry, what: string)
	if not entry or entry.loading then
		return { ui.progress(nil, "Reading the " .. what .. "…") }
	end
	if entry.error then
		local e = entry.error
		return {
			with(card({ ui.span("Could not read the " .. what, "strong") }, { ui.text(tostring(e.message)), hint(tostring(e.nextStep or "")) }, {
				icon = "warn",
				meta = { ui.span(tostring(e.code), "muted") },
			}), { key = "detail-error", tone = "error" }),
		}
	end
	return nil
end

-- dev answers one object; tolerate a one-item list.
local function record(data)
	if type(data) == "table" and data[1] ~= nil and data.id == nil then
		return data[1]
	end
	return data or {}
end

-- The head of a pull request or a work item: its number, its title and what state it is in.
local function record_head(number: string, title: string, state: string?, tone: string?)
	local line = { ui.text(ui.span(number, "muted")) }
	if state and state ~= "" then
		table.insert(line, ui.badge(string.upper(string.sub(state, 1, 1)) .. string.sub(state, 2), tone or "muted"))
	end
	return with(ui.col({ with(ui.text(ui.span(title)), { role = role("record-title") }), ui.row(line) }), { role = role("record"), key = "record" })
end

local function description(text: string): { any }
	if text == "" then return {} end
	return { section("Description"), with(ui.text(bounded(text, 2000)), { role = role("prose") }) }
end

local function pr_detail(s)
	local waiting = pending(s.pr, "pull request")
	if waiting then
		return waiting
	end
	local p = record(s.pr.data)
	local detail_facts = {
		{ "Repository", p.repository },
		{ "Project", p.project },
		{ "Author", p.author },
	}
	for _, field in pr_date_facts(p) do table.insert(detail_facts, field) end
	local status = if p.isDraft then "Draft" elseif type(p.status) == "string" then p.status else nil
	local kids = {
		record_head("#" .. tostring(p.id or "?"), tostring(p.title or s.pr.key), status, if p.isDraft then "muted" elseif lower(status) == "open" or lower(status) == "active" then "success" else "accent"),
		pr_branches(tostring(p.sourceBranch or "?"), tostring(p.targetBranch or "?")),
	}
	if type(p.url) == "string" then
		table.insert(kids, with(ui.row({
			button("Check out", act("pr.checkout", p.url), { icon = "branch", variant = "primary", title = "Check out as workspace", size = "md" }),
			button("Open in browser", act("url", p.url), { icon = "open", size = "md" }),
			button("", act("copy", p.url), { icon = "copy", variant = "quiet", title = "Copy URL", size = "md" }),
		}), { key = "pr-actions", role = role("actions") }))
	end
	table.insert(kids, facts(detail_facts))
	for _, n in description(plain(p.description)) do table.insert(kids, n) end
	return kids
end

-- Only work in progress is coloured; the state names are the ones Azure DevOps processes ship with.
local WI_AT_WORK = { active = true, committed = true, doing = true, ["in progress"] = true, ["in review"] = true }
local function wi_tone(state: any): string
	return if WI_AT_WORK[lower(state)] then "accent" else "muted"
end

local function wis(s)
	local p = View.page(s, "wis")
	local live = button("Fetch live", "wis.live", {
		icon = "cloud", variant = "quiet", title = "This list is what dev cached. Fetch work items from the provider now (dev wi list, network)",
	})
	if not s.wis then
		return if s.busy.work_items then {} else { ui.progress(nil, "Reading the cache…") }
	end
	local kids = { section(counted(p, "work item", "work items"), nil, live) }
	if #s.wis == 0 then
		table.insert(kids, empty("list-checks", "No work items", "Nothing in dev's cache. Fetch live asks the provider."))
		return kids
	end
	if #p.rows == 0 then
		table.insert(kids, empty("search", "No matching work items", "The filter only looks at the " .. tostring(p.of) .. " loaded here."))
		return kids
	end
	local index = 0
	table.insert(kids, list("wi-list", p.rows, nil, function(w)
		index += 1
		local function known(v) return if v ~= nil and v ~= "" and v ~= tern.json.null then tostring(v) else nil end
		local ref = Store.work_item_action_value(w)
		local title, state, person = tostring(w.title or ""), known(w.state), known(w.assignedTo)
		local id = "#" .. tostring(w.id or "?")
		return item({
			key = "wi:" .. tostring(w.tenant or "") .. ":" .. tostring(w.project or "") .. ":" .. tostring(w.id or index), role = "wi",
			title = ui.span(bounded(title, 200), "strong"), state = if state then ui.span(state, wi_tone(state)) else nil,
			lines = { sub(ui.span(id .. (if known(w.type) then "  " .. tostring(w.type) else ""), "muted"), person) },
			open = if ref then act("wi", ref) else nil,
			tip = id .. " " .. title .. "\n" .. (if ref then "Click for details" else "No details: this cached record lacks its tenant or project; fetch live to refresh it"),
			tools = if type(w.url) == "string" then { button("", act("url", w.url), { icon = "open", variant = "quiet", title = "Open in the browser" }) } else nil,
		})
	end))
	local pg = pager("wis", p)
	if pg then table.insert(kids, pg) end
	return kids
end

local function wi_detail(s)
	local waiting = pending(s.wi, "work item")
	if waiting then
		return waiting
	end
	local w = record(s.wi.data)
	local kids = { record_head("#" .. tostring(w.id or "?") .. (if type(w.type) == "string" then "  " .. w.type else ""), tostring(w.title or ("#" .. s.wi.key)), if type(w.state) == "string" then w.state else nil, wi_tone(w.state)) }
	if type(w.url) == "string" then
		table.insert(kids, with(ui.row({
			button("Open in browser", act("url", w.url), { icon = "open", variant = "primary", size = "md" }),
			button("Copy URL", act("copy", w.url), { icon = "copy", size = "md" }),
		}), { key = "wi-actions", role = role("actions") }))
	end
	table.insert(kids, facts({
		{ "Assigned to", w.assignedTo },
		{ "Author", w.author },
		{ "Project", w.project },
		{ "Area", w.areaPath },
		{ "Iteration", w.iterationPath },
	}))
	for _, n in description(plain(w.description)) do table.insert(kids, n) end
	return kids
end

-- qmd's snippet without its `@@ … @@` hunk line, on one line.
local function snippet(text: any): string
	local t = tostring(text or "")
	t = string.gsub(t, "^@@[^\n]*\n", "")
	return (string.gsub(t, "%s+", " "))
end

local function search(s, _opts)
	local q = s.search
	if not q then
		return { empty("search", "Search the code in your mirrors", "Type a query and press Enter. qmd looks in every indexed mirror.") }
	end
	if q.loading then
		return { ui.progress(nil, "Searching for " .. q.query .. "…") }
	end
	if q.error then
		return { error_card("Search failed", q.error, "search-error") }
	end
	if #q.results == 0 then
		return { empty("search", "Nothing matches", "No result for " .. q.query .. ". Run qmd update after mirrors change.") }
	end
	local index, stale = 0, false
	local rows = list("hit-list", q.results, nil, function(h)
		index += 1
		local file = tostring(h.file or "?")
		local on_disk = not string.match(file, "^%a+://")
		stale = stale or not on_disk
		local where = (string.match(file, "[^/\\]+$") or file) .. ":" .. tostring(h.line or 1)
		return item({
			key = "hit:" .. tostring(h.docid or index) .. ":" .. tostring(index), role = "hit",
			title = ui.span(bounded(h.title or where, 200), "strong"),
			lines = {
				sub(ui.span(where, "mono muted")),
				with(ui.text(ui.span(bounded(snippet(h.snippet), 240), "muted")), { class = "clamp" }),
			},
			tip = file .. (if on_disk then "\nClick to open at line " .. tostring(h.line or 1) else "\nNot on disk since the last index; click copies it"),
			open = act("hit", tostring(index)),
		})
	end)
	local kids = { section(plural(#q.results, "result", "results")), rows }
	if stale then
		table.insert(kids, hint("qmd:// results are not where the index saw them; run qmd update to open them."))
	end
	return kids
end

-- An asked value in the block: the field the host made (`opts.ask`), what it is for, and its buttons.
local function ask_card(s, field)
	local q = Store.question(s.ask.kind, s.ask.mount)
	if not q then
		return nil
	end
	local verb = string.upper(string.sub(q.action, 1, 1)) .. string.sub(q.action, 2)
	return with(ui.col({
		ui.text(ui.span(q.text, "strong")),
		field,
		ui.row({
			button(verb, "ask.submit", { variant = "primary", icon = q.icon, size = "md", title = "Enter" }),
			button("Cancel", "ask.cancel", { variant = "quiet", size = "md", title = "Escape" }),
		}),
	}), { key = "ask", role = role("form") })
end

-- `opts.filter`: the native collection input (home, mirrors, prs, wis), a direct child of the root; `opts.query`:
-- the mirror search field; `opts.ask`: the field of `s.ask`. The header, filter and alerts stay fixed; only
-- `devcli.body` scrolls. New, Add and Settings are not rendered here: the host layers them as overlays.
function View.render(s, opts): any
	opts = opts or {}
	local screen = s.screen
	local title = if screen == "ws" then tostring(s.selected or "?") elseif screen == "mirror" then (browsed_mirror(s) or {}).name or "Mirror" else DETAIL_TITLE[screen]
	if screen == "mirror" and not (browsed_mirror(s) or {}).name and s.browse and s.browse.root then
		title = (s.browse and s.browse.name) or string.match(tostring(s.browse.root), "[^/\\]+$") or "Mirror"
	end
	local kids = { if title then crumb(s, tostring(title), if screen == "ws" then workspace_menu(s) else nil) else header(s) }
	if COLLECTION[screen] and opts.filter then
		table.insert(kids, opts.filter)
	elseif screen == "search" and opts.query then
		table.insert(kids, opts.query)
	end
	if screen == "ws" then
		for _, n in workspace_chrome(s) do
			table.insert(kids, n)
		end
	end
	local alerts = banners(s)
	if #alerts > 0 then
		table.insert(kids, with(ui.col(alerts), { role = role("alerts"), key = "alerts" }))
	end
	-- The asked value's field stays a direct child of the root: main.root.ask.f_ask.
	if s.ask and opts.ask then
		local node = ask_card(s, opts.ask)
		if node then
			table.insert(kids, node)
		end
	end
	local body
	if screen == "ws" then
		body = workspace(s, opts.leaves or {})
	elseif screen == "mirror" then
		body = mirror_detail(s)
	elseif screen == "worksets" then
		body = worksets(s)
	elseif screen == "mirrors" then
		body = mirrors(s)
	elseif screen == "prs" then
		body = prs(s)
	elseif screen == "pr" then
		body = pr_detail(s)
	elseif screen == "wis" then
		body = wis(s)
	elseif screen == "wi" then
		body = wi_detail(s)
	elseif screen == "search" then
		body = search(s, opts)
	elseif screen == "roots" then
		body = roots(s)
	else
		body = home(s)
	end
	-- Each screen is its own scroller, so opening one never starts halfway down.
	table.insert(kids, with(ui.col(body), { role = role("body"), key = "body:" .. screen .. ":" .. tostring(title or "") }))
	return with(ui.row({ rail(s), with(ui.col(kids), { role = role("main"), key = "main" }) }), { role = role("root"), key = "root" })
end

View.bounded = bounded
View.act = act
View.list = list
View.empty = empty
View.pager = pager
View.counted = counted
View.button = button
View.hint = hint
View.with = with
View.role = role
View.card = card
View.error_body = error_body
View.error_card = error_card

return View
