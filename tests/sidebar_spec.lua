local H = require("helpers")
local sherpa = require("sherpa")
local nav = require("sherpa.nav")
local panel = require("sherpa.panel")
local api = vim.api

local function keys(k)
  api.nvim_feedkeys(api.nvim_replace_termcodes(k, true, false, true), "x", false)
end

local function plan_text()
  return table.concat(panel.plan_lines(), "\n")
end

local function status()
  return H.title(panel.plan_win)
end

local function resize(width)
  api.nvim_win_set_width(panel.log_win, width)
  vim.cmd("doautocmd WinResized")
end

--- 1-based line of the summary buffer that is exactly `text`.
local function row_of(text)
  for i, l in ipairs(panel.plan_lines()) do
    if l == text then
      return i
    end
  end
  error("no summary line: " .. text)
end

T.test("sidebar: full height split on the right, the Comms log on the top half", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local win = api.nvim_get_current_win()
  local s = H.to_change({ plan = { H.plan }, step = { H.fix } })
  T.ok(panel.is_open())
  T.eq(win, api.nvim_get_current_win(), "opening never takes focus")
  local code, log, plan = api.nvim_win_get_position(win), api.nvim_win_get_position(panel.log_win), api.nvim_win_get_position(panel.plan_win)
  T.eq(0, code[2], "code is on the left")
  T.ok(log[2] > code[2], "the sidebar is on the right")
  T.eq(log[2], plan[2], "both windows share the sidebar column")
  T.eq(0, log[1], "the Comms log is at the top")
  T.ok(log[1] < plan[1], "and Status is below it")
  local log_h, plan_h = api.nvim_win_get_height(panel.log_win), api.nvim_win_get_height(panel.plan_win)
  T.eq(api.nvim_win_get_height(win), plan_h + log_h + 1, "the sidebar runs the full height")
  T.eq(math.floor((log_h + plan_h) / 2), log_h, "the log gets half of it")
  T.eq(require("sherpa.config").options.panel.width, api.nvim_win_get_width(panel.log_win))
  T.ok(api.nvim_win_get_width(win) > api.nvim_win_get_width(panel.log_win), "the code keeps more room")
  T.ok(vim.wo[panel.log_win].winbar:find(" Comms ", 1, true), "the log is titled Comms")
  T.eq(nil, vim.wo[panel.log_win].winbar:find("Activity", 1, true))

  -- Top down: the live state in the title, the step, the planned tasks, the commands.
  local lines = panel.plan_lines()
  T.ok(#lines <= plan_h - 1, "everything is visible")
  T.eq("─ Status  ■ waiting for you: review the change", status())
  T.eq({ " Step 1 of 2", "", " Planned Tasks", " ▶ 1. Fix add", " ○ 2. Document add", "" }, vim.list_slice(lines, 1, 6))
  T.eq(7, row_of(" Sherpa Commands"))
  T.ok(lines[8]:find("accept", 1, true), "the commands are right under their heading")
  for _, gone in ipairs({ "Progress", "|||", "fix calc", "calc.lua", "Change under review", "waiting for you" }) do
    T.eq(nil, plan_text():find(gone, 1, true), "not in the section: " .. gone)
  end

  api.nvim_set_current_win(panel.plan_win)
  T.eq(win, nav.editor_win(), "sidebar windows are never used to show code")
  sherpa.goto_change()
  T.eq(win, api.nvim_get_current_win())
  sherpa.panel()
  T.eq(false, panel.is_open())
  T.eq(1, #api.nvim_tabpage_list_wins(0))
  sherpa.panel()
  T.ok(panel.is_open())
  T.eq(win, api.nvim_get_current_win(), "toggling keeps focus")
  T.eq(log_h, api.nvim_win_get_height(panel.log_win), "and the heights")
  local _ = s
end)

T.test("sidebar: the bottom layout is still available", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local win = api.nvim_get_current_win()
  H.to_change({ plan = { H.plan }, step = { H.fix } }, { panel = { position = "bottom" } })
  T.ok(api.nvim_win_get_position(panel.log_win)[1] > api.nvim_win_get_position(win)[1], "panel is below the editor")
  T.eq(api.nvim_win_get_position(panel.log_win)[1], api.nvim_win_get_position(panel.plan_win)[1])
  T.eq(require("sherpa.config").options.panel.height, api.nvim_win_get_height(panel.log_win))
  T.ok(plan_text():find("Step 1 of 2", 1, true))
  T.ok(status():find("Status  ■ waiting for you", 1, true))
  T.ok(row_of(" Planned Tasks") < row_of(" Sherpa Commands"))
end)

T.test("status: the live state is in the title and counts while the agent works", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  H.script({ plan = { { delay = 1300, response = H.plan } }, step = { H.fix } })
  sherpa.start("fix calc")
  local s = H.session()
  T.eq("─ Status  ● planning (0s)", status())
  T.eq({ "", " Sherpa Commands" }, vim.list_slice(panel.plan_lines(), 1, 2), "nothing is said about a missing plan")
  s.busy.started = s.busy.started - 21000
  T.wait(function()
    return status() == "─ Status  ● planning (22s)"
  end, "the timer to redraw the title")
  H.idle()
  T.eq("─ Status  ■ waiting for you: review the plan", status())
  s:warn("100% %#ErrorMsg# is only text")
  local real = panel.status
  panel.status = function()
    return "50% %#ErrorMsg#x", "SherpaBusy"
  end
  panel.paint()
  panel.status = real
  T.eq("─ Status  50% %#ErrorMsg#x", status(), "text is never read as statusline items")
end)

T.test("tasks: the proposed plan is task 0 only while it waits for acceptance", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local zero = " ○ 0. Proposed plan, waiting for user acceptance"
  local plan3 = { type = "plan", summary = "Longer.", steps = { { title = "Rename add" }, { title = "Add sub" }, { title = "Add mul" } } }
  H.script({
    plan = { H.plan, { delay = 60, response = H.plan } },
    step = { H.fix, H.fix, H.doc, { type = "done" } },
    replan = { plan3 },
    ask = { { delay = 60, response = { type = "answer", text = "because" } } },
  })
  sherpa.start("fix calc")
  T.eq(nil, plan_text():find("Planned Tasks", 1, true), "no heading without tasks")
  local s = H.idle()
  local want = { "", " Planned Tasks", zero, " ○ 1. Fix add", " ○ 2. Document add", "", " Sherpa Commands" }
  T.eq(want, vim.list_slice(panel.plan_lines(), 1, 7))
  T.eq(nil, plan_text():find("Step ", 1, true), "no current step yet")
  s:ask("why?")
  T.ok(s.busy and plan_text():find(zero, 1, true), "a question leaves the plan up for acceptance")
  H.idle()
  s:revise("shorter")
  T.eq(nil, plan_text():find(zero, 1, true), "a plan that is being revised is not")
  H.idle()
  T.ok(plan_text():find(zero, 1, true), "the revised one is")

  s:accept()
  T.eq(nil, plan_text():find("0. ", 1, true), "gone as soon as it is accepted")
  H.idle()
  T.ok(plan_text():find(" Step 1 of 2", 1, true))
  T.ok(plan_text():find("▶ 1. Fix add", 1, true), "the current task is marked")
  T.eq({ 0, 2 }, { panel.progress(s) }, "nothing is completed yet")
  s:discard()
  T.eq({ 1, 2 }, { panel.current_step(s) }, "discarding stays on the step")
  s:next()
  H.idle()
  s:accept()
  T.eq({ 1, 2 }, { panel.progress(s) })
  T.eq({ 2, 2 }, { panel.current_step(s) }, "accepting a completed step moves on to the next")
  H.idle()

  s:replan("more steps")
  H.idle()
  want = { "", " Planned Tasks", zero, " ✓ 1. Fix add", " ○ 2. Rename add", " ○ 3. Add sub", " ○ 4. Add mul" }
  T.eq(want, vim.list_slice(panel.plan_lines(), 1, 7), "a revised plan keeps what is done")
  for _ = 1, 3 do
    s:accept()
    H.idle()
  end
  T.eq("done", s.state)
  T.eq("─ Status  ■ done", status())
  T.ok(plan_text():find("All 4 steps done", 1, true))
  T.eq(nil, plan_text():find("0. ", 1, true))
end)

T.test("tasks: a long plan is listed whole for review, then around the current task", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local long = vim.deepcopy(H.plan)
  long.steps = {}
  for i = 1, 30 do
    long.steps[i] = { title = "Task title " .. i }
  end
  local tenth = vim.deepcopy(H.fix)
  tenth.step = 10
  H.script({ plan = { long }, step = { tenth } })
  sherpa.start("fix calc")
  local s = H.idle()
  for i = 1, 30 do
    row_of(string.format(" ○ %d. Task title %d", i, i))
  end
  local plan_h, log_h = api.nvim_win_get_height(panel.plan_win), api.nvim_win_get_height(panel.log_win)
  T.ok(plan_h > log_h, "the tasks get more room while they are reviewed")
  T.ok(log_h >= math.floor((plan_h + log_h) / 3), "and the log keeps a third")
  T.eq(1, row_of(" Sherpa Commands"), "a list that has to scroll goes below the commands")
  row_of(" Planned Tasks  (30, scroll to see all)")
  resize(24)
  local text = plan_text():gsub("%s+", " ")
  T.ok(text:find("○ 0. Proposed plan, waiting for user acceptance", 1, true), "task 0 wraps instead of being cut")
  resize(56)
  s:accept()
  H.idle()
  plan_h, log_h = api.nvim_win_get_height(panel.plan_win), api.nvim_win_get_height(panel.log_win)
  T.eq(math.floor((plan_h + log_h) / 2), log_h, "back to halves after that")
  T.ok(#panel.plan_lines() <= plan_h - 1, "and everything is visible")
  T.ok(plan_text():find("… 8 earlier", 1, true) and plan_text():find("▶ 10. Task title 10", 1, true))
  T.ok(plan_text():find("… %d+ more"))
end)

T.test("progress: a step that is not complete yet does not count", function()
  H.fixture()
  local part = vim.deepcopy(H.fix)
  part.step_complete = false
  local s = H.to_change({ plan = { H.plan }, step = { part, H.doc } })
  s:accept()
  T.eq({ 0, 2 }, { panel.progress(s) })
  T.eq({ 1, 2 }, { panel.current_step(s) })
  T.ok(plan_text():find("▶ 1. Fix add", 1, true))
  H.idle()
end)

T.test("sidebar: resizing and narrow widths keep the summary inside the window", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local long = vim.deepcopy(H.plan)
  long.steps = {}
  for i = 1, 25 do
    long.steps[i] = { title = "A fairly long step title number " .. i .. " that will not fit a narrow sidebar" }
  end
  local s = H.to_change({ plan = { long }, step = { H.fix } })
  local room = api.nvim_win_get_height(panel.plan_win) + api.nvim_win_get_height(panel.log_win)
  for _, width in ipairs({ 70, 40, 24, 12, 56 }) do
    resize(width)
    T.eq(width, api.nvim_win_get_width(panel.plan_win))
    for _, l in ipairs(panel.plan_lines()) do
      T.ok(vim.fn.strdisplaywidth(l) <= width - 1, string.format("width %d: %q does not fit", width, l))
    end
    T.ok(vim.fn.strdisplaywidth(status()) <= width, "the title fits at width " .. width)
    T.ok(status():find("Status", 1, true), "and still says what it is")
    T.eq(math.floor(room / 2), api.nvim_win_get_height(panel.log_win), "the log keeps half at width " .. width)
    T.ok(#panel.plan_lines() <= api.nvim_win_get_height(panel.plan_win) - 1, "nothing is cut off at width " .. width)
  end
  T.ok(plan_text():find("… %d+ more"), "a long plan is summarised around the current step")
  T.eq(nil, plan_text():find("25. A fairly", 1, true))

  resize(33)
  sherpa.panel()
  sherpa.panel()
  T.eq(33, api.nvim_win_get_width(panel.log_win), "the chosen width survives a toggle")
  local _ = s
end)

T.test("sidebar: a short terminal gets a compact summary and keeps room for the log", function()
  H.fixture()
  panel.width = 33 -- narrow, so the commands take several rows
  vim.cmd.edit("calc.lua")
  local s = H.to_change({ plan = { H.plan }, step = { H.fix } })
  local full = #panel.plan_lines()
  vim.o.lines = 17
  vim.cmd("silent tabnew | silent tabonly")
  panel.close()
  panel.open()
  local plan, log = api.nvim_win_get_height(panel.plan_win), api.nvim_win_get_height(panel.log_win)
  T.ok(#panel.plan_lines() < full, "less is shown")
  T.ok(#panel.plan_lines() <= plan - 1, "and all of it is visible")
  T.ok(log >= 3, "the log keeps some rows")
  local text = plan_text()
  T.ok(status():find("waiting for you", 1, true), "the state stays")
  T.ok(text:find("▶ 1. Fix add", 1, true), "the current step stays")
  T.eq(row_of(" Sherpa Commands") + 1, row_of(panel.plan_lines()[#panel.plan_lines() - 2]), "the commands stay under their heading")
  T.ok(text:find("accept", 1, true))
  T.eq(nil, text:find("2. Document add", 1, true))

  vim.o.lines = 11
  vim.cmd("silent tabnew | silent tabonly")
  panel.close()
  panel.open()
  T.ok(api.nvim_win_get_height(panel.log_win) >= 3, "a tiny terminal still shows the log")
  T.ok(api.nvim_win_get_height(panel.plan_win) >= 2)
  T.ok(status():find("waiting for you", 1, true))
  T.eq({ " Planned Tasks", " ▶ 1. Fix add" }, vim.list_slice(panel.plan_lines(), 1, 2), "with the essentials first")
  local _ = s
end)

T.test("activity: focus with :Sherpa activity or window motions, easy return", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local win = api.nvim_get_current_win()
  H.to_change({ plan = { H.plan }, step = { H.fix } })
  vim.cmd("Sherpa activity")
  T.eq(panel.log_win, api.nvim_get_current_win())
  vim.cmd("Sherpa activity")
  T.eq(win, api.nvim_get_current_win(), "the same command returns")
  vim.cmd("Sherpa activity")
  keys("q")
  T.eq(win, api.nvim_get_current_win(), "q returns")
  T.ok(panel.is_open(), "and the sidebar stays open")
  vim.cmd("wincmd l")
  T.ok(vim.tbl_contains({ panel.log_win, panel.plan_win }, api.nvim_get_current_win()), "native window motions reach it")
  vim.cmd("wincmd k")
  T.eq(panel.log_win, api.nvim_get_current_win(), "the log is the upper window")
  vim.cmd("wincmd j")
  T.eq(panel.plan_win, api.nvim_get_current_win())
  vim.cmd("wincmd h")
  T.eq(win, api.nvim_get_current_win())
  sherpa.panel()
  vim.cmd("Sherpa activity")
  T.eq(panel.log_win, api.nvim_get_current_win(), "it opens the sidebar when it was hidden")
end)

T.test("activity: full history scrolls, updates keep the reader's place", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local s = H.to_change({ plan = { H.plan }, step = { H.fix } })
  local reply = {}
  for i = 1, 60 do
    reply[i] = "reply line " .. i .. " " .. string.rep("long wrapped text ", 6)
  end
  s:log("agent", table.concat(reply, "\n"))
  local total = api.nvim_buf_line_count(panel.log_buf)
  T.eq(total, api.nvim_win_get_cursor(panel.log_win)[1], "an unfocused log follows new output")
  T.eq(true, vim.wo[panel.log_win].wrap, "long replies wrap")
  T.eq(true, vim.wo[panel.log_win].breakindent)
  T.ok(H.log():find("reply line 1 ", 1, true) and H.log():find("reply line 60 ", 1, true), "nothing is cut from the history")

  sherpa.activity()
  keys("gg")
  T.eq(1, api.nvim_win_get_cursor(0)[1], "normal motions scroll the whole history")
  keys("12j")
  vim.cmd("normal! zt")
  local view = vim.fn.winsaveview()
  s:log("agent", "something new")
  s:log("system", "Paused.")
  s:refresh()
  local now = vim.fn.winsaveview()
  T.eq({ view.lnum, view.topline }, { now.lnum, now.topline }, "new output does not move a reader who scrolled back")
  T.eq(true, panel.unseen)
  T.ok(vim.wo[panel.log_win].winbar:find("new below (G)", 1, true), "but they are told there is more")

  -- A height change puts the halves back without moving the reader or the focus.
  local log_h = api.nvim_win_get_height(panel.log_win)
  vim.cmd("doautocmd CursorMoved")
  api.nvim_win_set_height(panel.log_win, 4)
  T.ok(api.nvim_win_get_height(panel.log_win) ~= log_h)
  vim.cmd("doautocmd WinResized")
  T.eq(log_h, api.nvim_win_get_height(panel.log_win), "the log is back to half")
  now = vim.fn.winsaveview()
  T.eq({ view.lnum, view.topline }, { now.lnum, now.topline }, "resizing keeps the reader's place")
  T.eq(panel.log_win, api.nvim_get_current_win(), "and the focus")

  keys("q")
  s:log("agent", "more while reading the code")
  T.eq(view.lnum, api.nvim_win_get_cursor(panel.log_win)[1], "the place is kept after leaving the window too")

  sherpa.activity()
  keys("G")
  vim.cmd("doautocmd CursorMoved")
  T.eq(false, panel.unseen, "going to the end resumes following")
  s:log("agent", "latest")
  T.eq(api.nvim_buf_line_count(panel.log_buf), api.nvim_win_get_cursor(panel.log_win)[1])
end)

T.test("activity: step headers, spacing and dividers", function()
  H.fixture()
  local s = H.to_change({ plan = { H.plan }, step = { H.fix, H.doc }, ask = { { type = "answer", text = "because" } } })
  sherpa.ask("why?")
  H.idle()
  s:accept()
  H.idle()
  local lines = panel.log_lines()
  local function at(text)
    for i, l in ipairs(lines) do
      if l == text then
        return i
      end
    end
    error("no log line: " .. text)
  end
  local rules = {}
  for _, m in ipairs(api.nvim_buf_get_extmarks(panel.log_buf, panel.ns, 0, -1, { details = true })) do
    if m[4].virt_text and m[4].virt_text[1][2] == "SherpaDivider" then
      rules[m[2] + 1] = true
    end
  end
  for _, header in ipairs({ "Step 1/2  Fix add", "Step 2/2  Document add" }) do
    local i = at(header)
    T.eq("", lines[i - 1], "blank line above " .. header)
    T.ok(rules[i + 1], "a divider under " .. header)
    T.eq("", lines[i + 1])
  end
  T.eq({ "", "You" }, { lines[at("  why?") - 2], lines[at("  why?") - 1] }, "questions are set apart under the speaker")
  T.eq({ "", "Agent" }, { lines[at("  because") - 2], lines[at("  because") - 1] }, "and so are answers")
  local proposed = at("  Plan proposed: Fix add and document it.")
  T.eq("  Review the plan, then accept it or ask for a revision.", lines[proposed + 1], "the summary and the prompt are kept")
  T.eq(nil, H.log():find("1. Fix add", 1, true), "the tasks are only listed under Planned Tasks")
end)

T.test("activity: a plan is an ordinary message, without a header or a divider", function()
  H.fixture()
  H.script({ plan = { H.plan }, replan = { H.plan } })
  sherpa.start("fix calc")
  local s = H.idle()
  s:revise("shorter")
  H.idle()
  s:replan("other order")
  H.idle()
  local plan = { "", "Agent", "  Plan proposed: Fix add and document it.", "  Review the plan, then accept it or ask for a revision." }
  local want = { "You", "  Goal: fix calc", "", "Agent", "  Got it. Working on a plan for the calc fix." }
  vim.list_extend(want, plan)
  vim.list_extend(want, { "", "You", "  Revise the plan: shorter" })
  vim.list_extend(want, plan)
  vim.list_extend(want, { "", "You", "  Replan: other order" })
  vim.list_extend(want, plan)
  T.eq(want, panel.log_lines())
  for _, m in ipairs(api.nvim_buf_get_extmarks(panel.log_buf, panel.ns, 0, -1, { details = true })) do
    T.eq(nil, m[4].virt_text, "no divider")
  end
  T.ok(row_of(" Planned Tasks"), "the tasks stay in the lower window")
end)

T.test("prompts: completion and ghost text are off in every Sherpa prompt, and only there", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local code = api.nvim_get_current_buf()
  local decision = { type = "decision", question = "Style?", options = { { label = "A" }, { label = "B" } } }
  local s = H.to_change({ plan = { H.plan }, step = { decision, H.fix }, ask = { { type = "answer", text = "ok" } } })
  local function check(open, name)
    open()
    T.ok(api.nvim_win_get_config(0).relative ~= "", name .. " prompt opened")
    local b = api.nvim_get_current_buf()
    T.eq(false, vim.b[b].completion, name .. ": blink.cmp is told to stay out")
    T.eq(true, vim.b[b].minicompletion_disable, name)
    T.eq(false, vim.b[b].copilot_enabled, name)
    T.eq("", vim.bo[b].omnifunc, name)
    T.eq("", vim.bo[b].complete, name)
    T.eq("sherpa_prompt", vim.bo[b].filetype, name)
    keys("<Esc>")
    vim.wait(10)
  end
  check(sherpa.ask, "ask")
  check(function()
    sherpa.decide()
    keys("c")
    vim.wait(20)
  end, "custom decision answer")
  s:decide(1)
  H.idle()
  check(sherpa.revise, "revise")
  check(sherpa.replan, "replan")
  s:stop()
  check(sherpa.start, "goal")
  T.eq(nil, vim.b[code].completion, "the code buffer is not touched")
end)

T.test("bindings: one key moves forward, and no hints for removed keys", function()
  H.fixture()
  vim.g.mapleader = " "
  local decision = { type = "decision", question = "Style?", options = { { label = "A" }, { label = "B" } } }
  local calls = H.script(
    { plan = { H.plan }, step = { decision, { error = "boom" }, H.fix } },
    { mappings = { prefix = "<leader>a" } }
  )
  sherpa.start("fix calc")
  local s = H.idle()
  T.ok(plan_text():find("<leader>aa accept plan", 1, true))
  T.ok(plan_text():find("<leader>ax exit", 1, true))
  keys(" aa")
  H.idle()
  T.eq("decision", s.state)
  T.ok(plan_text():find("<leader>aa choose an option", 1, true))
  keys(" aa")
  T.ok(api.nvim_win_get_config(0).relative ~= "", "the same key opens the decision")
  keys("2")
  H.call(calls, 3)
  T.eq("held", s.state)
  T.ok(plan_text():find("<leader>aa continue", 1, true))
  keys(" aa")
  H.call(calls, 4)
  T.eq("change_review", s.state)
  local text = plan_text()
  for _, gone in ipairs({ "show", "back", "replan", "<leader>af", "<leader>ab", "<leader>ap" }) do
    T.eq(nil, text:find(gone, 1, true), "no hint for " .. gone)
  end
  T.ok(vim.tbl_contains(vim.fn.getcompletion("Sherpa ", "cmdline"), "replan"), "the commands are still there")
end)

T.test("labels: the panel is Comms, the assistant Agent, and Sherpa is only in commands and user text", function()
  H.fixture()
  vim.g.mapleader = " "
  vim.cmd.edit("calc.lua")
  local decision = { type = "decision", question = "Style?", options = { { label = "A" }, { label = "B" } } }
  H.script(
    { plan = { H.plan }, step = { decision, H.fix }, ask = { { type = "answer", text = "sure" } }, revise = { { error = "boom" } } },
    { mappings = { prefix = "<leader>a" } }
  )
  local seen = {}
  local function float(open, want)
    open()
    local cfg = api.nvim_win_get_config(0)
    T.eq(" " .. want .. " ", cfg.title[1][1])
    vim.list_extend(seen, api.nvim_buf_get_lines(0, 0, -1, false))
    keys("<Esc>")
    vim.wait(10)
  end
  float(sherpa.start, "Agent: what do you want to build or change?")
  sherpa.start("teach Sherpa to add")
  local s = H.idle()
  T.eq("─ Comms", H.title(panel.log_win))
  float(sherpa.revise, "Agent: what should change?")
  float(sherpa.replan, "Agent: why replan? (may be empty)")
  float(sherpa.ask, "Ask Agent about calc.lua:1")
  float(function()
    sherpa.ask(nil, false)
  end, "Ask Agent")
  float(sherpa.exit, "Exit this Agent session?")
  s:accept()
  H.idle()
  float(sherpa.decide, "Agent needs a decision")
  s:decide(1)
  H.idle()
  s:ask("why?")
  H.idle()
  s:revise("smaller")
  H.idle()
  s:edit()
  vim.cmd("write")
  s:edit()
  T.ok(H.log():find("Goal: teach Sherpa to add", 1, true), "user text is never rewritten")
  vim.list_extend(seen, panel.log_lines())
  vim.list_extend(seen, panel.plan_lines())
  vim.cmd("Sherpa exit keep")
  sherpa.accept()
  for _, n in ipairs(T.notes) do
    T.ok(n.msg:find("^Agent"), "notification: " .. n.msg)
    seen[#seen + 1] = n.msg
  end
  for _, m in ipairs(api.nvim_get_keymap("n")) do
    seen[#seen + 1] = (m.lhs or ""):find("^ a") and m.desc or nil
  end
  for _, text in ipairs(seen) do
    -- The one heading that has the name on purpose.
    local rest = (text == " Sherpa Commands" and "" or text):gsub(":Sherpa", ""):gsub("teach Sherpa to add", "")
    T.eq(nil, rest:find("Sherpa", 1, true), "old label in: " .. text)
  end
end)

-- Section borders ---------------------------------------------------------------

--- What the border of a section is drawn with, read back from the window options.
local function border(win)
  local wo = vim.wo[win]
  local rule = api.nvim_eval_statusline(wo.winbar, { winid = win, use_winbar = true, highlights = true })
  local edge = api.nvim_eval_statusline(wo.statuscolumn, { winid = win, use_statuscol_lnum = 1, highlights = true })
  return {
    rule = vim.fn.strcharpart(rule.str, 0, 1),
    edge = edge.str,
    group = rule.highlights[1].group,
    edge_group = edge.highlights[#edge.highlights].group,
    sep = wo.winhighlight:match("WinSeparator:(%w+)"),
    eob = wo.winhighlight:match("EndOfBuffer:(%w+)"),
  }
end

local function is_plain(win, msg)
  T.eq({ rule = "─", edge = " ", group = "WinSeparator", edge_group = "WinSeparator", sep = "WinSeparator", eob = "WinSeparator" }, border(win), msg)
end

local function is_focused(win, group, msg)
  T.eq({ rule = "━", edge = "┃", group = group, edge_group = group, sep = group, eob = group }, border(win), msg)
end

T.test("borders: the focused section stands out and is restored on blur", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local win = api.nvim_get_current_win()
  local code = { vim.wo[win].winhighlight, vim.wo[win].statuscolumn, vim.wo[win].winbar, vim.wo[win].fillchars }
  local globals = {}
  for _, o in ipairs({ "winhighlight", "statuscolumn", "winbar", "fillchars" }) do
    globals[o] = api.nvim_get_option_value(o, { scope = "global" })
  end
  local separator = api.nvim_get_hl(0, { name = "WinSeparator" })
  H.to_change({ plan = { H.plan }, step = { H.fix } })
  local rest, accent = panel.border_groups()
  T.eq("WinSeparator", rest)
  T.ok(accent ~= rest)
  is_plain(panel.log_win, "nothing is focused")
  is_plain(panel.plan_win)

  vim.cmd("Sherpa activity")
  is_focused(panel.log_win, accent)
  is_plain(panel.plan_win, "only the focused section changes")
  vim.cmd("wincmd j")
  is_focused(panel.plan_win, accent)
  is_plain(panel.log_win, "restored on blur")
  H.session():refresh()
  is_focused(panel.plan_win, accent, "an update keeps it")

  sherpa.exit()
  is_plain(panel.plan_win, "a dialog on top has the focus")
  keys("<Esc>")
  is_focused(panel.plan_win, accent, "and gives it back")
  vim.cmd("vsplit")
  is_focused(api.nvim_get_current_win(), accent, "a copy of a section behaves the same")
  vim.cmd("wincmd h | wincmd h")
  T.eq(win, api.nvim_get_current_win())
  for _, w in ipairs(H.sherpa_wins()) do
    is_plain(w, "back in the code")
  end

  T.eq(code, { vim.wo[win].winhighlight, vim.wo[win].statuscolumn, vim.wo[win].winbar, vim.wo[win].fillchars }, "the code window is untouched")
  for o, v in pairs(globals) do
    T.eq(v, api.nvim_get_option_value(o, { scope = "global" }), "global " .. o)
  end
  T.eq(separator, api.nvim_get_hl(0, { name = "WinSeparator" }), "no colorscheme group is redefined")
end)

T.test("borders: a file opened from the sidebar does not inherit its look", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  vim.o.number = true
  local win = api.nvim_get_current_win()
  vim.wo[win].number = true
  H.to_change({ plan = { H.plan }, step = { H.fix } })
  api.nvim_set_current_win(panel.log_win)
  vim.cmd("new")
  local wo = vim.wo[api.nvim_get_current_win()]
  T.eq({ "", "", "", true }, { wo.statuscolumn, wo.winhighlight, wo.winbar, wo.number })
  vim.cmd("close")
  vim.o.number = false
end)

T.test("borders: a theme switch picks a new accent, while a section is focused", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local function theme(groups)
    vim.cmd("highlight clear")
    for name, val in pairs(groups) do
      api.nvim_set_hl(0, name, val)
    end
    vim.cmd("doautocmd ColorScheme")
  end
  H.to_change({ plan = { H.plan }, step = { H.fix } })
  api.nvim_set_current_win(panel.plan_win)
  local tgc = vim.o.termguicolors
  vim.o.termguicolors = true
  theme({ Normal = { fg = 0xeeeeee }, WinSeparator = { fg = 0x444444 }, Title = { fg = 0x00ff00 } })
  is_focused(panel.plan_win, "Title")
  theme({ Normal = { fg = 0x111111 }, WinSeparator = { fg = 0x888888 }, Title = { fg = 0x888888 }, Special = { fg = 0xaa0000 } })
  is_focused(panel.plan_win, "Special", "an accent that looks like the separator is skipped")
  theme({ Normal = { fg = 0x111111 }, WinSeparator = { fg = 0x888888 }, Title = { fg = 0x00ff00, bg = 0x222222 }, Special = { link = "Normal" }, Function = { fg = 0x0000ff } })
  is_focused(panel.plan_win, "Function", "and so are filled groups and plain text")
  api.nvim_set_hl(0, "SherpaBorderFocus", { fg = 0xff00ff })
  vim.cmd("doautocmd ColorScheme")
  is_focused(panel.plan_win, "SherpaBorderFocus", "the user can choose")
  api.nvim_set_hl(0, "SherpaBorderFocus", {})
  vim.cmd("highlight clear")
  vim.cmd("doautocmd ColorScheme")
  sherpa.activity()
  is_plain(panel.plan_win)
  vim.o.termguicolors = tgc
end)
