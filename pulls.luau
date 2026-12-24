--!nonstrict
-- The pull requests screen. It turns dev's two lists, "mine" and "all", into one model (whose turn it is, which project,
-- how old) and draws it as an inbox (For me), the followed projects or everything, by project or over time.
--
-- view.luau calls this module with its own table once its helpers exist. On GitHub the repository takes the place an
-- Azure DevOps project has; `gh` marks those.

local ui = tern.ui

local DAY = 86400
local OLD = 90 -- days after which an open pull request counts as gone quiet
local STEP = 40 -- rows a timeline adds each time
-- Tern stops a panel that draws too much. A row is about 15 elements; 240 rows with the project picker open over
-- them (about 4500) was already too many, so these keep the largest screen near half of that.
local FIRST_ROWS, MAX_ROWS = 80, 120 -- rows of any list at first, and however often "Show more" is pressed
local MAX_CHOICES = 50 -- projects in the picker; the ones already picked and the followed ones come first
local FRESH = 30 -- days a pull request counts as new in a project's row

return function(View)
	local Pulls = {}
	local act, bounded, button, with, role = View.act, View.bounded, View.button, View.with, View.role

	local function lower(value: any): string
		return string.lower(tostring(value or ""))
	end

	local function text(value: string, class: string?, style: string?)
		return with(ui.text(ui.span(value, style)), { class = class })
	end

	local function count_of(n: number, one: string, many: string): string
		return tostring(n) .. " " .. (if n == 1 then one else many)
	end

	-- Model ---------------------------------------------------------------------------------------------------------

	local function is_bot(author: string): boolean
		local name = string.lower(author)
		for _, mark in { "[bot]", "dependabot", "renovate", "build service" } do
			if string.find(name, mark, 1, true) then return true end
		end
		return string.find(author, "^%u%-%u+%-") ~= nil -- service accounts such as "P-AZDO-Name"
	end

	-- Directories write "Surname, A. (Given)" and "Surname, Given". Answers the name as spoken, and its first word.
	local function person(author: string): (string, string)
		local family, given = string.match(author, "^([^,]+),.*%(([^()]+)%)%s*$")
		if not family then family, given = string.match(author, "^([^,]+),%s*(.+)$") end
		local name = if family then given .. " " .. family else author
		return name, string.match(name, "^%S+") or name
	end

	-- The two lists on hand. The one the query names is `s.prs`; the other one was read beside it.
	local function lists(s)
		local other = if s.pr_query.scope == "mine" then "all" else "mine"
		local beside = s.prs_lists[other]
		beside = beside and beside.items
		if other == "all" then return s.prs, beside end
		return beside, s.prs
	end

	local function words_of(name: string): { string }
		local out = {}
		for word in string.gmatch(name, "%w+") do table.insert(out, word) end
		return out
	end

	-- Two letters for each project, no two alike. Words that open many names say nothing, so they are passed over. Given in
	-- alphabetical order, so the letters do not follow how many pull requests a project has today.
	local function letter(projects)
		local ordered, opens = table.clone(projects), {}
		table.sort(ordered, function(a, b) return a.key < b.key end)
		for _, p in ordered do
			local first = lower(words_of(p.name)[1])
			opens[first] = (opens[first] or 0) + 1
		end
		local used = {}
		local function take(p, a: string?, b: string?): boolean
			if not a or not b or a == "" or b == "" then return false end
			local letters = string.upper(a .. b)
			if used[letters] then return false end
			used[letters] = true
			p.tag = letters
			return true
		end
		for _, p in ordered do
			local all, words = words_of(p.name), {}
			for i, word in all do
				if not (i == 1 and #all > 1 and opens[lower(word)] > 3) and lower(word) ~= "and" then table.insert(words, word) end
			end
			local first, last = words[1] or "?", words[#words] or ""
			local a = string.sub(first, 1, 1)
			local done = (#words > 1 and take(p, a, string.sub(words[2], 1, 1)))
				or (#words > 2 and take(p, a, string.sub(last, 1, 1)))
			local rest = string.sub(first, 2) .. last .. "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
			for i = 1, #rest do
				if done then break end
				done = take(p, a, string.sub(rest, i, i))
			end
			if not done then p.tag = string.upper(string.sub(first .. "?", 1, 2)) end
		end
	end

	local function hue(name: string): number
		local h = 0
		for i = 1, #name do h = (h * 31 + string.byte(name, i)) % 4294967296 end
		return bit32.bxor(h, bit32.rshift(h, 7)) % 10
	end

	local function newest(x, y): boolean
		if x.at ~= y.at then return (x.at or 0) > (y.at or 0) end
		return x.id > y.id
	end

	local function build(mine, all)
		local projects, by_key = {}, {}
		local function read(pr)
			local tenant = tostring(pr.tenant or pr.organization or "")
			local gh = string.sub(tenant, 1, 11) == "github.com/" or pr.provider == "github"
			local org = string.match(tenant, "([^/]+)/*$") or ""
			local repo = tostring(pr.repository or "?")
			local name = if gh then repo else tostring(pr.project or repo)
			local key = (if gh then "github" else "ado") .. "/" .. org .. "/" .. name
			local p = by_key[key]
			if not p then
				p = { key = key, org = org, name = name, gh = gh, list = {}, hue = hue(name) }
				by_key[key] = p
				table.insert(projects, p)
			end
			local author = if type(pr.author) == "string" then pr.author else ""
			local who, first = person(author)
			local status = lower(pr.status)
			return {
				id = table.concat({ tenant, tostring(pr.provider or ""), tostring(pr.project or ""), repo, tostring(pr.id or "?") }, ":"),
				raw = pr, p = p, num = tostring(pr.id or "?"), repo = repo, title = tostring(pr.title or "Untitled"),
				author = author, who = who, first = first, bot = is_bot(author),
				draft = pr.isDraft == true, open = status == "" or status == "open" or status == "active",
				url = if type(pr.url) == "string" then pr.url else nil, at = View.timestamp(pr.createdAt),
				hay = lower(table.concat({
					tostring(pr.title or ""), "#" .. tostring(pr.id or ""), repo, name, org, if gh then "github" else "azure devops", who, author,
					tostring(pr.sourceBranch or ""), tostring(pr.targetBranch or ""),
				}, "\n")),
			}
		end
		local model = { mine = {}, all = {}, projects = projects, by_key = by_key, me = {} }
		local known, seen = {}, { mine = 0, all = 0 }
		local function saw(which: string, pr)
			seen[which] = math.max(seen[which], View.timestamp(pr.syncedAt) or 0)
		end
		for _, pr in mine or {} do
			local x = read(pr)
			-- dev before 6.2 does not say whether I wrote it or review it; `turn` stays nil then.
			x.turn = if pr.role == "author" then "mine" elseif pr.role == "reviewer" then "review" else nil
			if x.turn == "mine" and x.p.gh then model.me[lower(x.author)] = true end
			known[x.id] = true
			saw("mine", pr)
			table.insert(model.mine, x)
		end
		for _, pr in all or {} do
			local x = read(pr)
			table.insert(x.p.list, x)
			table.insert(model.all, x)
			if not known[x.id] then
				saw("all", pr)
				-- Somebody's pull request on a GitHub repository of mine is for me too, asked or not.
				if x.p.gh and x.open and not x.bot and model.me[lower(x.p.org)] then
					local own = table.clone(x)
					own.turn = "own"
					table.insert(model.mine, own)
				end
			end
		end
		table.sort(model.mine, newest)
		table.sort(model.all, newest)
		letter(projects)
		table.sort(projects, function(a, b)
			if #a.list ~= #b.list then return #a.list > #b.list end
			return a.key < b.key
		end)
		model.seen = seen
		return model
	end

	-- The model of the lists on hand, built once per answer. Ages are set at each call: they move while the lists stay.
	local function model_of(s)
		local mine, all = lists(s)
		local model = s.prs_model
		if not model or model.from_mine ~= mine or model.from_all ~= all then
			model = build(mine, all)
			model.from_mine, model.from_all = mine, all
			s.prs_model = model
		end
		local now = os.time()
		for _, list in { model.mine, model.all } do
			for _, x in list do x.days = if x.at then math.max(0, now - x.at) / DAY else math.huge end
		end
		local u = s.prs_ui
		if not u.follow and mine then
			-- Until something is followed by hand: the projects I took part in lately.
			u.follow = {}
			for _, x in model.mine do
				if x.days <= OLD then u.follow[x.p.key] = true end
			end
		end
		return model
	end

	local function is_old(x): boolean
		return x.at ~= nil and x.days > OLD
	end

	local function query_words(value: string?): { string }
		local out = {}
		for word in string.gmatch(lower(value), "%S+") do table.insert(out, word) end
		return out
	end

	local function has_words(hay: string, words: { string }): boolean
		for _, word in words do
			if not string.find(hay, word, 1, true) then return false end
		end
		return true
	end

	local function filtered(s, list)
		local words, picked = query_words(s.filter), s.prs_ui.picked
		local any = next(picked) ~= nil
		if #words == 0 and not any then return list end
		local out = {}
		for _, x in list do
			if (not any or picked[x.p.key]) and has_words(x.hay, words) then table.insert(out, x) end
		end
		return out
	end

	local function followed(s, list)
		local out = {}
		for _, x in list do
			if (s.prs_ui.follow or {})[x.p.key] then table.insert(out, x) end
		end
		return out
	end

	-- What waits for my review, the one to start with first: the longest waiting. Drafts and forgotten ones do not wait.
	local function queue(s, list)
		local out = {}
		for i = #list, 1, -1 do
			local x = list[i]
			if x.turn == "review" and x.open and not x.draft and not is_old(x) and not s.prs_ui.later[x.id] then table.insert(out, x) end
		end
		return out
	end

	-- How many wait for my review, for the rail. Nil before the list was read.
	function Pulls.waiting(s): number?
		if not lists(s) then return nil end
		return #queue(s, model_of(s).mine)
	end

	-- The rows a scope shows for the text and the projects chosen, in order.
	function Pulls.rows(s, scope: string)
		local model = model_of(s)
		if scope == "me" then return filtered(s, model.mine) end
		return filtered(s, if scope == "follow" then followed(s, model.all) else model.all)
	end

	-- Drawing -------------------------------------------------------------------------------------------------------

	local function ago(x): string?
		if not x.at then return nil end
		local d = x.days
		if d < 1 then return tostring(math.max(1, math.floor(d * 24))) .. "h" end
		if d < 14 then return tostring(math.floor(d)) .. "d" end
		if d < 70 then return tostring(math.floor(d / 7)) .. "w" end
		if d < 365 then return tostring(math.floor(d / 30)) .. "mo" end
		return (string.gsub(string.format("%.1f", d / 365), "%.0$", "")) .. "y"
	end

	-- "today", "3 days ago".
	local function long_ago(seconds: number): string
		local days = math.floor(seconds / DAY)
		if days < 1 then return "today" end
		if days < 14 then return count_of(days, "day", "days") .. " ago" end
		if days < 70 then return count_of(days // 7, "week", "weeks") .. " ago" end
		return count_of(days // 30, "month", "months") .. " ago"
	end

	local function where_text(p): string
		return (if p.gh then "GitHub: " else "") .. (if p.org ~= "" then p.org .. " / " else "") .. p.name
	end

	local function tag(p, size: string?)
		return with(text(p.tag, "tag h" .. tostring(p.hue) .. (if size then " " .. size else "")), { title = where_text(p) })
	end

	-- Projects that share a long prefix differ only at the end, so a long name gives way in its middle.
	local function name_of(name: string, class: string)
		if (utf8.len(name) or #name) < 17 then return text(name, "cut " .. class) end
		local cut = string.find(name, "[-_ ][^-_ ]+$")
		if not cut or #name - cut > 13 then cut = utf8.offset(name, -8) or #name - 7 end
		return with(ui.row({ text(string.sub(name, 1, cut - 1), "cut"), text(string.sub(name, cut)) }), { class = "mid " .. class })
	end

	-- Organisation / project / repository. Beside the icon on every row, so the two letters never stand alone.
	local function path(x, with_org: boolean)
		local kids = {}
		if x.p.gh then table.insert(kids, with(ui.text(""), { class = "hub", title = "GitHub" })) end
		if with_org and x.p.org ~= "" then
			table.insert(kids, text(x.p.org, "cut org"))
			table.insert(kids, text("/", "slash"))
		end
		table.insert(kids, name_of(x.p.name, "project"))
		if x.repo ~= x.p.name then table.insert(kids, text("/ " .. x.repo, "cut repo")) end
		return with(ui.row(kids), { class = "path" })
	end

	local function tip(x): string
		local lines = { "#" .. x.num .. " " .. x.title, where_text(x.p) .. (if x.repo ~= x.p.name then " / " .. x.repo else "") }
		if x.who ~= "" then table.insert(lines, x.who) end
		for _, field in { { "Created", x.raw.createdAt }, { "Updated", x.raw.updatedAt } } do
			local relative = View.age(field[2])
			if relative then table.insert(lines, field[1] .. " " .. relative .. " ago: " .. field[2]) end
		end
		return table.concat(lines, "\n")
	end

	local function later_button(s, x, size: string?)
		local on = s.prs_ui.later[x.id] == true
		return button(if on then "Not later" else "Later", act("prs.later", x.id), {
			variant = "quiet", size = size,
			title = if on then "Put it back in its place" else "Set it aside, at the end of the list, until this panel is opened again",
		})
	end

	local function actions(s, x, open_label: string, size: string?)
		local kids = {}
		if x.url then
			kids = {
				button(open_label, act("url", x.url), { icon = "open", variant = "primary", size = size, title = "Open in the browser" }),
				button("Check out", act("pr.checkout", x.url), { icon = "branch", size = size, title = "Check out as workspace" }),
			}
		end
		if x.turn and x.turn ~= "mine" then table.insert(kids, later_button(s, x, size)) end
		if x.url then table.insert(kids, button("", act("copy", x.url), { icon = "copy", variant = "quiet", size = size, title = "Copy link" })) end
		return with(ui.row(kids), { class = "acts" })
	end

	-- What opens below a row, in place.
	local function details(s, x)
		local description = View.plain(x.raw.description)
		return with(ui.col({
			if description == "" then text("No description.", nil, "muted") else text(bounded(description, 700), "clamp3"),
			View.pr_branches(tostring(x.raw.sourceBranch or "?"), tostring(x.raw.targetBranch or "?")),
			actions(s, x, "Open"),
		}), { class = "pull-more", key = "more:" .. x.id })
	end

	local function row(s, x, with_org: boolean)
		local open = s.prs_ui.open == x.id
		local who = if x.turn == "mine" or x.first == "" then nil else x.first
		local right = if not x.open then (string.gsub(lower(x.raw.status), "^%l", string.upper)) elseif x.draft then "Draft" else ago(x)
		local kids = { with(ui.row({
			tag(x.p),
			with(ui.col({
				with(ui.row({ text(bounded(x.title, 200), "cut pull-title", "strong"), if right then text(right, "side", "muted") else nil }), { class = "pull-line" }),
				with(ui.row({ path(x, with_org), if who then text(who, "cut who") else nil }), { class = "pull-line sub" }),
			}), { class = "pull-text" }),
		}), {
			class = "pull" .. (if open then " cur" else "") .. (if is_old(x) then " old" else ""), key = "pr:" .. x.id, role = role("pr"),
			title = tip(x), expanded = open, actions = { click = act("prs.open", x.id) },
		}) }
		if open then table.insert(kids, details(s, x)) end
		return with(ui.col(kids), { class = "pull-box" .. (if open then " cur" else ""), key = "box:" .. x.id })
	end

	-- A heading. With `fold`, a press closes what is below it.
	local function group(s, title: string, n: number, opts: { [string]: any }?)
		local o = opts or {}
		local shut = o.fold and s.prs_ui.shut[title] == true
		local kids = {}
		if o.fold then table.insert(kids, ui.node("icon", { name = if shut then "chev-r" else "chev", small = true })) end
		table.insert(kids, text(title, "cut"))
		table.insert(kids, text(tostring(n), "n"))
		if o.side then table.insert(kids, text(o.side, "side n")) end
		return with(ui.row(kids), {
			class = "pgroup" .. (if o.tone then " " .. o.tone else ""), key = "group:" .. title, expanded = if o.fold then not shut else nil,
			actions = if o.fold then { click = act("prs.fold", title) } else nil,
		}), shut
	end

	local function section(s, out, title: string, list, opts)
		if #list == 0 then return end
		local head, shut = group(s, title, #list, opts)
		table.insert(out, head)
		if shut then return end
		for _, x in list do table.insert(out, row(s, x, true)) end
	end

	local function unfold(key: string, label: string)
		return with(ui.row({ ui.node("icon", { name = "chev-r", small = true }), text(label, "cut") }), {
			class = "more", key = "unfold:" .. key, actions = { click = act("prs.unfold", key) },
		})
	end

	-- The live rows of one project or repository, `n` at first, then what is old and what bots opened, both folded.
	local function tidy(s, out, list, key: string, with_org: boolean, n: number)
		local now, old, bots = {}, {}, {}
		for _, x in list do table.insert(if x.bot then bots elseif is_old(x) then old else now, x) end
		local open = s.prs_ui.unfolded
		local shown = if open[key .. ":rows"] then #now else math.min(n, #now)
		for i = 1, shown do table.insert(out, row(s, now[i], with_org)) end
		if #now > shown then table.insert(out, unfold(key .. ":rows", tostring(#now - shown) .. " more")) end
		for _, fold in { { ":old", old, "older than 90 days" }, { ":bots", bots, "from bots" } } do
			local rows = fold[2]
			if #rows > 0 and not open[key .. fold[1]] then
				table.insert(out, unfold(key .. fold[1], tostring(#rows) .. " " .. fold[3]))
			elseif #rows > 0 then
				table.insert(out, (group(s, string.upper(string.sub(fold[3], 1, 1)) .. string.sub(fold[3], 2), #rows)))
				for _, x in rows do table.insert(out, row(s, x, with_org)) end
			end
		end
	end

	-- The lists of `rows` by what `key_of` answers, the largest first.
	local function grouped(rows, key_of)
		local out, at = {}, {}
		for _, x in rows do
			local key = key_of(x)
			if not at[key] then
				at[key] = { key = key, list = {}, n = #out }
				table.insert(out, at[key])
			end
			table.insert(at[key].list, x)
		end
		table.sort(out, function(a, b)
			if #a.list ~= #b.list then return #a.list > #b.list end
			return a.n < b.n
		end)
		return out
	end

	local PERIODS = {
		{ 1, "Last 24 hours" }, { 3, "Last 3 days" }, { 7, "This week" }, { 14, "Last week" }, { 30, "This month" }, { 62, "Last month" },
		{ 92, "2 to 3 months ago" }, { 365, "3 to 12 months ago" }, { math.huge, "More than a year ago" },
	}
	local function period(x): string
		if not x.at then return "Date not reported" end
		for _, p in PERIODS do
			if x.days < p[1] then return p[2] end
		end
		return PERIODS[#PERIODS][2]
	end

	local function more(label: string)
		return with(ui.row({ ui.node("icon", { name = "chev", small = true }), text(label, "cut") }), {
			class = "more", key = "more", actions = { click = "prs.more" },
		})
	end

	-- Cuts what `out` holds after its first `base` nodes to the rows this list may show, and says that there is more.
	local function bounded_rows(s, out, base: number)
		local rows = math.min(FIRST_ROWS + s.prs_ui.limit - STEP, MAX_ROWS)
		local last = base + rows
		if #out <= last then return end
		-- A heading with nothing below it says nothing.
		while last > base and string.find(out[last].p.class or "", "^pgroup") do last -= 1 end
		for i = #out, last + 1, -1 do out[i] = nil end
		table.insert(out, if rows < MAX_ROWS then more("Show more")
			else with(ui.col({ View.hint("Search or choose a project to see the rest.") }), { class = "inset" }))
	end

	-- Newest first under dates. `limit` nil shows all of them.
	local function timeline(s, out, rows, limit: number?)
		local list, bots = {}, 0
		for _, x in rows do
			if x.bot and not s.prs_ui.unfolded.bots then bots += 1 else table.insert(list, x) end
		end
		local totals = {}
		for _, x in list do totals[period(x)] = (totals[period(x)] or 0) + 1 end
		local shown, last = math.min(limit or #list, #list), nil
		for i = 1, shown do
			local x = list[i]
			local title = period(x)
			if title ~= last then
				last = title
				table.insert(out, (group(s, title, totals[title])))
			end
			table.insert(out, row(s, x, true))
		end
		if #list > shown then
			table.insert(out, more(string.format("Show %d more of %d", math.min(STEP, #list - shown), #list - shown)))
		end
		if bots > 0 then table.insert(out, unfold("bots", tostring(bots) .. " from bots")) end
	end

	local function nothing(s)
		local u = s.prs_ui
		local narrowed = next(u.picked) ~= nil or #query_words(s.filter) > 0
		local kids = {}
		if narrowed then table.insert(kids, button("Clear search and projects", "prs.clear")) end
		if u.scope ~= "all" and not u.project then table.insert(kids, button("Look in All", "prs.scope=all")) end
		return View.empty(if narrowed then "search" else "merge",
			if narrowed then "Nothing matches here" elseif u.scope == "me" then "Nothing for you right now" else "No pull requests",
			if narrowed then "The words and the projects you chose have nothing in common in this list."
				else "Fetch asks the providers for what is new.",
			if #kids > 0 then with(ui.row(kids), { class = "acts" }) else nil)
	end

	local function why(x): string
		local since = if x.at then long_ago(x.days * DAY) else nil
		return (if x.first ~= "" then x.first else "Somebody") .. " opened it" .. (if since then " " .. since else "") .. " and you are a reviewer."
	end

	local function first_card(s, x)
		return with(ui.col({
			text("Start with this one", "lab"),
			with(ui.row({ tag(x.p, "l"), with(ui.col({ text(bounded(x.title, 200), "next-title"), path(x, true) }), { class = "pull-text" }) }), { class = "next-head" }),
			text(why(x), "why"),
			actions(s, x, "Review", "md"),
		}), { class = "next", key = "next:" .. x.id, title = tip(x) })
	end

	local function for_me(s, out, model)
		local u = s.prs_ui
		local rows, later = {}, {}
		for _, x in filtered(s, model.mine) do table.insert(if u.later[x.id] then later else rows, x) end
		local first = if #query_words(s.filter) == 0 then queue(s, rows)[1] else nil
		if first then
			table.insert(out, first_card(s, first))
			table.remove(rows, table.find(rows, first))
		end
		if u.by == "when" then
			timeline(s, out, rows, nil)
		else
			local parts = { waiting = {}, mine = {}, own = {}, draft = {}, unknown = {}, quiet = {}, closed = {} }
			for _, x in rows do
				local part = if not x.open and x.turn == "review" then "closed" elseif x.turn == "mine" and not x.open then "mine"
					elseif is_old(x) then "quiet" elseif x.turn == "review" then (if x.draft then "draft" else "waiting")
					else x.turn or "unknown"
				table.insert(parts[part], x)
			end
			section(s, out, if first then "Also waiting for you" else "Waiting for you", parts.waiting, { tone = "warn" })
			section(s, out, "Yours or waiting for you", parts.unknown)
			section(s, out, "Yours", parts.mine)
			section(s, out, "You were a reviewer", parts.closed)
			section(s, out, "Opened on your repos", parts.own)
			section(s, out, "Drafts you will review", parts.draft)
			section(s, out, "Gone quiet", parts.quiet, { fold = true })
		end
		section(s, out, "Later", later, { fold = true })
	end

	local function pin(s, p)
		local on = (s.prs_ui.follow or {})[p.key] == true
		return button("", act("prs.follow", p.key), {
			icon = "pin", variant = "quiet", on = on, title = if on then "Stop following" else "Follow: show it in Following", role = role("pin"),
		})
	end

	local function project_row(s, p)
		local fresh, repos, n = 0, {}, 0
		for _, x in p.list do
			if x.days < FRESH then fresh += 1 end
			if not repos[x.repo] then repos[x.repo] = true n += 1 end
		end
		local note = { ui.span(if p.gh then "GitHub repo" else count_of(n, "repo", "repos"), "muted") }
		if fresh > 0 then
			table.insert(note, ui.span(", ", "muted"))
			table.insert(note, ui.span(tostring(fresh) .. " new this month", "accent"))
		end
		return with(ui.row({
			tag(p),
			with(ui.col({ name_of(p.name, "project"), with(ui.text(note), { class = "cut sub" }) }), { class = "pull-text" }),
			pin(s, p), text(tostring(#p.list), "side n"),
		}), { class = "pull proj", key = "project:" .. p.key, title = where_text(p), actions = { click = act("prs.project", p.key) } })
	end

	-- One block per project: its name, then its latest rows.
	local function blocks(s, out, rows)
		for _, b in grouped(rows, function(x) return x.p end) do
			local p = b.key
			table.insert(out, with(ui.row({
				tag(p, "s"), name_of(p.name, "project"), text((if p.gh then "GitHub, " else "") .. p.org, "cut org"), text(tostring(#b.list), "side n"),
			}), { class = "pgroup", key = "group:" .. p.key, title = where_text(p) .. "\nClick for all of it", actions = { click = act("prs.project", p.key) } }))
			tidy(s, out, b.list, p.key, false, 4)
			if #out > 2 * MAX_ROWS then break end -- never drawn
		end
	end

	-- Organisations, and below each its projects: the followed ones first, then the largest.
	local function folders(s, out, model)
		local follow = s.prs_ui.follow or {}
		for _, org in grouped(model.all, function(x) return (if x.p.gh then "GitHub" else "Azure DevOps") .. "\n" .. x.p.org end) do
			local kind, name = string.match(org.key, "^(.-)\n(.*)$")
			local head, shut = group(s, if name == "" then kind else name, #org.list, { fold = true, side = if name == "" then nil else kind })
			table.insert(out, head)
			if not shut then
				local projects = {}
				for _, p in model.projects do
					if #p.list > 0 and p.list[1].p.org == name and p.gh == (kind == "GitHub") then table.insert(projects, p) end
				end
				for _, pinned in { true, false } do
					for _, p in projects do
						if (follow[p.key] == true) == pinned then table.insert(out, project_row(s, p)) end
					end
				end
			end
		end
	end

	-- The project on its own page, or nil.
	local function page(s, model)
		return s.prs_ui.project and model.by_key[s.prs_ui.project]
	end

	local function note(key: string, message: string, action)
		return with(ui.row({ text(message, "grow"), action }), { class = "note", key = key })
	end

	-- One line when part of the list may be missing or out of date; the list itself stays.
	local function notes(s, out, model)
		if s.prs_warning then
			table.insert(out, note("prs-warning", s.prs_warning.message, button(if s.prs_ui.unfolded.warning then "Less" else "Details", "prs.unfold=warning", { variant = "quiet" })))
			if s.prs_ui.unfolded.warning then table.insert(out, with(ui.col({ View.error_card("Incomplete pull request list", s.prs_warning, "warning") }), { class = "inset" })) end
		end
		local seen = model.seen[if s.prs_ui.scope == "me" then "mine" else "all"]
		if seen > 0 and os.time() - seen > DAY and not s.busy.pull_requests then
			table.insert(out, note("prs-stale", "Read " .. long_ago(os.time() - seen) .. ". Some may be closed by now.", button("Fetch now", "prs.live", { variant = "quiet" })))
		end
	end

	function Pulls.body(s): { any }
		local out = {}
		if s.prs_error then
			table.insert(out, with(ui.col({ View.error_card("Could not read pull requests", s.prs_error, "prs-error") }), { class = "inset" }))
			if s.prs then table.insert(out, with(ui.col({ View.hint("Showing the last list that was read.") }), { class = "inset" })) end
		end
		if not s.prs then
			if not s.prs_error then table.insert(out, with(ui.col({ ui.progress(nil, "Reading the cache…") }), { class = "inset" })) end
			return out
		end
		local model, u = model_of(s), s.prs_ui
		notes(s, out, model)
		local before = #out
		local p = page(s, model)
		if p then
			local rows = filtered(s, p.list)
			if p.gh then
				tidy(s, out, rows, p.key .. ":page", false, 12)
			else
				for _, repo in grouped(rows, function(x) return x.repo end) do
					table.insert(out, (group(s, repo.key, #repo.list)))
					tidy(s, out, repo.list, p.key .. ":" .. repo.key, false, 3)
				end
			end
		elseif u.scope == "me" then
			for_me(s, out, model)
		elseif u.scope == "follow" and next(u.follow or {}) == nil then
			table.insert(out, View.empty("pin", "Follow the projects you care about", "Open All and press the pin of a project.", button("Open All", "prs.scope=all")))
		elseif u.by == "when" then
			timeline(s, out, Pulls.rows(s, u.scope), u.limit)
		elseif u.scope == "all" and next(u.picked) == nil and #query_words(s.filter) == 0 then
			folders(s, out, model)
		else
			blocks(s, out, Pulls.rows(s, u.scope))
		end
		if #out == before then table.insert(out, nothing(s)) end
		bounded_rows(s, out, before)
		return out
	end

	local function picker(s, model, field)
		local u, words, list = s.prs_ui, query_words(s.prs_pick), {}
		for _, p in model.projects do
			if (#p.list > 0 or u.picked[p.key]) and has_words(lower(p.name .. " " .. p.org .. (if p.gh then " github" else "")), words) then table.insert(list, p) end
		end
		-- The order holds while it is open, so a tick never moves the row under the pointer.
		local follow, place = u.follow or {}, {}
		for i, p in list do place[p] = i + (if u.top[p.key] then 0 elseif follow[p.key] then 10000 else 20000) end
		table.sort(list, function(a, b) return place[a] < place[b] end)
		local rows = {}
		for i, p in list do
			if i > MAX_CHOICES then
				table.insert(rows, View.hint(tostring(#list - MAX_CHOICES) .. " more. Type a name to find them."))
				break
			end
			local on = u.picked[p.key] == true
			table.insert(rows, with(ui.row({
				with(ui.row({ if on then ui.node("icon", { name = "check", small = true }) else nil }), { class = "tickbox" .. (if on then " on" else "") }),
				tag(p),
				with(ui.col({ name_of(p.name, "project"), text((if p.gh then "GitHub, " else "") .. p.org, "cut sub") }), { class = "pull-text" }),
				text(tostring(#p.list), "side n"),
			}), { class = "option", key = "pick:" .. p.key, title = where_text(p), pressed = on, actions = { click = act("prs.pick", p.key) } }))
		end
		if #rows == 0 then table.insert(rows, View.hint("No project with that name.")) end
		local n = 0
		for _ in u.picked do n += 1 end
		local foot = {
			text(if n > 0 then tostring(n) .. " selected" else count_of(#list, "project or repo", "projects and repos"), "grow sub"),
			button("Done", "prs.picker=close"),
		}
		if n > 0 then table.insert(foot, 2, button("Clear", "prs.pick.clear", { variant = "quiet" })) end
		return ui.node("popover", { key = "projects", title = "Choose projects", actions = { close = "prs.picker=close" } }, {
			field,
			with(ui.col(rows), { class = "options", key = "options" }),
			with(ui.row(foot), { class = "options-foot" }),
		})
	end

	-- The fixed lines under the search field: whose, and below it which projects and in what order. None on a project's page.
	function Pulls.bar(s, field): { any }
		local model, u = model_of(s), s.prs_ui
		if page(s, model) then return {} end
		local mine, all = lists(s)
		local function scope(key: string, label: string, known, title: string)
			return button(label, "prs.scope=" .. key, { variant = "seg", on = u.scope == key, count = if known then #Pulls.rows(s, key) else nil, title = title })
		end
		local function by(key: string, label: string, title: string)
			return button(label, "prs.by=" .. key, { variant = "seg", on = u.by == key, title = title })
		end
		local picked = {}
		for key in u.picked do table.insert(picked, model.by_key[key] or { name = key, org = "" }) end
		local one = if #picked == 1 then picked[1] else nil
		local names = {}
		for _, p in picked do table.insert(names, where_text(p)) end
		local label = if one then { name_of(one.name, "project") } else { text(if #picked == 0 then "All projects" else tostring(#picked) .. " projects", "cut") }
		if one and one.tag then table.insert(label, 1, tag(one, "s")) end
		table.insert(label, ui.node("icon", { name = "chev", small = true }))
		local choose = with(ui.row(label), {
			class = "choose" .. (if #picked > 0 then " on" else ""), key = "choose", expanded = u.picking,
			title = if #names > 0 then table.concat(names, "\n") else "Show only some projects or repos",
			actions = { click = if u.picking then "prs.picker=close" else "prs.picker=open" },
		})
		local out = {
			with(ui.row({ with(ui.row({
				scope("me", "For me", mine, "What waits for your review, and what you opened"),
				scope("follow", "Following", all and u.follow, "The projects you follow"),
				scope("all", "All", all, "Every pull request dev can see"),
			}), { class = "segments" }) }), { class = "pull-bar", key = "prs-scope" }),
			with(ui.row({
				choose,
				with(ui.row({
					by("todo", if u.scope == "me" then "To do" else "Projects", if u.scope == "me" then "By whose turn it is" else "Project by project"),
					by("when", "Timeline", "Newest first, all projects together"),
				}), { class = "segments" }),
				if u.picking and field then picker(s, model, field) else nil,
			}), { class = "pull-bar", key = "prs-tools" }),
		}
		local q = s.pr_query
		local chips = View.pr_chips({ status = q.status or "open", repo = q.repo, provider = q.provider, project = q.project, ws = q.ws, label = q.label })
		if chips then table.insert(out, with(ui.row({ chips }), { class = "pull-bar", key = "prs-chips" })) end
		return out
	end

	-- The header of a project's page, or nil on the lists.
	function Pulls.header(s)
		local p = s.prs and page(s, model_of(s))
		if not p then return nil end
		return with(ui.row({
			button("", "back", { icon = "back", variant = "quiet", title = "Back", key = "back" }),
			tag(p, "s"),
			with(ui.row({ name_of(p.name, "project"), text((if p.gh then "GitHub, " else "") .. p.org, "cut org") }), { role = role("screen"), title = where_text(p) }),
			pin(s, p),
		}), { role = role("header"), key = "header" })
	end

	-- Names the scroller, so another list or page starts at its top.
	function Pulls.place(s): string
		local u = s.prs_ui
		return u.project or (u.scope .. "/" .. u.by)
	end

	return Pulls
end
