local H = require("helpers")
local sherpa = require("sherpa")
local settings = require("sherpa.settings")
local config = require("sherpa.config")
local registry = require("sherpa.provider.registry")
local chat = require("sherpa.chat")
local panel = require("sherpa.panel")
local api = vim.api

local function keys(k)
  api.nvim_feedkeys(api.nvim_replace_termcodes(k, true, false, true), "x", false)
  vim.wait(20)
end

--- Run `fn` without a saved default, and leave none behind.
local function clean(fn)
  settings.save(nil)
  local before, claude = vim.env.CODEX_HOME, vim.env.CLAUDE_CONFIG_DIR
  local ok, err = xpcall(fn, debug.traceback)
  vim.env.CODEX_HOME, vim.env.CLAUDE_CONFIG_DIR = before, claude
  settings.save(nil)
  T.ok(ok, err)
end

--- A CODEX_HOME with the list of models that the CLI keeps there.
local function codex_home(text)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  if text then
    vim.fn.writefile({ text }, dir .. "/models_cache.json")
  end
  vim.env.CODEX_HOME = dir
end

--- A CLAUDE_CONFIG_DIR with the lists of models that the CLI keeps there, by file name.
local function claude_home(files)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir .. "/cache/model-catalog", "p")
  for name, text in pairs(files) do
    vim.fn.writefile({ text }, dir .. "/cache/model-catalog/" .. name)
  end
  return dir
end

--- What is in such a file, as far as Sherpa reads it.
local function catalog(at, models)
  return vim.json.encode({ version = 2, fetchedAt = at, catalog = { surface = "cc", config = { id = "cc", models = models } } })
end

local function takes(...)
  return { type = "effort", effort_options = vim.tbl_map(function(e)
    return { id = e, name = e:upper() }
  end, { ... }) }
end

local ALIASES = { "opus", "sonnet", "haiku", "fable" }
local ALL = { "low", "medium", "high", "xhigh", "max" }
local FALLBACK = {
  "claude-opus-5-6", "claude-opus-5-5", "claude-sonnet-5-6", "claude-sonnet-5-5",
  "claude-fable-5-2", "claude-fable-5-1", "claude-haiku-5-5",
}

local MODELS = vim.json.encode({ models = {
  { slug = "big", visibility = "list", supported_reasoning_levels = { { effort = "low" }, { effort = "high" }, { effort = "xhigh" } } },
  { slug = "small", visibility = "list", supported_reasoning_levels = { { effort = "low" }, { effort = "medium" } } },
  { slug = "secret", visibility = "hide", supported_reasoning_levels = {} },
  { slug = "--dangerous", visibility = "list" },
} })

local function command(sel, opts)
  config.setup(opts)
  return table.concat(settings.command(sel, {}), " ")
end

T.test("settings: by default no model and no effort is passed, so the CLI decides", function()
  clean(function()
    config.setup({})
    T.eq({ provider = "claude" }, settings.resolve())
    for _, name in ipairs({ "claude", "codex" }) do
      T.eq(table.concat(registry.get(name).cmd, " "), command({ provider = name }), name)
      T.eq(nil, command({ provider = name }):find("model", 1, true), name)
    end
    T.eq("Claude Code · CLI defaults", settings.describe({ provider = "claude" }))
    T.eq("Codex · big · high effort", settings.describe({ provider = "codex", model = "big", effort = "high" }))
    T.eq("Claude Code · opus · default effort", settings.describe({ provider = "claude", model = "opus" }))
  end)
end)

T.test("settings: flags for each CLI, on top of the read-only ones and of the user's own command", function()
  local claude = command({ provider = "claude", model = "opus", effort = "max" })
  T.eq(table.concat(registry.get("claude").cmd, " ") .. " --model opus --effort max", claude)
  local codex = command({ provider = "codex", model = "big", effort = "xhigh" })
  T.eq("codex exec --sandbox read-only --json --skip-git-repo-check --ephemeral --model big --effort xhigh -", codex, "the prompt stays on stdin")
  -- An override of the user keeps its order, and only what is selected is replaced.
  local own = { providers = {
    claude = { cmd = { "my-claude", "--model", "sonnet", "-p", "--effort=low" } },
    codex = { cmd = { "codex", "-m", "old", "exec", "-" } },
  } }
  T.eq("my-claude --model sonnet -p --effort=low", command({ provider = "claude" }, own))
  T.eq("my-claude -p --effort=low --model opus", command({ provider = "claude", model = "opus" }, own))
  T.eq("my-claude --model sonnet -p --effort high", command({ provider = "claude", effort = "high" }, own))
  T.eq("codex exec --model big -", command({ provider = "codex", model = "big" }, own))
  T.eq("sonnet (from your config)", settings.default("claude", "model"))
  T.eq("Claude Code · sonnet · low effort", settings.describe({ provider = "claude" }))
  -- A command from a function, and a format without such flags.
  own = { providers = { claude = { cmd = function() return { "fn" } end }, mine = { format = "text", cmd = { "mine" } } } }
  T.eq("fn --model opus", command({ provider = "claude", model = "opus" }, own))
  T.eq("mine", command({ provider = "mine", model = "opus" }, own))
  T.eq({ "opus" }, { config.setup({ model = "opus" }).model }, "opts are simple values")
  config.setup({})
end)

T.test("settings: a value that could be another flag never reaches the command", function()
  config.setup({})
  for _, bad in ipairs({ "--dangerously-skip-permissions", "-x", "", " ", "a b", "a\nb", "$(x)", ("x"):rep(201), 5 }) do
    T.eq(false, settings.valid(bad), vim.inspect(bad))
    T.eq(table.concat(registry.get("claude").cmd, " "), command({ provider = "claude", model = bad, effort = bad }))
  end
  for _, good in ipairs({ "opus", "claude-opus-5-6", "us.anthropic.claude:0", "org/model@1", "sonnet[1m]" }) do
    T.ok(settings.valid(good), good)
  end
end)

T.test("settings: models and efforts that go together", function()
  clean(function()
    config.setup({})
    codex_home(MODELS)
    T.eq({ "big", "small" }, settings.models("codex"), "hidden ones and what is not an ID are left out")
    T.eq({ "low", "high", "xhigh" }, settings.efforts("codex", "big"))
    T.eq({ "low" }, settings.efforts("codex", nil), "with the default model, what all of them take")
    local sel = settings.with({ provider = "codex", model = "big", effort = "xhigh" }, { model = "small" })
    T.eq({ provider = "codex", model = "small" }, sel, "an effort that the model does not have is dropped")
    T.eq({ provider = "claude" }, settings.with(sel, { provider = "claude" }), "and a model of another provider")
    T.eq({ provider = "claude", effort = "max" }, settings.with({ provider = "claude", model = "opus", effort = "max" }, { default = "model" }))
    -- The list is only a help. Without it, or with a broken one, a model can be typed.
    for _, text in ipairs({ false, "{", "[]", '{"models":5}', '{"models":[1,{"slug":5}]}' }) do
      codex_home(text or nil)
      T.eq({}, settings.models("codex"), tostring(text))
      T.eq({ "low", "medium", "high" }, settings.efforts("codex", "typed"))
    end
  end)
end)

T.test("settings: the versions of Claude are those that its CLI has listed for the login, then the aliases", function()
  clean(function()
    config.setup({})
    local entry = { id = "claude-opus-9", thinking = takes("low", "max") }
    vim.env.CLAUDE_CONFIG_DIR = claude_home({
      ["a-1-cc.json"] = catalog(1, { { id = "claude-old-1" } }),
      ["b-2-cc.json"] = catalog(2, {
        entry,
        { id = "claude-capped-1", thinking = takes("low", "high"), runtime = { effort_levels = ALL } },
        { id = "claude-runtime-1", runtime = { effort_levels = { "low", "medium" } } },
        { id = "claude-none-1", thinking = { type = "none" }, runtime = {} },
        { id = "claude-silent-1" },
        { id = "--dangerous" }, { id = 5 }, "x",
      }),
      ["b-2-cc.badges.json"] = catalog(8, { { id = "claude-badge-1" } }),
      ["b-2-ccd.json"] = catalog(9, { { id = "claude-desktop-1" } }),
      ["c-3-cc.json"] = "{",
    })
    local ids = { "claude-opus-9", "claude-capped-1", "claude-runtime-1", "claude-none-1", "claude-silent-1" }
    T.eq(vim.list_extend(vim.list_slice(ids), ALIASES), settings.models("claude"), "the newest list of the CLI")
    for _, item in ipairs(settings.model_items("claude")) do
      T.eq(vim.tbl_contains(ALIASES, item.id) and "alias, the CLI picks the version" or nil, item.note, item.id)
    end
    for i, want in ipairs({ { "low", "max" }, { "low", "high" }, { "low", "medium" }, {}, ALL }) do
      T.eq(want, settings.efforts("claude", ids[i]), ids[i])
    end
    for _, model in ipairs({ "opus", "typed-1" }) do
      T.eq(ALL, settings.efforts("claude", model), model)
    end
    T.eq(ALL, settings.efforts("claude", nil), "the default of the CLI")
    local sel = { provider = "claude", model = "claude-opus-9", effort = "max" }
    T.eq({ provider = "claude", model = "claude-capped-1" }, settings.with(sel, { model = "claude-capped-1" }), "an effort that this login does not have")
    T.eq({ provider = "claude", model = "opus", effort = "max" }, settings.with(sel, { model = "opus" }))

    -- A provider with another login has the list of that one.
    local work = claude_home({ ["w-cc.json"] = catalog(1, { { id = "claude-work-1", thinking = takes("low") } }) })
    config.setup({ providers = { work = { format = "claude", cmd = { "sh" }, env = { CLAUDE_CONFIG_DIR = work } } } })
    T.eq("claude-work-1", settings.models("work")[1])
    T.eq({ "low" }, settings.efforts("work", "claude-work-1"))
    T.eq("claude-opus-9", settings.models("claude")[1])
    config.setup({})
  end)
end)

T.test("settings: without a list of the Claude CLI there are the versions that Sherpa knows", function()
  clean(function()
    config.setup({})
    local want = vim.list_extend(vim.list_slice(FALLBACK), ALIASES)
    local function check(when)
      T.eq(want, settings.models("claude"), when)
      T.eq(ALL, settings.efforts("claude", "claude-opus-5-6"), when)
    end
    vim.env.CLAUDE_CONFIG_DIR = vim.fn.tempname()
    check("no directory")
    for _, text in ipairs({
      "", "{", "[]", "5", "null", '"x"', '{"catalog":5}', '{"catalog":{"config":[]}}', '{"catalog":{"config":{"models":5}}}',
      '{"fetchedAt":{},"catalog":{"config":{"models":[1,null,{"id":"-x"}]}}}', catalog(1, {}),
    }) do
      vim.env.CLAUDE_CONFIG_DIR = claude_home({ ["a-cc.json"] = text })
      check(text)
    end
    -- In the home directory if nothing says otherwise.
    local home = vim.env.HOME
    vim.env.HOME = vim.fn.tempname()
    vim.fn.mkdir(vim.env.HOME, "p")
    vim.uv.fs_rename(claude_home({ ["a-cc.json"] = catalog(1, { { id = "claude-home-1" } }) }), vim.env.HOME .. "/.claude")
    vim.env.CLAUDE_CONFIG_DIR = nil
    local ok, first = pcall(function()
      return settings.models("claude")[1]
    end)
    vim.env.HOME = home
    T.eq({ true, "claude-home-1" }, { ok, first })
  end)
end)

T.test("settings: a version is passed on as it is, and a saved alias or ID stays what it was", function()
  clean(function()
    config.setup({})
    local base = table.concat(registry.get("claude").cmd, " ")
    for _, model in ipairs({ "claude-opus-5-6", "opus", "claude-opus-4-1", "my-own-id" }) do
      T.ok(settings.save({ provider = "claude", model = model, effort = "high" }))
      local before = H.read(settings.path())
      T.eq({ provider = "claude", model = model, effort = "high" }, settings.resolve(), model)
      T.eq(base .. " --model " .. model .. " --effort high", command(settings.resolve()))
      T.eq(before, H.read(settings.path()), "and the file is not written again")
    end
  end)
end)

T.test("settings: the default is only saved on request, for every project, with nothing else in it", function()
  clean(function()
    config.setup({ provider = "claude", model = "sonnet" })
    T.eq({ provider = "claude", model = "sonnet" }, settings.resolve(), "the opts")
    T.eq(nil, vim.uv.fs_stat(settings.path()))
    T.ok(settings.save({ provider = "codex", model = "big", effort = "low", token = "secret" }))
    T.eq({ provider = "codex", model = "big", effort = "low" }, vim.json.decode(table.concat(H.read(settings.path()), "\n")))
    T.ok(vim.startswith(settings.path(), vim.fn.stdpath("state")), "in the state directory of Neovim")
    H.fixture() -- another project
    T.eq({ provider = "codex", model = "big", effort = "low" }, settings.resolve(), "it wins over the opts")
    -- What cannot be used falls back to the opts, and checkhealth says why.
    for _, text in ipairs({ "{", "[]", '"x"', '{"provider":"gone"}', '{"provider":5}' }) do
      vim.fn.writefile({ text }, settings.path())
      local saved, why = settings.saved()
      T.eq({ nil, "string" }, { saved, type(why) }, text)
      T.eq({ provider = "claude", model = "sonnet" }, settings.resolve(), text)
    end
    vim.fn.writefile({ '{"provider":"claude","model":"--evil","effort":["x"]}' }, settings.path())
    T.eq({ provider = "claude" }, settings.resolve())
  end)
end)

T.test("settings: the dialog changes this session when it closes, the default only when that is checked, and keeps the draft", function()
  clean(function()
    H.fixture()
    codex_home(MODELS)
    vim.cmd.edit("calc.lua")
    sherpa.setup({ mappings = false, providers = { claude = { cmd = { "sh" } }, codex = { cmd = { "sh" } } } })
    sherpa.start()
    local s = H.session()
    keys("iFix <C-j>two rows")
    vim.cmd("Sherpa settings")
    local d = H.dialog()
    T.eq({ "Agent settings", " Provider   Claude Code" }, { d.title, d.lines[1] })
    T.eq("j/k select   <CR> change   <Esc> save and exit", d.keys)
    T.eq({ " Model      CLI default", " Effort     CLI default", " [ ] Set as default" }, vim.list_slice(d.lines, 2, 4))
    keys("<CR>")
    T.eq({ " ● Claude Code", "   Codex" }, H.dialog().lines, "the demo is not offered")
    keys("j<CR>")
    keys("j<CR>")
    T.eq({ " ● CLI default", "   big", "   small", "   Other model ID…" }, H.dialog().lines)
    keys("j<CR>")
    keys("j<CR>")
    T.eq({ " ● CLI default", "   low", "   high", "   xhigh" }, H.dialog().lines, "what this model takes")
    keys("jjj<CR>")
    local BIG = { " Provider   Codex", " Model      big", " Effort     xhigh", " [ ] Set as default" }
    T.eq(BIG, vim.list_slice(H.dialog().lines, 1, 4))
    T.eq({ provider = "claude" }, s.agent, "nothing of it counts before the dialog is closed")
    -- A model that is not listed, one that cannot be one, and going back without any.
    keys("k<CR>")
    keys("G<CR>") -- no such key: the selection does not move
    T.eq(BIG, vim.list_slice(H.dialog().lines, 1, 4))
    keys("<CR>")
    keys("jjj<CR>")
    T.eq({ "Model ID for Codex", "" }, { H.dialog().title, vim.v.errmsg }, "without E36 in Neovim 0.10")
    keys("i--yolo<CR>")
    T.ok(T.notes[#T.notes].msg:find("that is not a model ID: --yolo", 1, true))
    keys("<CR>")
    keys("jjj<CR>")
    keys("imy-model-1<CR>")
    T.eq({ " Model      my-model-1", " Effort     CLI default" }, vim.list_slice(H.dialog().lines, 2, 3), "with the default effort, since xhigh is not known to work")
    T.eq(nil, vim.uv.fs_stat(settings.path()), "nothing is saved yet")
    keys("jj<CR>")
    T.ok(H.dialog().lines[4]:find("[x] Set as default", 1, true))
    T.eq({ provider = "codex", model = "my-model-1" }, settings.saved())
    keys("<Esc>")
    T.eq(settings.saved(), s.agent)
    T.ok(H.title(panel.plan_win):find("Codex · my-model-1 · default effort", 1, true), "the Overview says what is used")
    T.eq(nil, H.log():find("Use Codex", 1, true), "and Chat nothing before the goal")
    T.eq({ true, "Fix \ntwo rows", "new" }, { api.nvim_get_current_win() == panel.input_win, table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n"), s.state })
    -- Unchecked it is forgotten again, and the session keeps what it has.
    vim.cmd("Sherpa settings")
    keys("jjj<CR>")
    T.eq(nil, settings.saved())
    keys("<Esc>")
    T.eq("my-model-1", s.agent.model)
    s:stop()
    sherpa.session = nil
    sherpa.start()
    T.eq({ provider = "claude" }, H.session().agent, "the next session starts with the opts again")
  end)
end)

T.test("settings: <Tab> is left to Neovim and to the user, in the box and in its hints", function()
  H.fixture()
  sherpa.setup({ mappings = { prefix = "<leader>s" }, provider = "fake" })
  sherpa.start()
  for _, mode in ipairs({ "n", "i" }) do
    for _, key in ipairs({ "<Tab>", "<S-Tab>" }) do
      T.ok(vim.fn.maparg(key, mode, false, true).buffer ~= 1, mode .. " " .. key)
    end
  end
  keys("ix<Tab>y")
  T.eq({ nil, "x\ty" }, { H.dialog(), api.nvim_get_current_line() })
  T.eq(nil, (H.foot() .. H.log()):find("Tab", 1, true))
  -- Completion or snippets of the user, which are often on this key.
  vim.keymap.set("i", "<Tab>", "mine")
  keys("A<Tab>")
  T.eq("x\tymine", api.nvim_get_current_line())
  vim.keymap.del("i", "<Tab>")
end)

T.test("settings: the selection of the session is what runs, in every turn", function()
  clean(function()
    H.fixture()
    local args = vim.fn.tempname()
    local script = vim.fn.tempname()
    vim.fn.writefile({ "#!/bin/sh", 'echo "$@" >> ' .. args, "cat > /dev/null", [[echo '{"type":"answer","text":"ok"}']] }, script)
    vim.uv.fs_chmod(script, 493)
    sherpa.setup({ mappings = false, provider = "claude", model = "opus", providers = { claude = { format = "claude", cmd = { script, "--tools", "Read" } } } })
    sherpa.start("why?")
    local s = H.idle()
    s.agent.effort = "low"
    s:send("and now?")
    H.idle()
    T.eq({ "--tools Read --model opus", "--tools Read --model opus --effort low" }, H.read(args))
  end)
end)

T.test("settings: a missing CLI is said before anything is sent, and the goal stays", function()
  clean(function()
    H.fixture()
    sherpa.setup({ mappings = false, providers = { claude = { cmd = { "sherpa-no-claude" } }, codex = { cmd = { "sh" } } } })
    sherpa.start()
    local s = H.session()
    T.ok(H.log():find("sherpa-no-claude is not on your PATH. Install it and log in, or choose another agent with :Sherpa settings.", 1, true))
    keys("iFix it<CR>")
    T.eq({ "new", nil, "Fix it" }, { s.state, s.busy, chat.text() })
    T.ok(T.notes[#T.notes].msg:find("Choose another agent with :Sherpa settings, or install it.", 1, true))
    vim.cmd("Sherpa settings")
    local d = H.dialog()
    T.ok(table.concat(d.lines, "\n"):find("! sherpa-no-claude is not on your PATH", 1, true))
    keys("<CR>")
    T.ok(H.dialog().lines[1]:find("sherpa-no-claude is not on your PATH", 1, true))
    keys("j<CR>")
    keys("<Esc>")
    T.eq({ "codex", true }, { s.agent.provider, s:can_send() })
    T.ok(H.health():find("sherpa-no-claude", 1, true))
  end)
end)
