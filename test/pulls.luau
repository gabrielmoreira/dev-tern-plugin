--!nonstrict
-- The pull requests screen: whose turn, which project, how old. Run: lune run test/pulls.luau
local process = require("@lune/process")
local Shim = require("./shim")
local base = string.gsub(process.cwd, "\\", "/")
local Store = Shim.load(base .. "/store.luau")
local View = Shim.load(base .. "/view.luau")
local Pulls = View.pulls
local now = os.time()

local n = 0
local function pr(days: number, more)
	n += 1
	local out = {
		id = n, title = "Change " .. n, tenant = "dev.azure.com/north", project = "Payments", repository = "api", author = "Souza, A. (Ana)",
		status = "open", isDraft = false, sourceBranch = "feature/" .. n, targetBranch = "main", url = "https://example.test/" .. n,
		createdAt = os.date("!%Y-%m-%dT%H:%M:%SZ", now - math.floor(days * 86400)), syncedAt = os.date("!%Y-%m-%dT%H:%M:%SZ", now),
	}
	for k, v in more or {} do out[k] = v end
	return out
end
local function state(mine, all)
	local s = Store.new({ surface = "block", redraw = function() end, effect = function() end, dev = {
		pull_requests = function(input, done) done({ ok = true, value = if input.scope == "mine" then mine else all }, nil) end,
	} })
	s.active_root = "/root"
	Store.dispatch(s, nil, "prs", nil)
	return s
end
-- Every node with this class, and the text below a node.
local function each(node, class: string, out)
	out = out or {}
	if type(node) ~= "table" then return out end
	if node.p and node.p.class and table.find(string.split(node.p.class, " "), class) then table.insert(out, node) end
	for _, child in node.c or {} do each(child, class, out) end
	return out
end
local function words(node, out)
	local top = out == nil
	out = out or {}
	for _, span in node.p and node.p.spans or {} do table.insert(out, span.t) end
	if node.p and type(node.p.text) == "string" then table.insert(out, node.p.text) end
	for _, child in node.c or {} do words(child, out) end
	return if top then table.concat(out, " ") else out
end
local function headings(s): string
	local out = {}
	for _, g in each(View.render(s, {}), "pgroup") do table.insert(out, words(g)) end
	return table.concat(out, " | ")
end
local function same(got, want, message: string)
	assert(got == want, message .. "\n  got:  " .. tostring(got) .. "\n  want: " .. tostring(want))
end

-- For me: whose turn it is
local reviewer, author = { role = "reviewer" }, { role = "author", author = "Lima, G. (Gil)" }
local waiting_new, waiting_long = pr(2, reviewer), pr(9, reviewer)
local mine = {
	waiting_new, waiting_long, pr(1, { role = "reviewer", isDraft = true }), pr(3, author), pr(200, reviewer),
	pr(5, { role = "author", author = "gil", tenant = "github.com/gil", project = "gil", repository = "tool" }),
}
local theirs = pr(4, { author = "guest", tenant = "github.com/gil", project = "gil", repository = "tool" })
local bot = pr(4, { author = "dependabot[bot]", tenant = "github.com/gil", project = "gil", repository = "tool" })
local all = table.clone(mine)
table.insert(all, theirs)
table.insert(all, bot)
local s = state(mine, all)
same(headings(s), "Also waiting for you 1 | Yours 2 | Opened on your repos 1 | Drafts you will review 1 | Gone quiet 1", "To do groups by whose turn it is")
local card = each(View.render(s, {}), "next")[1]
assert(card and string.find(words(card), waiting_long.title, 1, true), "The one that waited longest comes first")
assert(string.find(words(card), "Ana opened it 9 days ago and you are a reviewer.", 1, true), "The card says why, with the given name: " .. words(card))
same(Pulls.waiting(s), 2, "Drafts and forgotten ones do not count as waiting")
Store.dispatch(s, nil, "prs.later", "dev.azure.com/north::Payments:api:" .. waiting_long.id)
same(Pulls.waiting(s), 1, "One set aside does not wait")
card = each(View.render(s, {}), "next")[1]
assert(string.find(words(card), waiting_new.title, 1, true), "The next one takes its place")
Store.dispatch(s, nil, "prs.by", "when")
assert(#each(View.render(s, {}), "next") == 1 and string.find(headings(s), "Last 3 days", 1, true), "The timeline keeps the card: " .. headings(s))
same(Shim.kv.prs_by, "when", "The order is remembered")
Store.dispatch(s, nil, "prs.by", "todo")

-- Without a role (dev before 6.2) nothing is guessed
local old_dev = state({ pr(2), pr(3) }, {})
same(headings(old_dev), "Yours or waiting for you 2", "An unknown role stays unknown")
same(Pulls.waiting(old_dev), 0, "An unknown role is not a review")

-- Ages
for _, case in { { 0.01, "1h" }, { 0.5, "12h" }, { 13.5, "13d" }, { 20, "2w" }, { 89, "2mo" }, { 400, "1.1y" } } do
	local one = state({ pr(case[1], author) }, {})
	one.prs_ui.shut = {}
	same(words(each(View.render(one, {}), "side")[1]), case[2], tostring(case[1]) .. " days")
end

-- Two letters: different for every project, and the same whatever the list holds most of
local many = {}
for _, name in { "Data Hub", "Data House", "Data Harbour", "Dahlia", "ACME Orders", "ACME Offers", "ACME Billing", "ACME Portal", "ACME Search" } do
	table.insert(many, pr(1, { project = name, repository = "one" }))
end
local function letters(list)
	local at, seen = {}, {}
	local t = state({}, list)
	Store.dispatch(t, nil, "prs.scope", "all")
	for _, row in each(View.render(t, {}), "proj") do
		local tag = each(row, "tag")[1]
		local mark = words(tag)
		assert(#mark == 2 and not seen[mark], "Two projects share the letters " .. mark)
		seen[mark], at[tag.p.title] = true, mark
	end
	return at
end
local first = letters(many)
same(first["north / ACME Billing"], "BI", "A word that opens many names says nothing")
table.insert(many, pr(1, { project = "Data House" }))
for title, mark in letters(many) do same(mark, first[title], title .. " keeps its letters") end

-- A block: the latest four, then what is old and what bots opened, folded
local busy = {}
for i = 1, 6 do table.insert(busy, pr(i)) end
table.insert(busy, pr(100))
table.insert(busy, pr(1, { author = "renovate" }))
local t = state({}, busy)
Store.dispatch(t, nil, "prs.scope", "all")
Store.dispatch(t, nil, "prs.pick", "ado/north/Payments")
local tree = View.render(t, {})
same(#each(tree, "pull"), 4, "Four rows at first")
local folds = {}
for _, m in each(tree, "more") do table.insert(folds, words(m)) end
same(table.concat(folds, " | "), "2 more | 1 older than 90 days | 1 from bots", "The rest is folded")
Store.dispatch(t, nil, "prs.unfold", "ado/north/Payments:rows")
same(#each(View.render(t, {}), "pull"), 6, "More shows the rest")

-- The timeline adds 40 at a time and hides nothing silently
local long = {}
for _ = 1, 100 do table.insert(long, pr(0.5)) end
local line = state({}, long)
Store.dispatch(line, nil, "prs.scope", "all")
Store.dispatch(line, nil, "prs.by", "when")
same(#each(View.render(line, {}), "pull"), 40, "Forty at first")
same(headings(line), "Last 24 hours 100", "The date counts all of them")
Store.dispatch(line, nil, "prs.more", nil)
same(#each(View.render(line, {}), "pull"), 80, "Forty more")
Store.dispatch(line, nil, "prs.by", "todo")

-- Choosing projects: scope, projects and text hold; a tick does not move the row under the pointer
local two = state({ pr(1, author) }, { pr(1), pr(2), pr(1, { project = "Search", repository = "web" }) })
Store.dispatch(two, nil, "prs.scope", "all")
Store.dispatch(two, nil, "prs.picker", "open")
local field = { k = "input", p = { key = "f_project" } }
local function order(): string
	local out = {}
	for _, row in each(View.render(two, { projects = field }), "option") do table.insert(out, row.p.key) end
	return table.concat(out, " ")
end
local before = order()
Store.dispatch(two, nil, "prs.pick", "ado/north/Search")
same(order(), before, "A tick keeps the order")
Store.dispatch(two, nil, "prs.picker", "close")
same(#Pulls.rows(two, "all"), 1, "Only the chosen project is left")
Store.dispatch(two, nil, "prs.scope", "me")
Store.dispatch(two, nil, "prs.scope", "all")
same(#Pulls.rows(two, "all"), 1, "The choice survives a change of scope")
Store.dispatch(two, nil, "prs.picker", "open")
assert(string.find(order(), "^pick:ado/north/Search"), "The next time, the chosen ones come first")
Store.dispatch(two, nil, "back", nil)
assert(two.screen == "prs" and not two.prs_ui.picking, "Back closes the project list first")
two.filter = "nothing like this"
assert(string.find(words(View.render(two, {})), "Nothing matches here", 1, true), "An empty answer says so")

-- Following: what I took part in lately until it is chosen by hand, then what was chosen
two.filter = ""
Store.dispatch(two, nil, "prs.pick.clear", nil)
same(#Pulls.rows(two, "follow"), 2, "It starts with the projects I took part in")
Store.dispatch(two, nil, "prs.follow", "ado/north/Search")
Store.dispatch(two, nil, "prs.follow", "ado/north/Payments")
local again = state({ pr(1, author) }, { pr(1), pr(1, { project = "Search", repository = "web" }) })
same(#Pulls.rows(again, "follow"), 1, "The choice is kept for the next time")
same(Pulls.rows(again, "follow")[1].p.name, "Search", "Exactly as chosen")

-- A project's own page, and back
Store.dispatch(two, nil, "prs.project", "ado/north/Payments")
same(headings(two), "api 2", "A page groups by repository")
Store.dispatch(two, nil, "back", nil)
assert(two.screen == "prs" and two.prs_ui.project == nil, "Back returns to the lists")

-- An old list says how old it is
local stale = pr(1, author)
stale.syncedAt = os.date("!%Y-%m-%dT%H:%M:%SZ", now - 3 * 86400)
assert(string.find(words(View.render(state({ stale }, {}), {})), "Read 3 days ago. Some may be closed by now.", 1, true), "A list read days ago says so")

-- Nodes cross to the panel as arrays: a hole would lose what comes after it
local function solid(node)
	local top = 0
	for i in node.c or {} do top = math.max(top, i) end
	assert(top == #(node.c or {}), "A child list has a hole in " .. tostring(node.p and node.p.class))
	for _, child in node.c or {} do solid(child) end
end
two.prs_ui.picking = true
for _, one in { s, t, line, two, old_dev } do solid(View.render(one, { projects = field })) end

-- Tern stops a panel that draws too much. `size` also counts pieces of text, so it reads higher than Tern's own
-- element count: the largest screen allowed here is about 2300 there, and about 4500 there was too many.
do
	local crowd = {}
	for i = 1, 4300 do
		local p = i % 207
		crowd[i] = pr(i % 200, { title = "fix number " .. i, tenant = "dev.azure.com/org" .. p % 9, project = "a-long-project-name-" .. p, repository = "repo-" .. i % 5 })
	end
	local function size(node): number
		if type(node) ~= "table" then return 0 end
		local total = 1 + #((node.p or {}).spans or {})
		for _, child in node.c or {} do total += size(child) end
		return total
	end
	local function drawn(s, opts)
		local main, layer = View.render(s, opts or {})
		return size(main) + size(layer), main
	end
	local big = state({}, crowd)
	Store.dispatch(big, nil, "prs.scope", "all")
	for _, by in { "todo", "when" } do
		Store.dispatch(big, nil, "prs.by", by)
		for _, words_typed in { "", "f", "fix", "repo-1" } do
			big.filter = words_typed
			local total = drawn(big)
			assert(total < 2500, by .. " '" .. words_typed .. "' draws " .. total)
		end
	end
	Store.dispatch(big, nil, "prs.by", "todo")
	big.filter = "fix"
	local _, before = drawn(big)
	Store.dispatch(big, nil, "prs.more", nil)
	local _, after = drawn(big)
	assert(#each(after, "pull") > #each(before, "pull"), "Show more shows more")
	for _ = 1, 100 do Store.dispatch(big, nil, "prs.more", nil) end
	local _, full = drawn(big)
	assert(string.find(words(full), "to see the rest", 1, true), "The end of the list says that it is not the end")
	Store.dispatch(big, nil, "prs.picker", "open")
	for _, by in { "todo", "when" } do
		Store.dispatch(big, nil, "prs.by", by)
		for _ = 1, 100 do Store.dispatch(big, nil, "prs.more", nil) end
		local total = drawn(big, { projects = field })
		assert(total < 4000, "The longest list with the picker over it: " .. total)
	end
end
print("pulls passed")
