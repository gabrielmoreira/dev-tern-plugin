--!nonstrict
-- What the port and the store do when dev, or what dev reads, changes while Tern stays open. Every process is
-- answered by hand here: `held` lists the ones still running.
local process = require("@lune/process")
local serde = require("@lune/serde")
local Shim = require("./shim")
local base = string.gsub(process.cwd, "\\", "/"):gsub("/$", "")
Shim.extra_env = { DEV_TERN_BIN = process.execPath or "dev" }

local runs, held, replies = {}, {}, {}
local clock = 0
Shim.tern.now = function() return clock end
Shim.tern.fs.exists = function() return true end
Shim.tern.process.run = function(argv, _, done)
	local verb = if argv[2] == "-e" then "bun" else argv[2] .. (if argv[2] == "ws" or argv[2] == "mirror" then " " .. argv[3] else "")
	table.insert(runs, verb)
	local function answer(value, code)
		local body = if code then { error = { code = code, message = code } } else value
		done({ status = if code then 1 else 0, stdout = serde.encode("json", body), stderr = "", timed_out = false }, nil)
	end
	local reply = replies[verb]
	if reply then return answer(reply.value, reply.code) end
	table.insert(held, { verb = verb, answer = answer })
end

local function count(verb)
	local n = 0
	for _, v in runs do if v == verb then n += 1 end end
	return n
end
-- Modules load once, so each test starts where the last one's processes ended and its answers grew old.
local function reset(answers)
	for _, run in held do run.answer(nil, "FAILED") end
	clock += 10 * 60 * 1000
	runs, held, replies = {}, {}, answers
	return Shim.load(base .. "/devcli.luau")
end

local failures = 0
local function test(name, fn)
	local ok, why = pcall(fn)
	if not ok then failures += 1 end
	print((if ok then "PASS " else "FAIL ") .. name .. (if ok then "" else ": " .. tostring(why)))
end

local ALL = { value = { features = { "ws-files", "mirror-files", "ws-show" } } }
local UNKNOWN = { code = "UNKNOWN_COMMAND" }
local PAGE = { value = { entries = { { name = "a.txt", path = "/w/a.txt", directory = false } }, total = 1, offset = 0 } }
local scope = { root = "/r", ws = "one" }

test("a rolled-back dev falls back to Bun and is asked again", function()
	local Dev = reset({ capabilities = ALL, ["ws files"] = UNKNOWN, ["ws show"] = UNKNOWN, bun = PAGE })
	local page
	Dev.read_dir("/w", 0, scope, function(r) page = r end)
	assert(page and page.ok, "the folder must be listed by Bun")
	replies.capabilities = UNKNOWN
	replies.bun = { value = { text = "---\na: 1\n---\nnotes\n", modifiedAt = 1 } }
	local notes
	Dev.manifest("/w", scope, function(r) notes = r end)
	assert(notes and notes.ok and notes.value.text == "notes\n", "the notes must be read by Bun")
	assert(count("capabilities") == 2, "capabilities asked " .. count("capabilities"))
	assert(count("ws show") == 0, "a dev without ws show must not be asked for it")
end)

test("roots are still read when a rolled-back dev lost snapshot", function()
	local Dev = reset({ capabilities = { value = { features = { "snapshot" } } }, snapshot = UNKNOWN, roots = { value = { { alias = "a", path = "/r", isDefault = true } } } })
	local roots
	Dev.roots({}, function(r) roots = r end)
	assert(roots and roots.ok and #roots.value == 1, "roots must come from dev roots")
	replies.capabilities = UNKNOWN
	Dev.roots({}, function() end)
	assert(count("snapshot") == 1 and count("roots") == 2, "snapshot must not be asked again")
end)

test("a dev upgraded while Tern is open is noticed", function()
	local Dev = reset({ capabilities = UNKNOWN, ["ws files"] = PAGE, bun = PAGE })
	Dev.read_dir("/w", 0, scope, function() end)
	replies.capabilities = ALL
	Dev.read_dir("/w", 0, scope, function() end)
	assert(count("ws files") == 0 and count("capabilities") == 1, "the answer is kept for a while")
	clock += 6 * 60 * 1000
	Dev.read_dir("/w", 0, scope, function() end)
	assert(count("ws files") == 1, "the new dev's command must be used")
end)

test("a failing capabilities call is not repeated before every read", function()
	local Dev = reset({ capabilities = { code = "FAILED" }, bun = PAGE, ["ws files"] = PAGE })
	for _ = 1, 3 do Dev.read_dir("/w", 0, scope, function() end) end
	assert(count("capabilities") == 1, "capabilities asked " .. count("capabilities"))
	replies.capabilities = ALL
	clock += 60 * 1000
	Dev.read_dir("/w", 0, scope, function() end)
	assert(count("ws files") == 1, "a passing failure must not last")
end)

test("another read finishing does not stop callers from sharing", function()
	local Dev = reset({ qmd = { value = {} }, ["ws touch"] = { value = {} } })
	Dev.mirrors({ root = "/r" }, function() end)
	Dev.search({ root = "/r", query = "x", text = "x" }, function() end)
	Dev.mirrors({ root = "/r" }, function() end)
	assert(#held == 1, "a search changes nothing dev lists")
	Dev.touch({ root = "/r", ws = "one" }, function() end)
	Dev.mirrors({ root = "/r" }, function() end)
	assert(#held == 2, "a read from before a change must not answer after it")
end)

test("a refresh a person asks for starts new reads", function()
	local Dev = reset({ capabilities = UNKNOWN })
	local Store = Shim.load(base .. "/store.luau")
	local function store()
		return Store.new({ surface = "block", dev = Dev, redraw = function() end, effect = function() end })
	end
	Store.refresh(store(), nil)
	Store.refresh(store(), nil)
	assert(count("roots") == 1, "automatic refreshes share")
	Store.refresh(store(), nil, true)
	assert(count("roots") == 2, "roots read " .. count("roots"))
end)

test("Start OMP names the root, so the use is recorded", function()
	local Dev = reset({})
	local Store = Shim.load(base .. "/store.luau")
	local sent
	local s = Store.new({ surface = "block", dev = Dev, redraw = function() end, effect = function(_, kind, data) sent = { kind = kind, data = data } end })
	s.active_root = "/r"
	s.workspaces = { { name = "one", path = "/r/ws/one" } }
	Store.dispatch(s, nil, "start", "one")
	assert(sent and sent.kind == "omp" and sent.data.root == "/r", serde.encode("json", sent or {}))
end)

process.exit(if failures == 0 then 0 else 1)
