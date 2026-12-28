local H = require("helpers")
local sherpa = require("sherpa")
local nav = require("sherpa.nav")
local panel = require("sherpa.panel")
local api = vim.api

local function keys(k)
  api.nvim_feedkeys(api.nvim_replace_termcodes(k, true, false, true), "x", false)
end

T.test("nav: follow shows the change when the user stayed put, back returns", function()
  local dir = H.fixture()
  vim.fn.writefile({ "one", "two", "three" }, dir .. "/notes.txt")
  vim.cmd.edit("notes.txt")
  api.nvim_win_set_cursor(0, { 3, 1 })
  local win, notes = api.nvim_get_current_win(), api.nvim_get_current_buf()
  local s = H.to_change({ plan = { H.plan }, step = { H.fix } })
  T.eq(win, api.nvim_get_current_win(), "focus stays in the same window")
  T.eq(s.proposal.bufnr, api.nvim_win_get_buf(win), "follow shows the target file")
  T.eq(4, api.nvim_win_get_cursor(win)[1], "at the first changed line")
  sherpa.back()
  T.eq(notes, api.nvim_win_get_buf(win))
  T.eq({ 3, 1 }, api.nvim_win_get_cursor(win), "jump back restores the position")
end)

T.test("nav: no cursor theft when the user moved while the agent worked", function()
  local dir = H.fixture()
  vim.fn.writefile({ "one", "two", "three" }, dir .. "/notes.txt")
  vim.cmd.edit("notes.txt")
  local win, notes = api.nvim_get_current_win(), api.nvim_get_current_buf()
  H.script({ plan = { H.plan }, step = { { delay = 80, response = H.fix } } })
  sherpa.start("fix calc")
  local s = H.idle()
  s:accept()
  api.nvim_win_set_cursor(win, { 2, 0 }) -- exploring while the agent works
  H.idle()
  T.eq("change_review", s.state)
  T.eq(notes, api.nvim_win_get_buf(win), "window keeps its buffer")
  T.eq({ 2, 0 }, api.nvim_win_get_cursor(win), "cursor is not moved")
  T.ok(T.notes[#T.notes].msg:find("change ready in calc.lua:4", 1, true), "the user is told instead")

  sherpa.goto_change()
  T.eq(s.proposal.bufnr, api.nvim_win_get_buf(win), "explicit goto shows the change")
  sherpa.back()
  T.eq({ 2, 0 }, api.nvim_win_get_cursor(win))
end)

--- A buffer like the one of a dashboard plugin.
local function dashboard()
  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, { "NEOVIM", "", "Ship." })
  api.nvim_win_set_buf(0, buf)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].modifiable = false
end

T.test("nav: every change is shown in the code window while the cursor is in the sidebar", function()
  for _, section in ipairs({ "log_win", "plan_win" }) do
    for _, start in ipairs({ "dashboard", "file" }) do
      local dir = H.fixture()
      vim.cmd("silent tabnew | silent tabonly")
      vim.fn.writefile({ "return 1" }, dir .. "/other.lua")
      vim.fn.writefile({ "notes" }, dir .. "/notes.txt")
      if start == "file" then
        vim.cmd.edit("notes.txt")
      else
        dashboard()
      end
      local code = api.nvim_get_current_win()
      local other = { type = "change", step = 2, step_complete = false, title = "Other", file = "other.lua", edits = { { search = "return 1\n", replace = "return 2\n" } } }
      H.script({ plan = { H.plan }, step = {
        { delay = 30, response = H.fix },
        { delay = 30, response = other },
        { delay = 30, response = H.doc },
      } })
      sherpa.start("fix calc")
      local s = H.idle()
      local win = panel[section]
      api.nvim_set_current_win(win)
      local function shown(file, line, when)
        H.idle()
        when = string.format("%s, from %s over a %s", when, section, start)
        T.eq("change_review", s.state, when)
        T.eq(file, vim.fs.basename(api.nvim_buf_get_name(api.nvim_win_get_buf(code))), when)
        T.eq(line, api.nvim_win_get_cursor(code)[1], when)
        T.ok(#api.nvim_buf_get_extmarks(s.proposal.bufnr, require("sherpa.diff").ns, 0, -1, {}) > 0, when)
        T.eq(win, api.nvim_get_current_win(), when .. ": the focus stays")
      end
      s:accept()
      shown("calc.lua", 4, "the first change")
      s:accept()
      vim.cmd("normal! ggj") -- reading along is not moving away
      shown("other.lua", 1, "the second")
      s:edit()
      T.eq({ code, "other.lua" }, { api.nvim_get_current_win(), vim.fn.expand("%:t") }, "edit mode goes to the file")
      s:edit()
      api.nvim_set_current_win(win)
      s:accept()
      vim.cmd("normal! Vk")
      shown("calc.lua", 2, "the third, with a selection")
      T.eq("V", api.nvim_get_mode().mode)
      vim.cmd("normal! \27")
      s:stop()
      sherpa.session = nil
    end
  end
end)

T.test("nav: focus moves between the code and the sidebar while the agent works", function()
  local dir = H.fixture()
  vim.fn.writefile({ "one", "two", "three" }, dir .. "/notes.txt")
  local function run(moves, setup)
    vim.cmd("silent tabnew | silent tabonly")
    setup()
    local code = api.nvim_get_current_win()
    H.script({ plan = { H.plan }, step = { { delay = 40, response = H.fix } } })
    sherpa.start("fix calc")
    local s = H.idle()
    s:accept()
    moves(code)
    H.idle()
    T.eq("change_review", s.state)
    local out = vim.tbl_map(function(w)
      return vim.fs.basename(api.nvim_buf_get_name(api.nvim_win_get_buf(w)))
    end, vim.tbl_filter(nav.is_code_win, api.nvim_tabpage_list_wins(0)))
    local told = T.notes[#T.notes] and T.notes[#T.notes].msg:find("change ready", 1, true) ~= nil or false
    s:stop()
    sherpa.session = nil
    T.notes[#T.notes + 1] = { msg = "" }
    return { out, told }
  end
  local function notes()
    vim.cmd.edit("notes.txt")
  end
  T.eq({ { "calc.lua" }, false }, run(function()
    api.nvim_set_current_win(panel.log_win)
  end, notes), "into Comms")
  T.eq({ { "calc.lua" }, false }, run(function(code)
    api.nvim_set_current_win(panel.log_win)
    api.nvim_set_current_win(code)
  end, notes), "and back")
  T.eq({ { "notes.txt" }, true }, run(function(code)
    api.nvim_win_set_cursor(code, { 3, 0 })
    api.nvim_set_current_win(panel.log_win)
  end, notes), "who moved in a file is left there, also from Comms")
  T.eq({ { "calc.lua" }, false }, run(function(code)
    api.nvim_win_set_cursor(code, { 3, 0 })
  end, dashboard), "a dashboard is no place to be left at")
  -- With two files the one used last is the one that changes.
  T.eq({ { "notes.txt", "calc.lua" }, false }, run(function() end, function()
    notes()
    vim.cmd("rightbelow vsplit other.txt")
  end))
  T.eq({ { "notes.txt", "other.txt" }, true }, run(function()
    vim.cmd("wincmd h")
    api.nvim_set_current_win(panel.log_win)
  end, function()
    notes()
    vim.cmd("rightbelow vsplit other.txt")
  end), "going to the other file is moving")
end)

T.test("nav: explore mode never follows", function()
  local dir = H.fixture()
  vim.fn.writefile({ "one" }, dir .. "/notes.txt")
  vim.cmd.edit("notes.txt")
  local win, notes = api.nvim_get_current_win(), api.nvim_get_current_buf()
  H.script({ plan = { H.plan }, step = { H.fix } })
  sherpa.start("fix calc")
  local s = H.idle()
  sherpa.follow("off")
  s:accept()
  H.idle()
  T.eq(notes, api.nvim_win_get_buf(win))
  T.eq(" Follow: off (explore)", panel.foot_lines()[1])
end)

T.test("nav: open the file of a change from the log and jump back", function()
  local dir = H.fixture()
  vim.fn.writefile({ "one" }, dir .. "/notes.txt")
  vim.cmd.edit("notes.txt")
  local win, notes = api.nvim_get_current_win(), api.nvim_get_current_buf()
  H.to_change({ plan = { H.plan }, step = { H.fix } }, { follow = false })
  local row
  for i, l in ipairs(H.log_buffer()) do
    if l:find("not applied yet: Fix add (calc.lua:4)", 1, true) then
      row = i
    end
  end
  T.ok(row, "the change is named in the log")
  api.nvim_set_current_win(panel.log_win)
  api.nvim_win_set_cursor(panel.log_win, { row, 0 })
  keys("<CR>")
  T.eq(win, api.nvim_get_current_win())
  T.eq(dir .. "/calc.lua", vim.uv.fs_realpath(api.nvim_buf_get_name(0)))
  sherpa.back()
  T.eq(notes, api.nvim_win_get_buf(win))
end)

T.test("ui: goal prompt, decision prompt and ask prompt through real keys", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local win = api.nvim_get_current_win()
  local decision = { type = "decision", question = "Style?", options = { { label = "A" }, { label = "B" } }, recommended = 1 }
  local calls = H.script({
    plan = { decision, H.plan },
    step = { H.fix },
    ask = { { type = "answer", text = "sure" } },
  })
  sherpa.start()
  T.ok(api.nvim_win_get_config(0).relative ~= "", "goal prompt is a float")
  keys("ifix the calc<CR>")
  T.eq(win, api.nvim_get_current_win(), "prompt closes back to the editor")
  local s = H.idle()
  T.eq("fix the calc", s.goal)
  T.eq("decision", s.state)

  sherpa.decide()
  T.ok(api.nvim_win_get_config(0).relative ~= "")
  keys("q")
  T.eq("decision", s.state, "closing the prompt keeps the decision pending")
  sherpa.decide()
  keys("2")
  H.call(calls, 2)
  T.eq("B", s.decisions[1].answer)

  s:accept()
  H.idle()
  api.nvim_win_set_cursor(win, { 3, 0 })
  sherpa.ask()
  keys("iwhy?<CR>")
  H.call(calls, 4)
  T.eq("ask", calls[4].kind)
  T.ok(calls[#calls].prompt:find("Message: why?", 1, true))
  T.ok(calls[#calls].prompt:find("calc.lua line 3:\nfunction M.add(a, b)", 1, true), "context is taken before the prompt opened")
end)

T.test("chunks: jump to the next and the previous one, from anywhere", function()
  local dir = H.fixture()
  vim.g.mapleader = " "
  local text = { "local M = {}" }
  for i = 2, 120 do
    text[i] = "-- line " .. i
  end
  vim.fn.writefile(text, dir .. "/long.lua")
  vim.fn.writefile({ "notes" }, dir .. "/notes.txt")
  vim.cmd.edit("long.lua")
  local change = { type = "change", step = 1, title = "Three edits", file = "long.lua", edits = {
    { search = "-- line 5\n", replace = "-- five\n" },
    { search = "-- line 60\n", replace = "-- line 60\n-- new 1\n-- new 2\n-- new 3\n" },
    { search = "-- line 110\n-- line 111\n", replace = "" },
  } }
  local s = H.to_change({ plan = { H.plan }, step = { change } }, { mappings = { prefix = "<leader>a" } })
  local code = api.nvim_get_current_win()
  local function at(want, key, msg)
    keys(key)
    T.eq({ code, want }, { api.nvim_get_current_win(), api.nvim_win_get_cursor(0)[1] }, msg or key)
  end
  T.eq(5, api.nvim_win_get_cursor(0)[1], "it opens at the first chunk")
  at(60, " an")
  T.ok(vim.fn.winline() + 3 <= api.nvim_win_get_height(0), "the lines it adds are in view")
  at(110, " an")
  at(5, " an", "around the end")
  at(110, " ap", "and around the start")
  at(60, " ap")
  at(5, "2 an", "a count")
  api.nvim_win_set_cursor(0, { 111, 0 })
  at(110, " ap", "from inside a chunk to its start")
  at(111, "\15", "<C-o> goes back")
  sherpa.back()
  T.eq(111, api.nvim_win_get_cursor(0)[1])

  -- From the sidebar it goes on where the cursor is in the code.
  api.nvim_win_set_cursor(0, { 30, 0 })
  api.nvim_set_current_win(panel.log_win)
  at(60, " an")
  -- With another file in the window it starts at the first or the last one.
  vim.cmd.edit("notes.txt")
  at(5, " an")
  vim.cmd.edit("notes.txt")
  at(110, " ap")
  T.eq("long.lua", vim.fn.expand("%:t"))
  -- A second window on the file is the one that moves, when it is the current one.
  vim.cmd("split")
  local first = code
  code = api.nvim_get_current_win()
  at(5, " an")
  T.eq(110, api.nvim_win_get_cursor(first)[1])
  vim.cmd("close")
  code = first

  local commands = table.concat(panel.plan_lines(), "\n")
  T.ok(commands:find("<leader>an/p next/previous chunk", 1, true), commands)

  -- In edit mode the text has the edits in it, also those of the user.
  s:edit()
  api.nvim_buf_set_lines(0, 19, 20, false, { "-- mine" })
  api.nvim_win_set_cursor(0, { 1, 0 })
  at(5, " an")
  at(20, " an")
  at(61, " an")
  at(112, " an", "the line before the removed ones")
  s:finish_edit({ review = false })

  api.nvim_buf_set_lines(0, 0, 1, false, { "local N = {}" })
  s:check_stale()
  at(vim.fn.line("."), " an", "not in a stale change")
  T.ok(T.notes[#T.notes].msg:find("stale", 1, true))
  vim.cmd("silent undo")
  s:check_stale()
  s:discard()
  at(vim.fn.line("."), " an")
  T.ok(T.notes[#T.notes].msg:find("no change under review", 1, true))
end)

T.test("chunks: lines that go above the first one are in view after a jump", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local change = { type = "change", step = 1, title = "Header", file = "calc.lua", edits = {
    { search = "local M = {}\n", replace = "-- one\n-- two\nlocal M = {}\n" },
    { search = "return M\n", replace = "return M -- end\n" },
  } }
  H.to_change({ plan = { H.plan }, step = { change } })
  vim.cmd("Sherpa next_chunk")
  T.eq(7, api.nvim_win_get_cursor(0)[1])
  vim.cmd("Sherpa next_chunk")
  local view = vim.fn.winsaveview()
  T.eq({ 1, 1, 2 }, { view.lnum, view.topline, view.topfill })
end)

T.test("mappings: defaults under the prefix, existing keys are never replaced", function()
  H.fixture()
  vim.g.mapleader = " "
  vim.keymap.set("n", "<leader>ad", "<Nop>", { desc = "mine" })
  H.script({ plan = { H.plan }, step = { H.fix, { type = "done" } } }, { mappings = { prefix = "<leader>a" } })
  T.eq("mine", vim.fn.maparg("<leader>ad", "n", false, true).desc)
  T.eq({ "n <leader>ad" }, sherpa.skipped_mappings)
  T.ok(vim.fn.maparg("<leader>aa", "n"):find("Sherpa accept", 1, true))
  T.ok(vim.fn.maparg("<leader>aq", "x"):find("Sherpa ask", 1, true))
  T.ok(vim.fn.maparg("<leader>ax", "n"):find("Sherpa exit", 1, true))
  T.ok(vim.fn.maparg("<leader>ac", "n"):find("Sherpa cancel", 1, true))
  for _, k in ipairs({ "f", "b", "o", "t", "r" }) do
    T.eq("", vim.fn.maparg("<leader>a" .. k, "n"), "no default mapping for " .. k)
  end

  vim.cmd.edit("calc.lua")
  vim.cmd("Sherpa start fix calc")
  local s = H.idle()
  keys(" aa")
  H.idle()
  T.eq("change_review", s.state)
  keys(" aa")
  H.idle()
  T.eq("done", s.state)
  vim.keymap.del("n", "<leader>ad")
end)

T.test("mappings: visual ask sends the selection", function()
  H.fixture()
  vim.g.mapleader = " "
  local calls = H.script({ plan = { H.plan }, ask = { { type = "answer", text = "ok" } } }, { mappings = { prefix = "<leader>a" } })
  vim.cmd.edit("calc.lua")
  vim.cmd("Sherpa start fix calc")
  H.idle()
  api.nvim_win_set_cursor(0, { 3, 0 })
  keys("Vjj aq")
  T.ok(api.nvim_win_get_config(0).relative ~= "", "ask prompt opened")
  keys("iexplain<CR>")
  H.call(calls, 2)
  T.ok(calls[#calls].prompt:find("calc.lua lines 3 to 5:", 1, true))
end)

T.test("command: completion and guards without a session", function()
  T.ok(vim.tbl_contains(vim.fn.getcompletion("Sherpa a", "cmdline"), "accept"))
  T.ok(vim.tbl_contains(vim.fn.getcompletion("Sherpa ", "cmdline"), "replan"))
  vim.cmd("Sherpa accept")
  T.ok(T.notes[#T.notes].msg:find("no active session", 1, true))
end)

T.test("demo: the built-in fake script runs a whole session", function()
  local dir = H.fixture()
  sherpa.setup({ provider = "fake", mappings = false, providers = { fake = { format = "fake", delay = 0 } } })
  require("sherpa.config").options.providers.fake.script = function(req)
    local step = require("sherpa.provider.demo")(req)
    step.delay = 0
    return step
  end
  sherpa.start("demo")
  local s = H.idle()
  s:decide(2)
  H.idle()
  s:accept()
  H.idle()
  s:revise("add a header")
  H.idle()
  s:accept()
  H.idle()
  sherpa.ask("what next?")
  H.idle()
  T.eq({ 1, 2 }, { panel.current_step(s) }, "the task takes a second change")
  s:accept()
  H.idle()
  T.eq("done", s.state)
  local text = table.concat(H.read(dir .. "/sherpa_demo/greet.lua"), "\n")
  T.ok(text:find("-- Revised as requested: add a header", 1, true))
  T.ok(text:find('"Goodbye, " .. name .. "!"', 1, true), "the decision shaped the code")
end)

T.test("notify: what does not fit on the command line of a stock Neovim is cut, for a plugin it is not", function()
  local util = require("sherpa.util")
  vim.o.columns = 80
  local room = vim.v.echospace
  T.ok(room < 80)
  T.eq("short", util.fit("short"))
  T.eq(("x"):rep(room), util.fit(("x"):rep(room)))
  T.eq(("x"):rep(room - 1) .. "…", util.fit(("x"):rep(room + 1)))
  T.eq("first…", util.fit("first\nsecond"))
  T.ok(vim.fn.strdisplaywidth(util.fit(("名"):rep(80))) <= room, "by cells and not by characters")

  local long = "Agent: change ready in " .. ("deep/"):rep(20) .. "calc.lua"
  util.notify(long)
  T.eq(long, T.notes[#T.notes].msg, "somebody else shows it")
  local before, echo, said = vim.notify, vim.api.nvim_echo, nil
  vim.notify = T.stock_notify
  vim.api.nvim_echo = function(chunks)
    said = chunks[1][1]
  end
  local ok, err = pcall(util.notify, long, vim.log.levels.INFO)
  vim.notify, vim.api.nvim_echo = before, echo
  T.ok(ok, err)
  T.eq(util.fit(long), said, "Neovim itself shows it")
end)
