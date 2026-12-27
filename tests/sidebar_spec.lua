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

--- The tick bar as { accent ticks, muted ticks }, read back from its highlights.
local function bar()
  local out = { 0, 0 }
  for _, m in ipairs(api.nvim_buf_get_extmarks(panel.plan_buf, panel.ns, 0, -1, { details = true })) do
    local d = m[4]
    if d.hl_group == "SherpaProgress" then
      out[1] = d.end_col - m[3]
    elseif d.hl_group == "SherpaProgressMuted" then
      out[2] = d.end_col - m[3]
    end
  end
  return out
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

T.test("sidebar: full height split on the right, the Sherpa log on the top half", function()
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
  T.eq(0, log[1], "the Sherpa log is at the top")
  T.ok(log[1] < plan[1], "and Status is below it")
  local log_h, plan_h = api.nvim_win_get_height(panel.log_win), api.nvim_win_get_height(panel.plan_win)
  T.eq(api.nvim_win_get_height(win), plan_h + log_h + 1, "the sidebar runs the full height")
  T.eq(math.floor((log_h + plan_h) / 2), log_h, "the log gets half of it")
  T.eq(require("sherpa.config").options.panel.width, api.nvim_win_get_width(panel.log_win))
  T.ok(api.nvim_win_get_width(win) > api.nvim_win_get_width(panel.log_win), "the code keeps more room")
  T.ok(vim.wo[panel.log_win].winbar:find(" Sherpa ", 1, true), "the log is titled Sherpa")
  T.ok(vim.wo[panel.plan_win].winbar:find(" Status ", 1, true), "the summary is titled Status")
  T.eq(nil, vim.wo[panel.log_win].winbar:find("Activity", 1, true))

  -- Top down: Status, Progress and its bar, a blank row, the steps, the commands.
  local lines = panel.plan_lines()
  T.ok(#lines <= plan_h - 1, "everything is visible")
  T.eq(" ■ waiting for you: review the change", lines[1])
  T.eq(" Step 1 of 2", lines[2])
  T.eq(" fix calc", lines[3])
  local progress = row_of(" Progress")
  T.eq(math.floor(plan_h / 3 + 0.5), progress, "Status and its title take a third of the lower half")
  T.eq("", lines[progress - 1])
  T.ok(lines[progress + 1]:find("^ |+$"), "the bar is right under its label")
  T.eq({ "", " ▶ 1. Fix add", " ○ 2. Document add", "" }, vim.list_slice(lines, progress + 2, progress + 5), "a blank row, then the steps")
  T.eq(progress + 6, row_of(" Possible Commands"))
  T.ok(lines[progress + 7]:find("accept", 1, true), "the commands are right under their heading")
  T.eq(nil, plan_text():find("Change under review", 1, true), "that section is gone")
  T.eq(nil, plan_text():find("calc.lua", 1, true))
  T.eq(nil, plan_text():find("Plan ~", 1, true))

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
  T.ok(row_of(" Progress") < row_of(" Possible Commands"))
end)

T.test("progress: no plan, a plan, the current step, a revised plan, done", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local plan3 = { type = "plan", summary = "Longer.", steps = { { title = "Rename add" }, { title = "Add sub" }, { title = "Add mul" } } }
  H.script({
    plan = { { delay = 60, response = H.plan } },
    step = { H.fix, H.fix, H.doc, { type = "done" } },
    replan = { plan3 },
  })
  sherpa.start("fix calc")
  local s = H.session()
  local width = api.nvim_win_get_width(panel.plan_win) - 2
  local half = math.floor(width / 2)
  T.ok(plan_text():find("No plan yet", 1, true))
  T.eq({ 0, width }, bar(), "no plan: every tick is muted")
  T.eq({ 0, 0 }, { panel.current_step(s) })

  H.idle()
  T.ok(plan_text():find("2 steps planned  (plan not accepted yet)", 1, true))
  T.eq({ 0, width }, bar(), "a plan under review has no current step")
  s:accept()
  H.idle()
  T.eq("change_review", s.state)
  T.ok(plan_text():find(" Step 1 of 2", 1, true))
  T.ok(plan_text():find("▶ 1. Fix add", 1, true), "the current step is shown")
  T.eq({ half, width - half }, bar(), "step 1 of 2 is half way before it is accepted")
  T.eq({ 0, 2 }, { panel.progress(s) }, "nothing is completed yet")

  s:discard()
  T.eq({ half, width - half }, bar(), "discarding stays on the step")
  s:next()
  H.idle()
  s:accept()
  T.eq({ 1, 2 }, { panel.progress(s) })
  T.eq({ 2, 2 }, { panel.current_step(s) }, "accepting a completed step moves on to the next")
  T.ok(plan_text():find(" Step 2 of 2", 1, true))
  T.eq({ width, 0 }, bar(), "the last step fills the bar before it is accepted")
  H.idle()
  T.eq("change_review", s.state)
  T.eq({ width, 0 }, bar())
  T.ok(plan_text():find("waiting for you: review the change", 1, true), "Status still says it is under review")
  T.eq(nil, plan_text():find("steps done", 1, true))

  s:replan("more steps")
  H.idle()
  T.ok(plan_text():find("4 steps planned  (plan not accepted yet)", 1, true))
  T.eq({ math.floor(width / 4), width - math.floor(width / 4) }, bar(), "a revised plan keeps what is done")
  T.ok(plan_text():find("✓ 1. Fix add", 1, true))

  s:accept()
  H.idle()
  s:accept()
  H.idle()
  s:accept()
  H.idle()
  T.eq("done", s.state)
  T.ok(plan_text():find("All 4 steps done", 1, true))
  T.eq({ width, 0 }, bar(), "done: every tick is lit")
  T.eq(" Progress", panel.plan_lines()[row_of(" Progress")], "the label is always just Progress")
end)

T.test("progress: step 3 of 6 fills half the bar before it is accepted", function()
  H.fixture()
  local six = vim.deepcopy(H.plan)
  six.steps = {}
  for i = 1, 6 do
    six.steps[i] = { title = "Step title " .. i }
  end
  local third = vim.deepcopy(H.fix)
  third.step = 3
  local s = H.to_change({ plan = { six }, step = { third } })
  T.eq("change_review", s.state)
  T.eq({ 3, 6 }, { panel.current_step(s) })
  T.eq({ 0, 6 }, { panel.progress(s) })
  local width = api.nvim_win_get_width(panel.plan_win) - 2
  T.eq({ math.floor(width / 2), width - math.floor(width / 2) }, bar())
  T.ok(plan_text():find(" Step 3 of 6", 1, true))
  T.eq("", panel.plan_lines()[row_of(" Progress") + 2], "a blank row above the step list")
  T.ok(panel.plan_lines()[row_of(" Progress") + 3]:find("1. Step title 1", 1, true))
end)

T.test("progress: the active last step shows a full bar, 6 of 6 and 1 of 1", function()
  for _, total in ipairs({ 6, 1 }) do
    H.fixture()
    local plan = vim.deepcopy(H.plan)
    plan.steps = {}
    for i = 1, total do
      plan.steps[i] = { title = "Step title " .. i }
    end
    local last = vim.deepcopy(H.fix)
    last.step = total
    H.script({ plan = { plan }, step = { last, { type = "done" } } })
    sherpa.start("fix calc")
    local s = H.idle()
    local width = api.nvim_win_get_width(panel.plan_win) - 2
    T.eq({ 0, width }, bar(), "empty while no step has started, of " .. total)
    s:accept()
    H.idle()
    T.eq("change_review", s.state)
    T.eq({ total, total }, { panel.current_step(s) })
    T.eq({ width, 0 }, bar(), "full before acceptance on step " .. total .. " of " .. total)
    T.ok(plan_text():find(string.format(" Step %d of %d", total, total), 1, true))
    T.ok(plan_text():find("waiting for you: review the change", 1, true), "Status says review, not done")
    s:accept()
    H.idle()
    T.eq("done", s.state)
    T.eq({ width, 0 }, bar())
    T.ok(plan_text():find(" ■ done", 1, true), "and done once it is")
    s:stop()
    panel.close()
  end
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
  for i = 1, 9 do
    long.steps[i] = { title = "A fairly long step title number " .. i .. " that will not fit a narrow sidebar" }
  end
  local s = H.to_change({ plan = { long }, step = { H.fix } })
  local room = api.nvim_win_get_height(panel.plan_win) + api.nvim_win_get_height(panel.log_win)
  for _, width in ipairs({ 70, 40, 24, 12, 56 }) do
    resize(width)
    T.eq(width, api.nvim_win_get_width(panel.plan_win))
    for _, l in ipairs(panel.plan_lines()) do
      T.ok(vim.fn.strdisplaywidth(l) <= width, string.format("width %d: %q does not fit", width, l))
    end
    local b = bar()
    T.eq(math.max(4, width - 2), b[1] + b[2], "the bar follows the width")
    T.eq(math.floor(room / 2), api.nvim_win_get_height(panel.log_win), "the log keeps half at width " .. width)
    T.ok(#panel.plan_lines() <= api.nvim_win_get_height(panel.plan_win) - 1, "nothing is cut off at width " .. width)
  end
  T.ok(plan_text():find("… 5 more", 1, true), "a long plan is summarised around the current step")
  T.eq(nil, plan_text():find("9. A fairly", 1, true))

  resize(33)
  sherpa.panel()
  sherpa.panel()
  T.eq(33, api.nvim_win_get_width(panel.log_win), "the chosen width survives a toggle")
  local _ = s
end)

T.test("sidebar: a long goal wraps inside Status and never pushes Progress down", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  H.script({ plan = { H.plan }, step = { H.fix } })
  sherpa.start(string.rep("make the calculator correct and documented ", 12))
  H.idle()
  local plan_h = api.nvim_win_get_height(panel.plan_win)
  T.eq(math.floor(plan_h / 3 + 0.5), row_of(" Progress"))
  local lines = panel.plan_lines()
  T.ok(lines[3]:find("make the calculator", 1, true) and lines[4]:find("%S"), "the goal takes several rows")
  T.ok(plan_text():find("…", 1, true), "and is cut when it is longer than Status")
  T.ok(#lines <= plan_h - 1)
end)

T.test("sidebar: a short terminal gets a compact summary and keeps room for the log", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local s = H.to_change({ plan = { H.plan }, step = { H.fix } })
  local full = #panel.plan_lines()
  vim.o.lines = 20
  vim.cmd("silent tabnew | silent tabonly")
  panel.close()
  panel.open()
  local plan, log = api.nvim_win_get_height(panel.plan_win), api.nvim_win_get_height(panel.log_win)
  T.ok(#panel.plan_lines() < full, "less is shown")
  T.ok(#panel.plan_lines() <= plan - 1, "and all of it is visible")
  T.ok(log >= 3, "the log keeps some rows")
  local text = plan_text()
  T.ok(text:find("waiting for you", 1, true), "the state stays")
  T.ok(text:find(" Progress", 1, true), "progress stays")
  T.ok(text:find("▶ 1. Fix add", 1, true), "the current step stays")
  T.eq(row_of(" Possible Commands") + 1, row_of(panel.plan_lines()[#panel.plan_lines() - 2]), "the commands stay under their heading")
  T.ok(text:find("accept", 1, true))
  T.eq(nil, text:find("2. Document add", 1, true))

  vim.o.lines = 11
  vim.cmd("silent tabnew | silent tabonly")
  panel.close()
  panel.open()
  T.ok(api.nvim_win_get_height(panel.log_win) >= 3, "a tiny terminal still shows the log")
  T.ok(api.nvim_win_get_height(panel.plan_win) >= 2)
  T.ok(panel.plan_lines()[1]:find("waiting for you", 1, true))
  T.eq(2, row_of(" Progress"), "with the essentials first")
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
  s:log("activity", "Read calc.lua")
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
  for _, header in ipairs({ "Plan", "Step 1/2  Fix add", "Step 2/2  Document add" }) do
    local i = at(header)
    T.eq("", lines[i - 1], "blank line above " .. header)
    T.ok(rules[i + 1], "a divider under " .. header)
    T.eq("", lines[i + 1])
  end
  T.eq({ "", "You" }, { lines[at("  why?") - 2], lines[at("  why?") - 1] }, "questions are set apart under the speaker")
  T.eq({ "", "Sherpa" }, { lines[at("  because") - 2], lines[at("  because") - 1] }, "and so are answers")
  T.eq("  2. Document add", lines[at("  1. Fix add") + 1], "plan steps are listed for review")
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
