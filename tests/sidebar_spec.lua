local H = require("helpers")
local sherpa = require("sherpa")
local nav = require("sherpa.nav")
local panel = require("sherpa.panel")
local sherpa_keys = require("sherpa.keys")
local api = vim.api

local function keys(k)
  api.nvim_feedkeys(api.nvim_replace_termcodes(k, true, false, true), "x", false)
end

local function plan_text()
  return table.concat(panel.plan_lines(), "\n")
end

local function status()
  return H.status()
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

--- Status is on the last row of the Overview, right above the status line, whatever else
--- is in there, and the pinned rows are nothing the user can get into.
local function pinned(when)
  local foot, plan = panel.pins.foot, panel.plan_win
  T.ok(foot and api.nvim_win_is_valid(foot), when .. ": the pinned rows are shown")
  local at, h = api.nvim_win_get_position(plan), api.nvim_win_get_height(plan)
  local cfg = H.pin(foot, plan)
  T.eq({ "win", plan, "SW", h - 1, 0, false }, { cfg.relative, cfg.win, cfg.anchor, cfg.row, cfg.col, cfg.focusable }, when)
  T.eq({ api.nvim_win_get_width(plan), #panel.foot_lines() }, { cfg.width, cfg.height }, when .. ": as large as their text")
  -- The empty rows around Status depend on the height alone.
  local rows, lines = h - (h >= 7 and 2 or 1), panel.foot_lines()
  local below = rows >= 10 and 1 or 0
  T.ok(lines[#lines - below]:find("^ Status  "), when .. ": Status is at the bottom")
  T.eq(rows >= 8, lines[#lines - below - 1] == "", when .. ": with an empty row above it")
  for name, win in pairs({ plan_gap = plan, log_gap = panel.log_win }) do
    local gap, height = panel.pins[name], api.nvim_win_get_height(win)
    T.eq(height >= (win == plan and 9 or 7), gap ~= nil, when .. ": a blank row where there is room")
    if gap then
      local c = H.pin(gap, win)
      T.eq({ win, "NW", 0, 0, api.nvim_win_get_width(win), 1, false }, { c.win, c.anchor, c.row, c.col, c.width, c.height, c.focusable }, when)
      T.eq({ "" }, api.nvim_buf_get_lines(api.nvim_win_get_buf(gap), 0, -1, false), when .. ": which is blank")
      T.eq("", api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, 1, false)[1], when .. ": over an empty line")
      T.eq(vim.wo[win].statuscolumn, vim.wo[gap].statuscolumn, when .. ": with the edge of its section")
    end
  end
  if panel.plan_win and at[2] > 0 then
    local room = h + api.nvim_win_get_height(panel.log_win) + api.nvim_win_get_height(panel.input_win)
    T.eq(math.max(math.floor(room * 0.4 + 0.5), math.min(7, room - 5), 2), h, when .. ": 40 percent of the sidebar")
  end
  -- The Message box has a border on all sides, one column away from those of the sidebar.
  local box = panel.input_win
  local rows, width = api.nvim_win_get_height(box) - 1, api.nvim_win_get_width(box)
  local text = rows > 1 and rows - 1 or rows
  local want = { box_left = { "NW", 0, 0, 3, text }, box_right = { "NW", 0, width - 2, 2, text }, box_foot = rows > 1 and { "SW", rows, 0, width, 1 } or nil }
  for _, part in ipairs({ "box_left", "box_right", "box_foot" }) do
    local c = panel.pins[part] and H.pin(panel.pins[part], box)
    T.eq(want[part], c and { c.anchor, c.row, c.col, c.width, c.height } or nil, when .. ": " .. part)
    T.eq({ box, false }, c and { c.win, c.focusable } or { box, false }, when .. ": " .. part)
  end
end

--- Nothing of the Overview is hidden below the pinned rows.
local function visible(when)
  local room = api.nvim_win_get_height(panel.plan_win) - 1 - #panel.foot_lines()
  T.ok(api.nvim_buf_line_count(panel.plan_buf) <= room, when .. ": all of it fits")
  T.eq(1, vim.fn.line("w0", panel.plan_win), when .. ": from its first row")
end

T.test("sidebar: full height split on the right, Chat on top and the Overview below", function()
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
  T.eq(0, log[1], "the Chat log is at the top")
  T.ok(log[1] < plan[1], "and the Overview is below it")
  local log_h, plan_h, box_h = api.nvim_win_get_height(panel.log_win), api.nvim_win_get_height(panel.plan_win), api.nvim_win_get_height(panel.input_win)
  local box = api.nvim_win_get_position(panel.input_win)
  T.eq({ log[1] + log_h + 1, log[2] }, box, "the Message box is right below the log")
  T.eq(plan[1], box[1] + box_h + 1, "and above the Overview, with a row between them")
  T.eq(5, box_h, "with its border and three rows")
  T.eq(api.nvim_win_get_height(win), plan_h + log_h + box_h + 2, "the sidebar runs the full height")
  T.eq(math.floor((plan_h + log_h + box_h) * 0.4 + 0.5), plan_h, "the Overview has 40 percent of it")
  T.eq(api.nvim_win_get_position(win)[1] + api.nvim_win_get_height(win), plan[1] + plan_h, "and ends where the screen ends")
  T.eq(require("sherpa.config").options.panel.width, api.nvim_win_get_width(panel.log_win))
  T.ok(api.nvim_win_get_width(win) > api.nvim_win_get_width(panel.log_win), "the code keeps more room")
  T.ok(vim.wo[panel.log_win].winbar:find(" Chat ", 1, true), "the log is titled Chat")
  T.eq(nil, vim.wo[panel.log_win].winbar:find("Activity", 1, true))

  -- The planned tasks at the top. At the very bottom Status, and the commands right above it.
  local lines = panel.plan_lines()
  T.eq("─ Overview ─ Demo", H.title(panel.plan_win), "with the agent that is used")
  T.eq("─ Chat", H.title(panel.log_win), "both titles look the same")
  T.eq(
    { " Planned Tasks  step 1 of 3", " ▶ 1. Fix add", " ○ 2. Document add", " ○ 3. Final Review" },
    lines
  )
  T.eq({ "", " :Sherpa accept Accept change | :Sherpa start", " :Sherpa panel                | :Sherpa settings", " :Sherpa exit", "", " Status  ■ waiting for you: review the change", "" }, panel.foot_lines())
  for _, gone in ipairs({ "Progress", "|||", "fix calc", "calc.lua", "Change under review", "waiting for you", "Commands" }) do
    T.eq(nil, plan_text():find(gone, 1, true), "not in the section: " .. gone)
  end

  api.nvim_set_current_win(panel.plan_win)
  T.eq(win, nav.editor_win(), "sidebar windows are never used to show code")
  sherpa.goto_change()
  T.eq(win, api.nvim_get_current_win())
  sherpa.panel()
  T.eq(false, panel.is_open())
  T.eq({}, vim.tbl_filter(function(w)
    return api.nvim_win_get_config(w).relative == "" and w ~= win
  end, api.nvim_tabpage_list_wins(0)))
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
  T.eq(require("sherpa.config").options.panel.height, api.nvim_win_get_height(panel.plan_win))
  T.eq(api.nvim_win_get_height(panel.plan_win), api.nvim_win_get_height(panel.log_win) + api.nvim_win_get_height(panel.input_win) + 1)
  T.eq(api.nvim_win_get_position(panel.log_win)[2], api.nvim_win_get_position(panel.input_win)[2], "the Message box is below the log")
  T.ok(plan_text():find("step 1 of 3", 1, true))
  pinned("bottom layout")
  T.eq(1, row_of(" Planned Tasks  step 1 of 3"))
  T.ok(H.foot():find(":Sherpa accept | :Sherpa start :Sherpa panel | :Sherpa settings :Sherpa exit Status", 1, true), H.foot())
end)

T.test("status: the live state is on the last row and counts while the agent works", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  H.script({ plan = { { delay = 1300, response = H.plan } }, step = { H.fix } })
  sherpa.start("fix calc")
  local s = H.session()
  T.eq("Status  ● planning (0s)", status())
  T.eq({}, panel.plan_lines(), "nothing is said about a missing plan")
  s.busy.started = s.busy.started - 21000
  T.wait(function()
    return status() == "Status  ● planning (22s)"
  end, "the timer to redraw it")
  H.idle()
  T.eq("Status  ■ waiting for you: review the plan", status())
  -- On a narrow sidebar the time and what to do go last.
  resize(24)
  T.eq("Status  ■ review th…", status())
  s.busy = { kind = "step", started = vim.uv.now() - 12000, activity = require("sherpa.activity").new("step") }
  panel.render(s)
  T.eq("Status  ● pre… (12s)", status())
  s.busy = nil
  s:refresh()
end)

T.test("tasks: the proposed plan is task 0 only while it waits for acceptance", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local zero = " ○ 0. Plan, waiting for your approval"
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
  local want = { " Planned Tasks", zero, " ○ 1. Fix add", " ○ 2. Document add", " ○ 3. Final Review" }
  T.eq(want, panel.plan_lines())
  T.eq(nil, plan_text():find("step ", 1, true), "no current step yet")
  s:send("why?")
  T.ok(s.busy and plan_text():find(zero, 1, true), "a question leaves the plan up for acceptance")
  H.idle()
  s:revise("shorter")
  T.eq(nil, plan_text():find(zero, 1, true), "a plan that is being revised is not")
  H.idle()
  T.ok(plan_text():find(zero, 1, true), "the revised one is")

  s:accept()
  T.eq(nil, plan_text():find("0. ", 1, true), "gone as soon as it is accepted")
  H.idle()
  T.ok(plan_text():find("  step 1 of 3", 1, true))
  T.ok(plan_text():find("▶ 1. Fix add", 1, true), "the current task is marked")
  T.eq({ 0, 3 }, { panel.progress(s) }, "nothing is completed yet")
  s:discard()
  T.eq({ 1, 3 }, { panel.current_step(s) }, "discarding stays on the step")
  s:next()
  H.idle()
  s:accept()
  T.eq({ 1, 3 }, { panel.progress(s) })
  T.eq({ 2, 3 }, { panel.current_step(s) }, "accepting a completed step moves on to the next")
  H.idle()

  s:replan("more steps")
  H.idle()
  want = { " Planned Tasks", zero, " ✓ 1. Fix add", " ○ 2. Rename add", " ○ 3. Add sub", " ○ 4. Add mul", " ○ 5. Final Review" }
  T.eq(want, vim.list_slice(panel.plan_lines(), 1, 7), "a revised plan keeps what is done")
  for _ = 1, 3 do
    s:accept()
    H.idle()
  end
  T.eq("done", s.state)
  T.eq("Status  ■ done", status())
  T.eq(" Planned Tasks  all done", panel.plan_lines()[1])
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
  H.script({ plan = { long }, step = { tenth }, ask = { { delay = 60, response = { type = "answer", text = "because" } } } })
  sherpa.start("fix calc")
  local s = H.idle()
  for i = 1, 30 do
    row_of(string.format(" ○ %d. Task title %d", i, i))
  end
  T.eq(" Planned Tasks  31, scroll to see all", panel.plan_lines()[1])
  T.eq({ "", " :Sherpa accept Accept plan | :Sherpa start", " :Sherpa panel              | :Sherpa settings", " :Sherpa exit", "" }, vim.list_slice(panel.foot_lines(), 1, 5), "the commands stay in view while the list scrolls")
  pinned("a long plan")

  -- The cursor never goes under the pinned rows, whichever way it is scrolled.
  local win = api.nvim_get_current_win()
  api.nvim_set_current_win(panel.plan_win)
  local function clear(how)
    local room = api.nvim_win_get_height(0) - 1 - #panel.foot_lines()
    T.ok(vim.fn.winline() <= room, string.format("%s: the cursor is in view: %d of %d %s", how, vim.fn.winline(), room, vim.inspect(vim.fn.winsaveview())))
    pinned(how)
  end
  keys("G")
  vim.cmd("doautocmd CursorMoved")
  clear("G")
  T.eq(34, vim.fn.line("."), "on the last task")
  local top = vim.fn.line("w0")
  for i = 1, 3 do
    keys("<C-y>")
    panel.settle(panel.plan_win, false) -- WinScrolled
    vim.cmd("doautocmd CursorMoved") -- comes with the next key
    clear("scrolled up")
    T.eq(top - i, vim.fn.line("w0"), "scrolling is not undone")
  end
  -- The clock and the state do not move a list that is being read.
  s:send("why?")
  s:refresh()
  T.eq(top - 3, vim.fn.line("w0"), "an update keeps the place")
  api.nvim_set_current_win(win)
  s:refresh()
  H.idle()
  T.eq(top - 3, vim.fn.line("w0", panel.plan_win), "also after leaving")
  resize(24)
  local text = plan_text():gsub("%s+", " ")
  T.ok(text:find("○ 0. Plan, waiting for your approval", 1, true), "task 0 wraps instead of being cut")
  resize(56)
  s:accept()
  H.idle()
  pinned("working on a long plan")
  visible("everything")
  T.ok(plan_text():find("… 8 earlier", 1, true) and plan_text():find("▶ 10. Task title 10", 1, true))
  T.ok(plan_text():find("… %d+ more"))
end)

T.test("progress: a step that is not complete yet does not count", function()
  H.fixture()
  local part = vim.deepcopy(H.fix)
  part.step_complete = false
  local s = H.to_change({ plan = { H.plan }, step = { part, H.doc } })
  s:accept()
  T.eq({ 0, 3 }, { panel.progress(s) })
  T.eq({ 1, 3 }, { panel.current_step(s) })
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
  for _, width in ipairs({ 70, 40, 24, 12, 56 }) do
    resize(width)
    T.eq(width, api.nvim_win_get_width(panel.plan_win))
    for _, l in ipairs(panel.plan_lines()) do
      T.ok(vim.fn.strdisplaywidth(l) <= width - 1, string.format("width %d: %q does not fit", width, l))
    end
    T.ok(vim.fn.strdisplaywidth(status()) <= width - 2, "Status fits at width " .. width)
    T.ok(status():find("Status", 1, true), "and still says what it is")
    pinned("width " .. width)
    visible("width " .. width)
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
  visible("a short terminal")
  pinned("a short terminal")
  T.ok(log >= 3, "the log keeps some of the rows")
  local text = plan_text()
  T.eq("Status  ■ review the change", status(), "the state stays")
  T.ok(text:find("▶ 1. Fix add", 1, true), "the current step stays")
  T.ok(H.foot():find(":Sherpa accept", 1, true) and H.foot():find(":Sherpa exit", 1, true), "and all the commands")
  T.ok(text:find("○ 2. Document add", 1, true), "with the next one")
  T.eq(nil, text:find("3. Final Review", 1, true))

  vim.o.lines = 11
  vim.cmd("silent tabnew | silent tabonly")
  panel.close()
  panel.open()
  T.ok(api.nvim_win_get_height(panel.log_win) >= 2, "a tiny terminal still shows the log")
  T.ok(api.nvim_win_get_height(panel.input_win) >= 2, "and the Message box")
  pinned("a tiny terminal")
  T.eq("Status  ■ review the change", status())
  T.ok(plan_text():find("accept", 1, true), "with the commands first, where there is only one row for them and the tasks")
  local _ = s
end)

T.test("sidebar: the Overview has 40 percent of the height in every state, with Status pinned", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local win = api.nvim_get_current_win()
  local height
  local function check(when)
    pinned(when)
    visible(when)
    height = height or api.nvim_win_get_height(panel.plan_win)
    T.eq(height, api.nvim_win_get_height(panel.plan_win), when .. ": the content does not change the height")
    T.eq(
      api.nvim_win_get_position(win)[1] + api.nvim_win_get_height(win),
      api.nvim_win_get_position(panel.plan_win)[1] + height,
      when .. ": it ends where the code ends"
    )
    T.ok(H.foot():find(":Sherpa exit", 1, true), when .. ": with the commands")
  end
  H.script({ plan = { { delay = 30, response = H.plan } }, step = { { delay = 30, response = H.fix }, { error = "boom" } } })
  sherpa.start("fix calc")
  local s = H.session()
  check("planning")
  H.idle()
  check("plan review")
  for _, width in ipairs({ 24, 33, 70 }) do
    resize(width)
    check("width " .. width)
  end
  s:accept()
  check("working")
  H.idle()
  api.nvim_set_current_win(panel.plan_win)
  s.follow = false
  H.edit(s, 4, 4, { "  return b + a" })
  s:refresh()
  check("edited")
  T.eq({
    "",
    " Follow: off (explore)",
    " :Sherpa accept Review edits | :Sherpa start",
    " :Sherpa panel               | :Sherpa settings | :Sherpa exit",
    "",
    " Status  ■ waiting for you: your edits need a review",
    "",
  }, panel.foot_lines(), "what else matters is above the commands")
  s:accept()
  H.idle()
  check("paused")
  for _, lines in ipairs({ 34, 22, 60 }) do
    vim.o.lines = lines
    vim.cmd("doautocmd WinResized")
    height = nil
    check(lines .. " lines")
  end
end)

T.test("sidebar: the commands are aligned columns under <leader>, right above Status, at every width", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  vim.g.mapleader = " "
  --- @param next string|nil what the accept key does
  local function check(when, next)
    for _, width in ipairs({ 24, 29, 33, 41, 56, 70 }) do
      resize(width)
      local at = when .. ", width " .. width .. ": " .. vim.inspect(panel.foot_lines())
      local rows = vim.deepcopy(panel.foot_lines())
      while not table.remove(rows):find("^ Status  ") do end
      T.eq({ "", "", " <leader>" }, { table.remove(rows), table.remove(rows, 1), table.remove(rows, 1) }, "a blank row on both sides, " .. at)
      T.ok(#rows == 2 or #rows == 3 and width < 41 or width == 24, "two rows, and more in a narrow sidebar, " .. at)
      local pipes = {}
      for _, row in ipairs(rows) do
        T.ok(vim.fn.strdisplaywidth(row) < width, at)
        T.ok(row:find("^ s%l %u") and not row:find("[| ]$"), "a key without <leader>, then what it does, " .. at)
        local column, from = 0, row:find("|", 1, true)
        while from do
          column = column + 1
          pipes[column] = pipes[column] or from
          T.eq(pipes[column], from, "the pipes are aligned, " .. at)
          from = row:find("|", from + 1, true)
        end
      end
      local text = table.concat(rows, " ")
      T.ok(not next or text:find(width > 29 and next or next:match("^%S+ %S+"), 1, true), "what comes next, " .. at)
      T.ok(text:find("sq Exit", 1, true) and (text:find("sc Configure", 1, true) or text:find("sc Setup", 1, true)), at)
      T.ok(text:find(width < 56 and "sh Hide[/Show]* Sherpa" or "sh Hide/Show Sherpa"), "the key that hides Sherpa says so, " .. at)
      T.eq(api.nvim_get_current_win() ~= panel.input_win, text:find("ss Focus chat", 1, true) ~= nil or text:find("ss Chat", 1, true) ~= nil, at)
      for _, gone in ipairs({ "Commands", "write", "<CR>", "<C-j>", "new line", "…" }) do
        T.eq(nil, text:find(gone, 1, true), gone .. ", " .. at)
      end
    end
  end
  H.script({ plan = { { delay = 200, response = H.plan } }, step = { H.fix, { error = "boom" } } }, { mappings = { prefix = "<leader>s" } })
  sherpa.start()
  api.nvim_set_current_win(panel.log_win)
  check("a new session")
  sherpa.start("fix calc")
  check("planning", "sx Cancel")
  local s = H.idle()
  check("plan review", "sa Accept plan")
  api.nvim_set_current_win(panel.input_win)
  check("in the Message box", "sa Accept plan")
  api.nvim_set_current_win(panel.log_win)
  s:accept()
  H.idle()
  check("change review", "sa Accept change")
  H.edit(s, 4, 4, { "  return b + a" })
  check("an edited change", "sa Review edits")
  H.edit(s, 4, 4, { "  return a + b" })
  s:accept()
  H.idle()
  check("paused", "sa Continue")
end)

T.test("sidebar: the commands of a narrow sidebar are all there, and stand in for keys that are taken", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  vim.g.mapleader = " "
  local code = api.nvim_get_current_win()
  local function is(want, when)
    for width, lines in pairs(want) do
      resize(width)
      T.eq(lines, vim.tbl_filter(function(l)
        return l:find("%S") and not l:find("^ Status  ")
      end, panel.foot_lines()), when .. ", width " .. width)
    end
  end
  local L = " <leader>"
  local calls = H.script({ plan = { H.plan }, step = { H.fix }, ask = { { hang = true } } }, { mappings = { prefix = "<leader>s" } })
  sherpa.start("fix calc")
  local s = H.idle()
  local width = api.nvim_win_get_width(panel.log_win)
  api.nvim_set_current_win(code)
  s:accept()
  H.idle()
  local change = {
    [24] = { L, " sa Accept change", " ss Chat", " sh Hide Sherpa", " sc Setup", " sq Exit" },
    [28] = { L, " sa Accept change|ss Chat", " sh Hide Sherpa  |sc Setup", " sq Exit" },
    [34] = { L, " sa Accept change | ss Chat", " sh Hide Sherpa   | sc Setup", " sq Exit" },
    [40] = { L, " sa Accept change | ss Chat", " sh Hide Sherpa   | sc Setup | sq Exit" },
    [width] = { L, " sa Accept change    | ss Focus chat", " sh Hide/Show Sherpa | sc Configure | sq Exit" },
  }
  is(change, "idle")
  s:send("why?")
  is({
    [24] = { L, " sx Cancel agent", " ss Chat", " sh Hide Sherpa", " sc Setup", " sq Exit" },
    [40] = { L, " sx Cancel agent | ss Chat", " sh Hide Sherpa  | sc Setup | sq Exit" },
    [width] = { L, " sx Cancel agent     | ss Focus chat", " sh Hide/Show Sherpa | sc Configure | sq Exit" },
  }, "busy")
  api.nvim_set_current_win(panel.input_win)
  is({
    [40] = { L, " sx Cancel agent | sh Hide/Show Sherpa", " sc Configure    | sq Exit" },
    [width] = { L, " sx Cancel agent | sh Hide/Show Sherpa", " sc Configure    | sq Exit" },
  }, "busy, in the Message box")
  api.nvim_set_current_win(code)
  s:cancel()
  is(change, "idle again")

  -- Keys that something else has are not shown: the command is, in the same place.
  local function taken(key, want)
    vim.keymap.set("n", "<leader>s" .. key, "<Nop>", { desc = "mine" })
    sherpa_keys.setup()
    is(want, key .. " is taken")
    T.eq("mine", vim.fn.maparg("<leader>s" .. key, "n", false, true).desc)
    vim.keymap.del("n", "<leader>s" .. key)
    sherpa_keys.setup()
  end
  taken("a", {
    [width] = { L, " :Sherpa accept Accept change | ss Focus chat", " sh Hide/Show Sherpa          | sc Configure | sq Exit" },
    [40] = { L, " :Sherpa accept | ss Chat", " sh Hide Sherpa | sc Setup | sq Exit" },
    [24] = { L, " :Sherpa accept", " ss Chat", " sh Hide Sherpa", " sc Setup", " sq Exit" },
  })
  taken("s", { [40] = { L, " sa Accept change | :Sherpa start", " sh Hide Sherpa   | sc Setup | sq Exit" } })
  taken("c", { [40] = { L, " sa Accept change | ss Chat", " sh Hide Sherpa   | :Sherpa settings", " sq Exit" } })
  taken("h", {
    [width] = { L, " sa Accept change | ss Focus chat", " :Sherpa panel    | sc Configure | sq Exit" },
    [28] = { L, " sa Accept change|ss Chat", " :Sherpa panel   |sc Setup", " sq Exit" },
  })
  -- The user has the key for the same command, so it does what the row says.
  vim.keymap.set({ "n", "x" }, "<leader>sh", "<Cmd>Sherpa panel<CR>", { desc = "mine" })
  sherpa_keys.setup()
  is(change, "a mapping of the user for the same command")
  T.eq("mine", vim.fn.maparg("<leader>sh", "n", false, true).desc)
  vim.keymap.del({ "n", "x" }, "<leader>sh")
  sherpa_keys.setup()

  -- Another prefix. One without <leader> has no row for it.
  local function prefix(value, want)
    require("sherpa.config").options.mappings = value and { prefix = value }
    sherpa_keys.setup()
    is(want, tostring(value))
  end
  prefix("<leader>a", { [40] = { L, " aa Accept change | as Chat", " ah Hide Sherpa   | ac Setup | aq Exit" } })
  prefix(",s", { [40] = { " ,sa Accept change    | ,ss Focus chat", " ,sh Hide/Show Sherpa | ,sc Configure", " ,sq Exit" } })
  prefix(false, {
    [24] = { " :Sherpa accept", " :Sherpa start", " :Sherpa panel", " :Sherpa settings", " :Sherpa exit" },
    [40] = { " :Sherpa accept | :Sherpa start", " :Sherpa panel  | :Sherpa settings", " :Sherpa exit" },
    [width] = { " :Sherpa accept Accept change | :Sherpa start", " :Sherpa panel                | :Sherpa settings", " :Sherpa exit" },
  })
  T.eq(3, #calls)
end)

T.test("sidebar: a terminal of 80x24 shows the current task and the next one", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  vim.o.columns, vim.o.lines = 80, 24
  vim.cmd("silent tabnew | silent tabonly")
  local s = H.to_change({ plan = { H.plan }, step = { H.fix, H.doc } }, { mappings = { prefix = "<leader>s" } })
  T.eq({ " Planned Tasks  step 1 of 3", " ▶ 1. Fix add", " ○ 2. Document add" }, panel.plan_lines())
  local foot = { " <leader>", " sa Accept change | ss Chat", " sh Hide Sherpa   | sc Setup | sq Exit" }
  T.eq(foot, vim.list_slice(panel.foot_lines(), 1, 3))
  -- A narrow sidebar does not take the rows of the tasks for the commands. Where both are short of
  -- room the key that only changes the view is the one that goes.
  for width, want in pairs({
    [34] = { " <leader>", " sa Accept     |ss Chat", " sh Hide Sherpa|sc Setup|sq Exit" },
    [24] = { " <leader>", " sa Accept | ss Chat", " sc Setup  | sq Exit" },
  }) do
    resize(width)
    T.eq(want, vim.list_slice(panel.foot_lines(), 1, 3))
    T.ok(plan_text():find("▶ 1. Fix add\n ○ 2. Document add", 1, true), plan_text())
    pinned("width " .. width)
  end
  resize(40)
  T.eq(foot, vim.list_slice(panel.foot_lines(), 1, 3))
  s:accept()
  H.idle()
  T.eq({ " Planned Tasks  step 2 of 3", " ▶ 2. Document add", " ○ 3. Final Review" }, panel.plan_lines())
end)

T.test("sidebar: how the code wraps does not shorten the rows of the Overview", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  vim.g.mapleader = " "
  vim.o.columns = 200
  H.script({ plan = { H.plan }, step = { H.fix } }, { mappings = { prefix = "<leader>s" } })
  sherpa.start("fix calc")
  local s = H.idle()
  s.plan.steps[2].title = "Document add and everything that goes with it"
  -- A window next to the sidebar would change its width, so the one with the code floats.
  local code = api.nvim_open_win(api.nvim_get_current_buf(), true, { relative = "editor", row = 1, col = 1, width = 60, height = 5 })
  local wins = { code = code, message = panel.input_win, overview = panel.plan_win }

  --- What the Overview shows at every width, with `columns` for the code.
  local function shown(columns)
    local out = {}
    api.nvim_win_set_config(code, { width = columns })
    for _, width in ipairs({ 24, 28, 34, 36, 40, 56 }) do
      resize(width)
      for name, win in pairs(wins) do
        api.nvim_set_current_win(win)
        s:refresh()
        T.eq({ columns, width }, { api.nvim_win_get_width(code), api.nvim_win_get_width(panel.plan_win) }, "the widths")
        out[name .. " " .. width] = { panel.foot_lines(), panel.plan_lines() }
        for _, row in ipairs(vim.list_extend(panel.foot_lines(), panel.plan_lines())) do
          T.ok(api.nvim_strwidth(row) <= width, "it fits in " .. width .. ": " .. row)
        end
      end
    end
    return out
  end
  local function wrapping(on)
    for _, win in pairs(wins) do
      vim.wo[win].wrap, vim.wo[win].linebreak, vim.wo[win].breakindent, vim.wo[win].showbreak = on, on, on, on and "↪ " or ""
    end
  end
  local function check(action)
    wrapping(false)
    local want = shown(100)
    local function has(at, row)
      T.ok(vim.tbl_contains(vim.list_extend(vim.deepcopy(want[at][1]), want[at][2]), row), row .. ", in " .. at .. ": " .. vim.inspect(want[at]))
    end
    has("code 40", " sh Hide Sherpa" .. (" "):rep(#action - 11) .. " | sc Setup | sq Exit")
    has("code 56", " sh Hide/Show Sherpa | sc Configure | sq Exit")
    has("code 24", " Status  ■ review th…") -- what has no room is still cut
    has("code 24", " ○ 2. Document add and…")
    wrapping(true)
    for _, columns in ipairs({ 100, 39, 25, 12 }) do
      for at, rows in pairs(shown(columns)) do
        T.eq(want[at], rows, action .. ", in " .. at .. ", with " .. columns .. " columns for the code")
      end
    end
  end
  check("Accept plan")
  s:accept()
  H.idle()
  check("Accept change")
end)

T.test("sidebar: the pinned rows go where the Overview goes", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local win = api.nvim_get_current_win()
  local s = H.to_change({ plan = { H.plan }, step = { H.fix } })
  api.nvim_set_current_win(panel.log_win)
  for _ = 1, 5 do
    vim.cmd("wincmd w")
    T.ok(not vim.tbl_contains(vim.tbl_values(panel.pins), api.nvim_get_current_win()), "window motions skip them")
  end
  -- A file in the window of the Overview is not covered.
  api.nvim_win_set_buf(panel.plan_win, api.nvim_win_get_buf(win))
  T.eq(nil, panel.pins.foot)
  s:refresh()
  T.eq(nil, panel.pins.foot)
  api.nvim_win_set_buf(panel.plan_win, panel.plan_buf)
  pinned("back again")
  -- An update while the user is in another tab.
  api.nvim_set_current_win(win)
  vim.cmd("tabnew")
  s:refresh()
  T.eq(1, #api.nvim_tabpage_list_wins(0), "nothing shows up there")
  vim.cmd("tabclose")
  pinned("after the other tab")
  local foot = panel.pins.foot
  api.nvim_win_close(panel.plan_win, true)
  vim.wait(20)
  T.eq(false, api.nvim_win_is_valid(foot), "closed with the Overview")
  sherpa.panel()
  pinned("opened again")
  sherpa.panel()
  T.eq({ win }, vim.tbl_filter(function(w)
    return api.nvim_win_get_config(w).relative ~= "win" or api.nvim_win_get_config(w).win ~= win
  end, api.nvim_tabpage_list_wins(0)), "hidden with the sidebar, except for the badge on the change")
end)

T.test("sidebar: a terminal that is too short keeps the commands pinned", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  vim.g.mapleader = " "
  H.script({ plan = { H.plan }, step = { H.fix } }, { mappings = { prefix = "<leader>s" } })
  local function short(lines)
    vim.o.columns, vim.o.lines = 80, lines
    vim.cmd("silent tabnew | silent tabonly")
    panel.close()
    panel.open()
  end
  sherpa.start("fix calc")
  local s = H.idle()
  short(12)
  pinned("plan review")
  T.ok(plan_text():find("^ <leader>sa Accept | "), "the command that comes next is first when there is only one row for them and the tasks: " .. plan_text())
  short(15)
  pinned("plan review")
  local foot = table.concat(panel.foot_lines(), "\n")
  T.ok(foot:find("sa Accept plan", 1, true) and foot:find("sq Exit", 1, true), "the commands are pinned: " .. foot)
  T.ok(plan_text():find(" ○ 3. Final Review", 1, true), "the whole plan is there to be scrolled")
  s:accept()
  H.idle()
  pinned("change review")
  visible("change review")
  T.ok(plan_text():find("▶ 1. Fix add", 1, true) and H.foot():find("sq Exit", 1, true), plan_text() .. H.foot())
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
  T.ok(vim.tbl_contains({ panel.log_win, panel.input_win, panel.plan_win }, api.nvim_get_current_win()), "native window motions reach it")
  vim.cmd("2wincmd k")
  T.eq(panel.log_win, api.nvim_get_current_win(), "the log is the upper window")
  vim.cmd("wincmd j")
  T.eq(panel.input_win, api.nvim_get_current_win(), "then the Message box")
  vim.cmd("wincmd j")
  T.eq(panel.plan_win, api.nvim_get_current_win())
  vim.cmd("wincmd h")
  T.eq(win, api.nvim_get_current_win())
  sherpa.panel()
  vim.cmd("Sherpa activity")
  T.eq(panel.log_win, api.nvim_get_current_win(), "it opens the sidebar when it was hidden")
end)

T.test("activity: full history scrolls, a refresh and a resize keep the reader's place", function()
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
  T.ok(H.log():find("reply line 1 ", 1, true) and H.log():find("reply line 60 ", 1, true), "nothing is cut from the history")

  sherpa.activity()
  keys("gg")
  T.eq(1, api.nvim_win_get_cursor(0)[1], "normal motions scroll the whole history")
  keys("12j")
  vim.cmd("normal! zt")
  vim.cmd("doautocmd CursorMoved")
  local view = vim.fn.winsaveview()
  s:refresh()
  local now = vim.fn.winsaveview()
  T.eq({ view.lnum, view.topline }, { now.lnum, now.topline }, "a refresh does not move a reader who scrolled back")

  -- A height change puts the split back without moving the reader or the focus.
  local log_h = api.nvim_win_get_height(panel.log_win)
  vim.cmd("doautocmd CursorMoved")
  api.nvim_win_set_height(panel.log_win, 4)
  T.ok(api.nvim_win_get_height(panel.log_win) ~= log_h)
  vim.cmd("doautocmd WinResized")
  T.eq(log_h, api.nvim_win_get_height(panel.log_win), "the log is back to its height")
  now = vim.fn.winsaveview()
  T.eq({ view.lnum, view.topline }, { now.lnum, now.topline }, "resizing keeps the reader's place")
  T.eq(panel.log_win, api.nvim_get_current_win(), "and the focus")

  keys("q")
  T.eq(view.lnum, api.nvim_win_get_cursor(panel.log_win)[1], "the place is kept after leaving the window too")

  for _, kind in ipairs({ "user", "warn", "agent" }) do
    sherpa.activity()
    keys("gg")
    s:log(kind, "something new")
    T.eq(api.nvim_buf_line_count(panel.log_buf), api.nvim_win_get_cursor(panel.log_win)[1], kind .. ": a new entry is always shown")
    T.eq({ false, panel.log_win }, { panel.unseen, api.nvim_get_current_win() })
    keys("q")
  end
end)

T.test("activity: step headers, spacing and dividers", function()
  H.fixture()
  local s = H.to_change({ plan = { H.plan }, step = { H.fix, H.doc }, ask = { { type = "answer", text = "because" } } })
  sherpa.ask("why?")
  H.idle()
  s:accept()
  H.idle()
  local lines = H.log_buffer()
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
  for _, header in ipairs({ "Step 1/3  Fix add", "Step 2/3  Document add" }) do
    local i = at(header)
    T.eq("", lines[i - 1], "blank line above " .. header)
    T.ok(rules[i + 1], "a divider under " .. header)
    T.eq("", lines[i + 1])
  end
  T.eq({ "", "You" }, { lines[at("why?") - 2], lines[at("why?") - 1] }, "questions are set apart under the speaker")
  T.eq({ "", "Agent" }, { lines[at("because") - 2], lines[at("because") - 1] }, "and so are answers")
  at("Plan proposed: Fix add and document it.")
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
  local plan = { "", "Agent", "  Plan proposed: Fix add and document it." }
  local want = { "You", "  Goal: fix calc", "", "Agent", "  Got it. Planning how to fix calc." }
  vim.list_extend(want, plan)
  vim.list_extend(want, { "", "You", "  Revise the plan: shorter" })
  vim.list_extend(want, plan)
  vim.list_extend(want, { "", "You", "  Replan: other order", "", "Agent", "  New plan proposed: Fix add and document it." })
  T.eq(want, panel.log_lines())
  for _, m in ipairs(api.nvim_buf_get_extmarks(panel.log_buf, panel.ns, 0, -1, { details = true })) do
    T.ok(not (m[4].virt_text and m[4].virt_text[1][2]), "no divider")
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
    T.ok(api.nvim_win_get_config(0).relative ~= "" or api.nvim_get_current_win() == panel.input_win, name .. " prompt opened")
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
  check(sherpa.chat, "chat")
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
    { mappings = { prefix = "<leader>s" } }
  )
  sherpa.start("fix calc")
  local s = H.idle()
  T.ok(H.foot():find("sa Accept plan", 1, true))
  T.ok(H.foot():find("sq Exit", 1, true))
  keys(" sa")
  H.idle()
  T.eq("decision", s.state)
  T.ok(H.foot():find("sa Answer", 1, true))
  keys(" sa")
  T.ok(api.nvim_win_get_config(0).relative ~= "", "the same key opens the decision")
  keys("2")
  H.call(calls, 3)
  T.eq("held", s.state)
  T.ok(H.foot():find("sa Continue", 1, true))
  keys(" sa")
  H.call(calls, 4)
  T.eq("change_review", s.state)
  local text = plan_text() .. H.foot()
  for _, gone in ipairs({ "show", "back", "replan", "<leader>sf", "<leader>sb", "<leader>sp" }) do
    T.eq(nil, text:find(gone, 1, true), "no hint for " .. gone)
  end
  T.ok(vim.tbl_contains(vim.fn.getcompletion("Sherpa ", "cmdline"), "replan"), "the commands are still there")
end)

T.test("labels: the panel is Chat, the assistant Agent, and Sherpa is only in commands, user text and the key that hides it", function()
  H.fixture()
  vim.g.mapleader = " "
  vim.cmd.edit("calc.lua")
  local decision = { type = "decision", question = "Style?", options = { { label = "A" }, { label = "B" } } }
  H.script(
    { plan = { H.plan }, step = { decision, H.fix }, ask = { { type = "answer", text = "sure" } }, revise = { { error = "boom" } } },
    { mappings = { prefix = "<leader>s" } }
  )
  local seen = {}
  local function float(open, want)
    open()
    local dialog = H.dialog()
    T.eq(want, dialog.title)
    vim.list_extend(seen, dialog.lines)
    keys("<Esc>")
    vim.wait(10)
  end
  local code = api.nvim_get_current_win()
  sherpa.start()
  vim.list_extend(seen, panel.log_lines())
  vim.list_extend(seen, panel.plan_lines())
  vim.list_extend(seen, panel.foot_lines())
  api.nvim_set_current_win(code)
  sherpa.start("teach Sherpa to add")
  local s = H.idle()
  T.eq("─ Chat", H.title(panel.log_win))
  float(sherpa.revise, "Agent: what should change?")
  float(sherpa.replan, "Agent: why replan? (may be empty)")
  float(sherpa.exit, "Exit this Agent session?")
  s:accept()
  H.idle()
  float(sherpa.decide, "Agent needs a decision")
  s:decide(1)
  H.idle()
  s:send("why?")
  H.idle()
  s:revise("smaller")
  H.idle()
  vim.cmd("write")
  T.ok(H.log():find("Goal: teach Sherpa to add", 1, true), "user text is never rewritten")
  vim.list_extend(seen, panel.log_lines())
  vim.list_extend(seen, panel.plan_lines())
  vim.list_extend(seen, panel.foot_lines())
  vim.cmd("Sherpa exit keep")
  sherpa.accept()
  for _, n in ipairs(T.notes) do
    T.ok(n.msg:find("^Agent"), "notification: " .. n.msg)
    seen[#seen + 1] = n.msg
  end
  for _, m in ipairs(api.nvim_get_keymap("n")) do
    seen[#seen + 1] = (m.lhs or ""):find("^ s") and m.desc or nil
  end
  for _, text in ipairs(seen) do
    local rest = text:gsub(":Sherpa", ""):gsub("teach Sherpa to add", ""):gsub("sh Hide/Show Sherpa", ""):gsub("sh Hide Sherpa", "")
    T.eq(nil, rest:find("Sherpa", 1, true), "old label in: " .. text)
  end
end)

-- Section borders ---------------------------------------------------------------

--- The rule around Status: its glyph and its color, at the left and at the right.
local function status_rule()
  local foot, row = panel.pins.foot, panel.status_row
  local col = api.nvim_eval_statusline(vim.wo[foot].statuscolumn, { winid = foot, use_statuscol_lnum = row, highlights = true })
  local marks = api.nvim_buf_get_extmarks(panel.foot_buf, panel.rule_ns, 0, -1, { details = true })
  T.eq({ 1, row - 1 }, { #marks, marks[1][2] }, "one rule, on the row of Status")
  local right = marks[1][4].virt_text[2]
  T.eq({ col.str, col.highlights[#col.highlights].group }, { vim.fn.strcharpart(right[1], 0, 1), right[2] }, "both sides look the same")
  return col.str .. " " .. right[2]
end

--- What the border of a section is drawn with, read back from the window options.
local function border(win)
  local wo = vim.wo[win]
  local rule = api.nvim_eval_statusline(wo.winbar, { winid = win, use_winbar = true, highlights = true })
  local edge = api.nvim_eval_statusline(wo.statuscolumn, { winid = win, use_statuscol_lnum = 1, highlights = true })
  return {
    rule = vim.fn.strcharpart(rule.str, 0, 1),
    edge = edge.str,
    status = win == require("sherpa.panel").plan_win and status_rule() or nil,
    under = wo.fillchars:find("horiz: ", 1, true) and "none" or "drawn",
    group = rule.highlights[1].group,
    edge_group = edge.highlights[#edge.highlights].group,
    sep = wo.winhighlight:match("WinSeparator:(%w+)"),
    eob = wo.winhighlight:match("EndOfBuffer:(%w+)"),
  }
end

--- The groups that the border of the Message box is drawn in, on all four sides.
local function box_groups()
  local seen = { [vim.wo[panel.input_win].winbar:match("^%%#(%w+)#")] = true }
  for _, part in ipairs({ "box_left", "box_right", "box_foot" }) do
    local marks = api.nvim_buf_get_extmarks(panel.box_bufs[part], panel.rule_ns, 0, -1, { details = true })
    T.eq(api.nvim_buf_line_count(panel.box_bufs[part]), #marks, "every row of it")
    for _, m in ipairs(marks) do
      seen[m[4].hl_group] = true
    end
  end
  return vim.tbl_keys(seen)
end

local function is_plain(win, msg)
  T.eq({ status = win == panel.plan_win and "─ WinSeparator" or nil, rule = "─", edge = " ", under = "none", group = "WinSeparator", edge_group = "WinSeparator", sep = "WinSeparator", eob = "WinSeparator" }, border(win), msg)
end

local function is_focused(win, group, msg)
  T.eq({ status = win == panel.plan_win and "━ " .. group or nil, rule = "━", edge = "┃", under = win == panel.log_win and "none" or "drawn", group = group, edge_group = group, sep = group, eob = group }, border(win), msg)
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
  T.eq("none", border(panel.log_win).under, "the row between Chat and the Message box stays blank")
  is_plain(panel.plan_win, "only the focused section changes")
  T.eq({ "WinSeparator" }, box_groups())
  vim.cmd("wincmd j")
  T.eq({ accent }, box_groups(), "the whole border of the Message box is lit")
  is_plain(panel.log_win)
  is_plain(panel.plan_win)
  vim.cmd("wincmd j")
  T.eq({ "WinSeparator" }, box_groups())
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
    if api.nvim_win_get_config(w).relative == "" and w ~= panel.input_win then
      is_plain(w, "back in the code")
    end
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
  api.nvim_set_current_win(win) -- every window has its own global value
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
