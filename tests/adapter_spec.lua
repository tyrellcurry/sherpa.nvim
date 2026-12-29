-- Providers from outside, see |sherpa-adapter|. tests/fixtures/sherpa-parrot.nvim is one: a
-- plugin of its own with a CLI, an event format and flags that Sherpa has never heard of.
local H = require("helpers")
local tui = require("tui")
local sherpa = require("sherpa")
local config = require("sherpa.config")
local provider = require("sherpa.provider")
local registry = require("sherpa.provider.registry")
local settings = require("sherpa.settings")

local PARROT = T.root .. "/tests/fixtures/sherpa-parrot.nvim"
local PLAN = vim.json.encode({ type = "plan", summary = "In here.", steps = { { title = "Only step" } } })

--- Run `fn`, and forget what it registered. The other tests have the built-in providers only.
local function fresh(fn)
  local before = vim.tbl_extend("force", {}, registry.adapters)
  local ok, err = xpcall(fn, debug.traceback)
  for name in pairs(registry.adapters) do
    registry.adapters[name] = before[name]
  end
  config.setup({})
  T.ok(ok, err)
end

--- Load the plugin like Neovim does with one on its runtime path.
local function parrot(opts)
  vim.opt.rtp:append(PARROT)
  local ok, err = pcall(dofile, PARROT .. "/plugin/sherpa-parrot.lua")
  vim.opt.rtp:remove(PARROT)
  T.ok(ok, err)
  sherpa.setup({ mappings = false, provider = "parrot", providers = { parrot = opts } })
end

local function command(sel, request)
  return table.concat(settings.command(sel, request or {}), " ")
end

local function gone(pidfile)
  local pid = tonumber(H.read(pidfile)[1])
  T.wait(function()
    return vim.uv.kill(pid, 0) ~= 0
  end, "the process to exit", 5000)
end

-- The example plugin -------------------------------------------------------------

T.test("adapter: a plugin of its own runs a whole session, with real keys", function()
  tui.with(string.format([[
vim.o.swapfile = false
vim.g.mapleader = " "
HOME = vim.fn.tempname()
vim.fn.mkdir(HOME .. "/project", "p")
vim.env.HOME = HOME
for _, name in ipairs({ "CONFIG", "DATA", "STATE", "CACHE" }) do
  vim.env["XDG_" .. name .. "_HOME"] = HOME .. "/" .. name
end
vim.env.PARROT_LOG = HOME .. "/log"
vim.cmd.cd(HOME .. "/project")
vim.fn.writefile({ "local M = {}", "", "function M.add(a, b)", "  return a - b", "end", "", "return M" }, "calc.lua")
vim.cmd.edit("calc.lua")
-- The config of the user comes first, then every plugin.
require("sherpa").setup({ provider = "parrot" })
vim.opt.rtp:append(%q)
vim.cmd("runtime! plugin/sherpa*.lua")
STATE = function()
  local s = require("sherpa").session
  return s.busy and "busy" or s.state
end
LOG = function() return vim.fn.readfile(HOME .. "/log") end
]], PARROT), 140, 40, function(t)
    local function state(name)
      T.wait(function()
        return t.lua("return STATE()") == name
      end, name)
    end
    t.keys("<Space>ss")
    t.see("the name in the title", function(rows)
      return tui.find(rows, "Parrot · CLI defaults")
    end)
    t.keys("iFix add<CR>")
    state("plan_review")
    t.see("the plan", function()
      return t.screen():find("calc.lua:4 subtracts, awk.", 1, true) and t.screen():find("Parrot says: add with a plus.", 1, true)
    end)
    -- Its own models, and the efforts that go with one of them.
    t.keys("<Space>sc")
    t.see("the dialog", function()
      return t.screen():find("Provider   Parrot", 1, true) and t.screen():find("Model      CLI default", 1, true)
    end)
    t.keys("j<CR>")
    t.see("its models", function()
      return t.screen():find("grey", 1, true) and t.screen():find("macaw", 1, true)
    end)
    t.keys("jj<CR>")
    t.keys("j<CR>")
    t.keys("jj<CR>")
    t.keys("<Esc>")
    t.see("what is used now", function(rows)
      return tui.find(rows, "Parrot · macaw · loud effort")
    end)
    t.keys("<Space>sa")
    state("change_review")
    T.eq("  return a - b", t.lua("return vim.fn.readfile('calc.lua')[4]"), "nothing is written before it is accepted")
    t.keys("iWhy?<CR>")
    state("change_review")
    t.see("the answer", function()
      return t.screen():find("Polly heard you.", 1, true)
    end)
    t.keys("<Space>sa")
    state("done")
    T.eq("  return a + b", t.lua("return vim.fn.readfile('calc.lua')[4]"))
    t.see("the review", function(rows)
      return table.concat(rows, " "):find("Pretty add.", 1, true)
    end)
    local chosen = "--look-only --voice macaw --pitch loud -"
    T.eq({ "--look-only -", chosen, chosen, chosen }, t.lua("return LOG()"), "read-only in every turn")
    T.eq("", t.lua("return vim.v.errmsg"))
  end)
end)

T.test("adapter: what it says and does shows while it runs, and cancelling kills it", function()
  fresh(function()
    H.fixture()
    local pidfile = vim.fn.tempname()
    parrot({ env = { PARROT_MODE = "slow", PARROT_PID = pidfile } })
    sherpa.start("fix calc")
    local s = H.session()
    local a = s.busy.activity
    T.wait(function()
      return H.log():find("subtracts, awk.", 1, true) and require("sherpa.activity").current(a, 1e9) == "Searching the project"
    end, "a message and an activity of a running process", 5000)
    T.eq(nil, H.log():find("grep", 1, true), "a tool call is not dialogue")
    s:cancel()
    T.eq({ "held", nil }, { s.state, s.busy })
    gone(pidfile)
    vim.wait(50)
    T.eq(nil, H.log():find("failed", 1, true), "and that is no error")
  end)
end)

T.test("adapter: a turn that fails or takes too long pauses the session", function()
  fresh(function()
    H.fixture()
    parrot({ env = { PARROT_MODE = "fall" } })
    sherpa.start("fix calc")
    T.eq("held", H.idle().state)
    T.ok(H.log():find("The branch creaks.", 1, true))
    T.ok(H.log():find("the branch broke", 1, true))
    H.session():stop()
    sherpa.session = nil
    local pidfile = vim.fn.tempname()
    parrot({ timeout_ms = 300, env = { PARROT_MODE = "slow", PARROT_PID = pidfile } })
    sherpa.start("fix calc")
    T.eq("held", H.idle().state)
    T.ok(H.log():find("agent timed out", 1, true))
    gone(pidfile)
  end)
end)

T.test("adapter: the user changes it in setup(), and other providers can use it", function()
  fresh(function()
    parrot({ cmd = { "my-parrot", "--look-only", "-v", "grey" } })
    config.options.providers.loud = { format = "parrot", name = "Loud", env = { PARROT_MODE = "slow" } }
    T.eq({ "claude", "codex", "loud", "parrot" }, settings.providers({ provider = "claude" }), "the demo is not offered")
    T.eq("my-parrot --look-only -v grey", command({ provider = "parrot" }))
    T.eq("my-parrot --look-only --voice macaw", command({ provider = "parrot", model = "macaw" }), "the flag of the user is replaced")
    T.eq({ "my-parrot", "Parrot · grey · default effort" }, { settings.missing("parrot"), settings.describe({ provider = "parrot" }) })
    T.eq(PARROT .. "/bin/parrot --look-only --pitch low -", command({ provider = "loud", effort = "low" }), "with the command of the adapter")
    T.eq({ "Loud", nil }, { settings.name("loud"), settings.missing("loud") })
    T.eq({ "low", "loud" }, settings.efforts("loud", "macaw"))
    T.eq({ provider = "loud", model = "grey" }, settings.with({ provider = "loud", model = "macaw", effort = "loud" }, { model = "grey" }))
    T.eq("--look-only -", (command({ provider = "loud", model = "--evil", effort = "a b" }):gsub("^%S+ ", "")), "nothing that could be another flag")
    config.options.providers.parrot = false
    T.eq({ "claude", "codex", "loud" }, settings.providers({ provider = "claude" }), "false takes one away")
  end)
end)

-- Registering --------------------------------------------------------------------

T.test("adapter: what can be chosen is a name, or an ID with a note", function()
  fresh(function()
    local parser = function() end
    provider.register("noted", { cmd = { "sh" }, parser = parser, model = { flags = { "-m" }, values = {
      "plain", { id = "best", note = " what\nis best " }, { id = "bare" }, { id = "empty", note = " " },
    } }, effort = { values = function()
      return { "low", { id = "high", note = "slow" }, { id = "--x" }, {}, { id = "odd", note = {} } }
    end } })
    T.eq({ { id = "plain" }, { id = "best", note = "what is best" }, { id = "bare" }, { id = "empty" } }, settings.model_items("noted"))
    T.eq({ "plain", "best", "bare", "empty" }, settings.models("noted"))
    T.eq({ { id = "low" }, { id = "high", note = "slow" }, { id = "odd" } }, settings.effort_items("noted"))
    T.eq({ provider = "noted", effort = "high" }, settings.with({ provider = "noted" }, { effort = "high" }))
    T.eq("sh -m best", command({ provider = "noted", model = "best" }))
  end)
end)

T.test("adapter: registering works at any time, and says what is wrong", function()
  fresh(function()
    local parser = function() end
    H.fixture()
    sherpa.setup({ mappings = false, provider = "late" })
    sherpa.start("fix calc")
    T.eq("held", H.idle().state)
    T.ok(H.log():find("unknown provider: late", 1, true))
    T.ok(H.health():find("provider 'late' is not registered", 1, true))
    provider.register("late", { run = function(_, cb)
      cb.on_done(nil, PLAN)
    end })
    H.session():next()
    T.eq("plan_review", H.idle().state, "the session goes on with it")
    T.ok(H.health():find("provider: late (runs without a command)", 1, true))
    provider.register("late", { name = "Later", parser = parser, cmd = { "x" } })
    T.eq("Later", settings.name("late"), "the same name replaces it")

    for _, case in ipairs({
      { "claude", { parser = parser }, "that name is built in" },
      { "a b", { parser = parser }, "the name is made of" },
      { nil, { parser = parser }, "the name is made of" },
      { "x", nil, "an adapter is a table" },
      { "x", {}, "it needs one function" },
      { "x", { parser = parser, run = parser }, "it needs one function" },
      { "x", { parser = parser, cmd = "x -y" }, "`cmd` is a list" },
      { "x", { parser = parser, cmd = {} }, "`cmd` is a list" },
      { "x", { parser = parser, name = 5 }, "`name` is a string" },
      { "x", { parser = parser, model = true }, "`model` is a table" },
      { "x", { parser = parser, effort = { flags = "--x" } }, "`effort.flags` is a list" },
      { "x", { parser = parser, model = { values = "x" } }, "`model.values` is a list" },
      { "x", { parser = parser, model = { values = { { note = "no id" } } } }, "`model.values` is a list" },
      { "x", { parser = parser, effort = { values = { { id = "low", note = 5 } } } }, "`effort.values` is a list" },
    }) do
      local ok, err = pcall(provider.register, case[1], case[2])
      T.ok(not ok and err:find(case[3], 1, true), case[3] .. ": " .. tostring(err))
      T.ok(case[1] == "claude" or not registry.get(case[1]))
    end
    local _, err = pcall(function()
      provider.register("x", {})
    end)
    T.ok(err:find("adapter_spec.lua", 1, true), "at the line that called it: " .. err)
  end)
end)

T.test("adapter: one without a command of its own is only a format", function()
  fresh(function()
    config.setup({ providers = { mine = { format = "lines", cmd = { "sh" } }, odd = { format = "nope", cmd = { "sh" } } } })
    provider.register("lines", { parser = registry.adapters.text.parser })
    T.eq({ "claude", "codex", "mine", "odd" }, settings.providers({ provider = "claude" }))
    T.eq({ "mine", false, false }, { settings.describe({ provider = "mine" }), settings.selectable("mine", "model"), settings.selectable("mine", "effort") })
    config.options.provider = "odd"
    T.ok(H.health():find("no adapter is registered for its format 'nope'", 1, true))
  end)
end)

-- Without a command --------------------------------------------------------------

--- A session with an adapter that runs in this Neovim.
local function start(run, opts)
  H.fixture()
  provider.register("inside", vim.tbl_extend("force", { name = "Inside", run = run }, opts and opts.adapter or {}))
  sherpa.setup({ mappings = false, provider = "inside", model = opts and opts.model, providers = { inside = opts and opts.config } })
  sherpa.start("fix calc")
  return H.session()
end

T.test("adapter: a function gets the request and the options, and may answer at once", function()
  fresh(function()
    local got
    local s = start(function(request, cb, opts)
      got = { request.kind, request.cwd, request.model, request.effort or "none", opts.url, request.prompt:find("fix calc", 1, true) ~= nil }
      cb.on_message("One.")
      cb.on_message({}) -- not a text
      cb.on_message("Two.")
      cb.on_done(nil, PLAN)
      cb.on_message("Three.")
      cb.on_done("no")
    end, { model = "big", config = { url = "http://localhost" }, adapter = { model = {} } })
    T.eq("busy", s.busy and "busy", "the turn is over later, not inside of its start")
    H.idle()
    T.eq({ "plan", s.root, "big", "none", "http://localhost", true }, got)
    T.eq({ "plan_review", "In here." }, { s.state, s.plan.summary })
    T.ok(H.log():find("One.*Two"))
    T.eq(nil, H.log():find("Three", 1, true) or H.log():find("failed", 1, true), "nothing counts after the end")
    T.eq("Inside · big", settings.describe(s.agent), "it takes no effort")
    vim.cmd("Sherpa settings")
    T.eq({ " Provider   Inside", " Model      big", " [ ] Set as default" }, vim.list_slice(H.dialog().lines, 1, 3), "and has no row for one")
    vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "x", false)
    T.eq("Inside · provider defaults", settings.describe({ provider = "inside" }))
  end)
end)

T.test("adapter: a function is cancelled once, also when it takes too long", function()
  fresh(function()
    local calls, late = 0, nil
    local function hang(_, cb)
      late = cb
      return { cancel = function()
        vim.fn.getcwd() -- not possible in every callback of vim.uv
        calls = calls + 1
        cb.on_done("cancelled")
      end }
    end
    local s = start(hang)
    s:cancel()
    late.on_message("Too late.")
    late.on_done(nil, PLAN)
    vim.wait(50)
    T.eq({ 1, "held", nil }, { calls, s.state, s.plan })
    T.eq(nil, H.log():find("Too late", 1, true) or H.log():find("failed", 1, true))
    s:stop()
    sherpa.session = nil
    s = start(hang, { config = { timeout_ms = 50 } })
    H.idle()
    T.eq({ 2, "held" }, { calls, s.state })
    T.ok(H.log():find("agent timed out", 1, true))
  end)
end)

T.test("adapter: whatever one reports, the session gets it in order, later, and nothing after the end", function()
  fresh(function()
    config.setup({})
    --- One turn without a session, which has a check of its own.
    local function turn(run)
      provider.register("raw", { run = run })
      local got = {}
      local handle = provider.run({ kind = "plan", prompt = "", cwd = "/", session = { agent = { provider = "raw" } } }, {
        on_message = function(text) got[#got + 1] = text end,
        on_activity = function(what) got[#got + 1] = "act " .. tostring(what) end,
        on_done = function(err, text) got[#got + 1] = { err or "ok", text } end,
      })
      T.eq({}, got, "not before it is started")
      return got, handle
    end
    local got, handle = turn(function(_, cb)
      cb.on_message("one")
      cb.on_activity("read")
      cb.on_activity(nil)
      cb.on_done(nil, "reply")
      cb.on_message("two")
      cb.on_done("again")
    end)
    vim.wait(20)
    T.eq({ "one", "act read", "act nil", { "ok", "reply" } }, got)
    handle.cancel()
    local late
    got, handle = turn(function(_, cb)
      late = cb
      cb.on_message("on its way")
    end)
    handle.cancel()
    handle.cancel()
    late.on_message("two")
    late.on_activity("read")
    late.on_done(nil, "reply")
    vim.wait(20)
    T.eq({}, got, "nothing after it was cancelled")
  end)
end)

T.test("adapter: an error in it ends the turn and says so", function()
  fresh(function()
    local function fails(text)
      T.eq("held", H.idle().state, text)
      T.ok(H.log():gsub("%s+", " "):find(text, 1, true), text .. " in: " .. H.log())
      H.session():stop()
      sherpa.session = nil
    end
    start(function()
      error("no such bird")
    end)
    fails("the agent could not be started")
    -- In the callbacks of a process, where nobody would see it.
    for _, where in ipairs({ "line", "finish" }) do
      local parser = { line = function() end, finish = function() end }
      parser[where] = function()
        error("bad " .. where)
      end
      provider.register("bad", { cmd = { T.root .. "/tests/fake_agent.sh" }, parser = function()
        return parser
      end })
      H.fixture()
      vim.env.FAKE_AGENT_MODE = "ok"
      sherpa.setup({ mappings = false, provider = "bad" })
      sherpa.start("fix calc")
      fails("the output of the agent could not be read")
    end
  end)
end)

-- The built-in ones --------------------------------------------------------------

T.test("adapter: Claude and Codex are adapters like any other, with the same commands as ever", function()
  config.setup({})
  T.eq(
    "claude -p --output-format stream-json --verbose --include-partial-messages --tools Read,Grep,Glob "
      .. "--permission-mode dontAsk --safe-mode --no-session-persistence",
    command({ provider = "claude" })
  )
  T.eq("codex exec --sandbox read-only --json --skip-git-repo-check --ephemeral -", command({ provider = "codex" }))
  fresh(function()
    -- Under another name nothing is lost, so nothing in Sherpa knows them by theirs.
    for _, name in ipairs({ "claude", "codex" }) do
      provider.register("my-" .. name, registry.adapters[name])
      local sel, own = { provider = name, model = "m", effort = "low" }, { provider = "my-" .. name, model = "m", effort = "low" }
      T.eq(command(sel), command(own))
      T.eq(settings.describe(sel), settings.describe(own))
      T.eq({ settings.models(name), settings.efforts(name) }, { settings.models("my-" .. name), settings.efforts("my-" .. name) })
    end
  end)
end)

T.test("adapter: a command that is a function gets the request and the options", function()
  config.setup({ providers = {
    claude = { extra = "--x", cmd = function(request, opts)
      return { "fn", request.kind, opts.extra }
    end },
    plain = { cmd = { "cat" } },
  } })
  T.eq("fn plan --x --model opus", command({ provider = "claude", model = "opus" }, { kind = "plan" }))
  T.eq({ "text", nil }, { registry.get("plain").format, settings.missing("claude") }, "without a format it is plain text")
  config.setup({})
end)

T.test("adapter: the example in the help file works as it is written", function()
  fresh(function()
    local help = table.concat(H.read(T.root .. "/doc/sherpa.txt"), "\n")
    local code = help:match('a word and a\ntext with a tab between them: >lua\n(.-)\n<')
    assert(loadstring(code))()
    T.eq("parrot --look-only --voice macaw --pitch loud -", command({ provider = "parrot", model = "macaw", effort = "loud" }))
    H.fixture()
    sherpa.setup({ mappings = false, provider = "parrot", providers = { parrot = { cmd = { PARROT .. "/bin/parrot", "--look-only" } } } })
    sherpa.start("fix calc")
    T.eq("plan_review", H.idle().state)
    T.ok(H.log():find("subtracts, awk.", 1, true))
  end)
end)
