--!nonstrict
-- Headings that split long lists: mirrors by owner, workspaces by the moments something happened.
local process = require("@lune/process")
local Shim = require("./shim")
local base = string.gsub(process.cwd, "\\", "/")
local Store = Shim.load(base .. "/store.luau")
local View = Shim.load(base .. "/view.luau")
local Moments = Shim.load(base .. "/moments.luau")
local failures = 0
local function test(name, fn)
	local ok, why = pcall(fn)
	if ok then print("PASS " .. name) else failures += 1 print("FAIL " .. name .. ": " .. tostring(why)) end
end
local function mirrors(list)
	local s = Store.new({ surface = "block", dev = {}, redraw = function() end, effect = function() end })
	s.active_root, s.screen, s.mirrors = "/work", "mirrors", list
	return s
end

test("a mirror belongs to its GitHub owner or its Azure DevOps project", function()
	local cases = {
		{ "https://github.com/acme/web.git", "acme" },
		{ "git@github.com:acme/web.git", "acme" },
		{ "https://user:secret@github.com/acme/web", "acme" },
		{ "https://dev.azure.com/north/Payments%20Core/_git/api", "Payments Core" },
		{ "https://dev.azure.com/north/_git/Portal", "Portal" },
		{ "git@ssh.dev.azure.com:v3/north/Payments/api", "Payments" },
		{ "https://north.visualstudio.com/DefaultCollection/Payments/_git/api", "Payments" },
		{ "https://git.example.test/team/tool", "Other mirrors" },
	}
	for i, case in cases do
		local m = { name = "m" .. i, sourceUrl = case[1], path = "/x/m" .. i }
		local page = View.page(mirrors({ m }), "mirrors")
		assert(page.headings[m] == case[2], case[1] .. " should be under " .. case[2] .. ", got " .. tostring(page.headings[m]))
	end
	local moved = { name = "web", path = "C:\\dev\\mirrors\\github.com\\acme\\web" }
	assert(View.page(mirrors({ moved }), "mirrors").headings[moved] == "acme", "Without a source URL the checkout's place tells")
end)

test("projects with one name in two organizations stay apart", function()
	local a = { name = "a", sourceUrl = "https://dev.azure.com/north/Core/_git/a" }
	local b = { name = "b", sourceUrl = "https://dev.azure.com/south/Core/_git/b" }
	local headings = View.page(mirrors({ a, b }), "mirrors").headings
	assert(headings[a] == "Core (north)" and headings[b] == "Core (south)", tostring(headings[a]) .. " / " .. tostring(headings[b]))
end)

test("one owner's mirrors stay together across pages, and the filter finds an owner", function()
	local list = {}
	for i = 1, 60 do
		local owner = if i % 2 == 0 then "acme" else "zeta"
		list[i] = { name = string.format("m%02d", i), sourceUrl = "https://github.com/" .. owner .. "/m" .. i }
	end
	local s = mirrors(list)
	local seen, order, number = {}, {}, 1
	repeat
		s.pages.mirrors = number
		local page = View.page(s, "mirrors")
		for _, m in page.rows do
			local heading = page.headings[m]
			if order[#order] ~= heading then
				assert(not seen[heading], heading .. " is split by another owner")
				seen[heading] = true
				table.insert(order, heading)
			end
		end
		number += 1
	until #page.rows == 0 or number > page.pages
	assert(table.concat(order, ",") == "acme,zeta", table.concat(order, ","))
	s.pages.mirrors, s.filter = 1, "zeta"
	assert(#View.filtered(s, "mirrors") == 30, "An owner's name is searchable")
end)

test("moments: hours split today, days split last week, and undated items come last", function()
	local now = os.time({ year = 2026, month = 3, day = 20, hour = 17 })
	local H, D = 3600, 86400
	local items, date = {}, {}
	for i, age in { 0.2 * H, 0.5 * H, 8 * H, 9 * D, 9 * D + 6 * H, 80 * D } do
		items[i] = { i }
		date[items[i]] = now - age
	end
	local undated = {}
	table.insert(items, undated)
	local h = Moments.headings(items, date, now)
	assert(h[items[1]] == h[items[2]] and h[items[1]] == "Today, afternoon", h[items[1]])
	assert(h[items[3]] == "Today, morning", h[items[3]])
	assert(h[items[4]] == h[items[5]] and string.find(h[items[4]], "11", 1, true), h[items[4]])
	assert(h[items[6]] ~= h[items[5]] and h[undated] == "Older", h[items[6]])
end)

test("moments: a year is named only when it is not this one", function()
	local now = os.time({ year = 2026, month = 1, day = 20, hour = 12 })
	local function at(year, month, day) return os.time({ year = year, month = month, day = day, hour = 12 }) end
	assert(not string.find(Moments.label(at(2026, 1, 5), at(2026, 1, 5), now), "2026", 1, true))
	assert(string.find(Moments.label(at(2025, 11, 5), at(2025, 11, 5), now), "2025", 1, true))
	assert(Moments.label(at(2026, 1, 19), at(2026, 1, 20), now) == "Yesterday and today")
end)

process.exit(if failures == 0 then 0 else 1)
