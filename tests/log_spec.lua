local H = require("helpers")
local sherpa = require("sherpa")
local panel = require("sherpa.panel")
local wrap = require("sherpa.wrap")
local api = vim.api

--- A screen that headless Neovim really draws.
local function screen(lines)
  vim.o.columns, vim.o.lines = 80, lines or 24
  vim.cmd("silent tabnew | silent tabonly")
end

local function resize(width)
  api.nvim_win_set_width(panel.log_win, width)
  vim.cmd("doautocmd WinResized")
end

--- The text rows of the log window as they are drawn, as lists of { char, attr }.
local function cells()
  vim.cmd("redraw!")
  local info = vim.fn.getwininfo(panel.log_win)[1]
  local rows = {}
  for row = info.winrow + info.winbar, info.winrow + info.winbar + info.height - 1 do
    local r = {}
    for col = info.wincol + 1, info.wincol + info.width - 1 do
      r[#r + 1] = { vim.fn.screenstring(row, col), vim.fn.screenattr(row, col) }
    end
    rows[#rows + 1] = r
  end
  return rows
end

local function text_of(row)
  local out = {}
  for _, c in ipairs(row) do
    out[#out + 1] = c[1]
  end
  return (table.concat(out):gsub("%s+$", ""))
end

local function drawn()
  return vim.tbl_map(text_of, cells())
end

local function bars()
  return api.nvim_buf_get_extmarks(panel.log_buf, panel.loading_ns, 0, -1, { details = true })
end

local function is_bar(row)
  return row:find("^  ||||+  %u%l+ing ") ~= nil
end

--- The bar as text, with # for the lit ticks.
local function ticks()
  local out = {}
  for _, c in ipairs(bars()[1][4].virt_lines[#bars()[1][4].virt_lines]) do
    if c[1] == "|" then
      out[#out + 1] = c[2] == "SherpaLoading" and "#" or "|"
      T.ok(c[2] == "SherpaLoading" or c[2] == "SherpaLoadingMuted")
    end
  end
  return table.concat(out)
end

-- Wrapping ---------------------------------------------------------------------------

T.test("wrap: rows fit, cover the whole line and break at good places", function()
  local function rows(line, width, indent)
    return vim.iter(ipairs(wrap.rows(line, width, indent or 0, 8))):map(function(_, r)
      return line:sub(r[1] + 1, r[2])
    end):totable()
  end
  T.eq({ "short" }, rows("short", 10))
  T.eq({ "" }, rows("", 10))
  T.eq({ "in src/", "apps/x.tsx" }, rows("in src/apps/x.tsx", 10), "a word that is too long starts on the same row")
  T.eq({ "edit in ", "src/a.tsx ", "now" }, rows("edit in src/a.tsx now", 11), "a path that fits stays whole")
  T.eq({ "abcdefghij", "klm" }, rows("abcdefghijklm", 10))
  T.eq({ "foo_", "barbazqux" }, rows("foo_barbazqux", 10))
  for _, line in ipairs({
    "  größe/名前/バナー/とても長いパス.tsx ends ✓ here, with 名前名前名前名前名前名前 and more",
    "\tif x then\treturn 'a long string that wraps'\tend",
    string.rep("x", 90),
    "    " .. string.rep("word ", 30),
    "a" .. string.rep(" ", 40) .. "b",
  }) do
    for width = 11, 60, 7 do
      for _, indent in ipairs({ 0, 3 }) do
        local at, col = 0, 0
        for i, r in ipairs(wrap.rows(line, width, indent, 8)) do
          T.eq(at, r[1], "no gap and no overlap")
          at = r[2]
          local used = i == 1 and 0 or indent
          for _, c in ipairs(vim.fn.split(line:sub(r[1] + 1, r[2]), "\\zs")) do
            used = used + (c == "\t" and 8 - (col + used) % 8 or vim.fn.strdisplaywidth(c))
          end
          T.ok(used <= width, string.format("row %d of %q is %d wide at %d", i, line, used, width))
          col = col + width
        end
        T.eq(#line, at)
      end
    end
  end
end)

local SAMPLES = {
  "The uncommitted edit in `src/apps/workspace/insights/Insights.tsx` already renders `InsightsCdnMigrationMessage` after `InsightsViewHeading` and before the `Outlet`.",
  "`größe/名前/バナー/とても長いパス/コンポーネント/移行.tsx` keeps ` npm run test -- --watch insights banner ` green",
  "1. Run `pnpm --filter workspace exec vitest run src/apps/workspace/insights/Insights.test.tsx` once",
  "```tsx\nexport function InsightsCdnMigrationMessage({ dismissible, onDismiss }: Props) {\n    if (!visible) return null; // größe 名前\n\n\treturn <Banner />;   \n}\n```",
}

T.test("markup: on screen only code text is filled, at every width", function()
  sherpa.setup({ mappings = false }) -- defines the colors
  for _, width in ipairs({ 24, 28, 33, 40 }) do
    screen(40)
    panel.width = width
    panel.reset()
    panel.open()
    for _, sample in ipairs(SAMPLES) do
      panel.reset()
      panel.log("agent", sample)
      -- The attributes of the fill, read where a mark says that code starts.
      local fill, want = {}, {}
      vim.cmd("redraw!")
      for _, m in ipairs(api.nvim_buf_get_extmarks(panel.log_buf, panel.ns, 0, -1, { details = true })) do
        if (m[4].hl_group or ""):find("^SherpaCode") then
          local code = api.nvim_buf_get_text(panel.log_buf, m[2], m[3], m[2], m[4].end_col, {})[1]
          want[#want + 1] = code
          -- At a break the position is that of the blanks before the text.
          local pos = vim.fn.screenpos(panel.log_win, m[2] + 1, m[3] + 1)
          if vim.fn.screenstring(pos.row, pos.col) == vim.fn.strcharpart(code, 0, 1) then
            fill[vim.fn.screenattr(pos.row, pos.col)] = true
          end
        end
      end
      local seen = {}
      for _, row in ipairs(cells()) do
        local run
        for i = 1, #row + 1 do
          if row[i] and fill[row[i][2]] then
            run = (run or "") .. row[i][1]
          elseif run then
            T.eq(vim.trim(run), run, string.format("blank cells are filled at width %d:\n%s", width, table.concat(drawn(), "\n")))
            seen[#seen + 1] = run
            run = nil
          end
        end
      end
      T.ok(#seen > 0, "something is filled")
      T.eq(want, seen, "and all of the code is, at width " .. width)
    end
    panel.close()
  end
end)

T.test("markup: a wrapped path is one piece of text, and wraps again on a resize", function()
  screen()
  panel.width = 40
  panel.reset()
  panel.open()
  panel.log("agent", SAMPLES[1])
  local line = SAMPLES[1]:gsub("`", "")
  T.eq({ "", "Agent", line }, H.log_buffer(), "one buffer line, without the indentation")
  T.eq({ "Agent", "  " .. line }, panel.log_lines(), "which is drawn")
  local function rows()
    return vim.tbl_filter(function(r)
      return r ~= ""
    end, vim.list_slice(drawn(), 3))
  end
  local wide = rows()
  resize(28)
  local narrow = rows()
  T.ok(#narrow > #wide, "more rows when it is narrower")
  for _, r in ipairs(narrow) do
    T.ok(r:find("^  %S"), "every row is indented the same: " .. r)
  end
  local function squash(rs)
    return (table.concat(rs):gsub("%s", ""))
  end
  T.eq(squash(wide), squash(narrow), "with the same text")
  resize(40)
  T.eq(wide, rows(), "nothing is left over from the narrow layout")
  api.nvim_win_call(panel.log_win, function()
    vim.fn.setreg("a", "")
    vim.cmd('silent 3normal! "ayy')
  end)
  T.eq(line .. "\n", vim.fn.getreg("a"), "a yank has no breaks or blanks in it")
end)

T.test("wrap: a selection shows on the text and on nothing else", function()
  sherpa.setup({ mappings = false })
  for _, width in ipairs({ 24, 33, 40 }) do
    screen(40)
    panel.width = width
    panel.reset()
    panel.open()
    -- A line that ends in the last cell has no cell after it.
    panel.log("agent", SAMPLES[1] .. "\n" .. string.rep("x", width - 3) .. "\n\n- one item that wraps under its own text\nends in blanks  ")
    panel.log("error", "a line with a mark that is long enough to wrap at every width")
    api.nvim_set_current_win(panel.log_win)
    for _, how in ipairs({ "ggjVG", "ggj0vG$" }) do
      vim.cmd("normal! " .. how)
      cells() -- the first draw after a mode change can be without the selection
      local marked, seen, text = cells(), {}, 0
      local at = vim.fn.winline()
      vim.cmd("normal! \27")
      local plain = cells()
      for y = 2, #marked do -- the first row is under the blank one
        local row = marked[y]
        local first, last
        for x, c in ipairs(row) do
          T.eq(plain[y][x][1], c[1], "the text stays")
          if c[2] ~= plain[y][x][2] then
            first, last = first or x, x
          end
        end
        local shown = text_of(row)
        if first and y ~= at then -- Neovim leaves out the cell under the cursor
          text = text + 1
          seen[#seen + 1] = text_of(vim.list_slice(row, first, last))
          T.eq(vim.trim(shown), seen[#seen], how .. ": all of the text of a row, at width " .. width)
          T.eq(#shown:match("^%s*") + 1, first, how .. ": from where it starts")
          T.ok(row[last][1]:find("%S"), how .. ": and nothing after it: " .. shown)
        end
      end
      T.ok(text >= 8, "rows are selected: " .. text)
    end
    panel.close()
  end
end)

-- Loading bar ----------------------------------------------------------------------------

T.test("loading: a bar under the latest message, animated, and never in the text", function()
  H.fixture()
  screen(30)
  H.script({ plan = { { delay = 900, response = H.plan } } })
  sherpa.start("fix calc")
  local s = H.session()
  local lines = H.log_buffer()
  T.eq("Got it. Planning how to fix calc.", lines[#lines])
  T.eq(1, #bars())
  T.eq(#lines - 1, bars()[1][2], "on the last line")
  local rows = drawn()
  T.eq({ "", "You" }, { rows[1], rows[2] }, "a blank row below the title")
  T.ok(rows[#lines]:find("Planning how to fix calc", 1, true), "the acknowledgement comes first")
  T.eq("", rows[#lines + 1])
  T.eq("  ||||||||||||  Working on the plan", rows[#lines + 2], "then the bar and what goes on")
  local first, frames = ticks(), {}
  T.eq("####||||||||", first)
  T.wait(function()
    local now = ticks()
    T.eq({ 12, 4 }, { #now, select(2, now:gsub("#", "")) }, "always as many lit ticks: it is not a percentage")
    frames[now] = true
    return frames["|####|||||||"] and frames["||####||||||"]
  end, "the lit ticks to move to the right")
  T.eq(lines, H.log_buffer(), "no frame is added to the history")
  T.eq(1, #bars(), "one mark for all of them")
  s:log("agent", "On the way.")
  T.eq(#H.log_buffer() - 1, bars()[1][2], "it moves down with a new message")
  H.idle()
  T.eq(0, #bars())
  T.eq(nil, panel.timer)
  for _, r in ipairs(drawn()) do
    T.ok(not is_bar(r), "nothing is left on screen")
  end
end)

T.test("loading: gone however the turn ends", function()
  local function start(plan)
    H.fixture()
    H.script({ plan = { plan }, step = { H.fix }, ask = { { hang = true } } })
    sherpa.start("fix calc")
    return H.session()
  end
  local function gone(how)
    T.eq({ 0, nil, nil }, { #bars(), panel.timer, panel.loading }, how)
    local n = #panel.log_lines()
    vim.wait(350)
    T.eq({ 0, n }, { #bars(), #panel.log_lines() }, how .. ": and it stays away")
  end
  for how, plan in pairs({
    done = { delay = 20, response = H.plan },
    error = { delay = 20, error = "overloaded" },
    ["bad reply"] = { delay = 20, response = "no json" },
  }) do
    start(plan)
    T.eq(1, #bars(), how)
    H.idle()
    gone(how)
    H.session():stop()
  end
  for _, how in ipairs({ "cancel", "stop" }) do
    local s = start({ hang = true })
    T.eq(1, #bars(), how)
    s[how](s)
    gone(how)
    s:stop()
  end
  for _, mode in ipairs({ "keep", "nuke" }) do
    local s = start({ delay = 20, response = H.plan })
    H.idle()
    s:send("why?")
    T.eq(1, #bars(), mode)
    s:exit(mode)
    gone(mode)
  end
  -- A provider that cannot even start, and a sidebar that is hidden meanwhile.
  H.fixture()
  H.script({ plan = { H.plan } })
  local run = require("sherpa.provider").run
  require("sherpa.provider").run = function()
    error("broken cmd")
  end
  sherpa.start("fix calc")
  require("sherpa.provider").run = run
  T.eq("held", H.session().state)
  T.ok(H.log():find("the agent could not be started: .*broken cmd"))
  gone("a provider that throws")
  H.session():stop()
  start({ delay = 400, response = H.plan })
  sherpa.panel()
  vim.wait(320)
  sherpa.panel()
  T.eq(1, #bars(), "it is still there when the sidebar comes back")
  H.idle()
  gone("hidden in between")
end)

T.test("loading: comes into view wherever Chat is scrolled to, and its frames move nobody", function()
  H.fixture()
  screen()
  local s = H.to_change({ plan = { H.plan }, step = { H.fix }, ask = { { delay = 700, response = { type = "answer", text = "because" } } } })
  for i = 1, 30 do
    s:log("agent", "message " .. i .. " that is long enough to wrap in a narrow sidebar")
  end
  s:send("why?")
  local function last_row()
    local rows = vim.tbl_filter(function(r)
      return r ~= ""
    end, drawn())
    return rows[#rows]
  end
  T.ok(is_bar(last_row()), "a full log is scrolled up for it: " .. last_row())
  resize(30)
  T.ok(is_bar(last_row()), "also after a resize")
  H.idle()
  T.eq("  because", last_row())

  api.nvim_set_current_win(panel.log_win)
  vim.cmd("normal! gg10jzt")
  vim.cmd("doautocmd CursorMoved")
  s:send("sure?")
  T.ok(is_bar(last_row()), "a reader who scrolled back is taken to it: " .. last_row())
  vim.cmd("normal! gg10jzt")
  vim.cmd("doautocmd CursorMoved")
  local view, before = vim.fn.winsaveview(), drawn()
  local function same(when)
    local now = vim.fn.winsaveview()
    T.eq({ view.lnum, view.topline }, { now.lnum, now.topline }, when)
  end
  vim.wait(400)
  same("while it moves")
  local shown = drawn()
  T.eq(vim.list_slice(before, 1, 5), vim.list_slice(shown, 1, 5))
  for _, r in ipairs(shown) do
    T.ok(not is_bar(r), "it is below what the reader sees")
  end
  panel.stop_timer()
  same("when it goes away")
  H.idle()
  T.eq("  because", last_row(), "the answer is shown")
end)

T.test("loading: says what goes on now, on one row at every width", function()
  H.fixture()
  screen()
  H.script({
    plan = { { delay = 500, activity = "read", response = H.plan } },
    ask = { { hang = true, activity = "search" } },
  })
  sherpa.start("fix calc")
  T.wait(function()
    return table.concat(drawn(), "\n"):find("||  Reading project files", 1, true)
  end, "the activity on screen")
  local s = H.idle()
  T.eq(nil, H.log():find("Reading", 1, true), "it leaves nothing behind")
  local before = #panel.log_lines()
  s:send("why?")
  local function row()
    return vim.tbl_filter(is_bar, drawn())
  end
  T.eq({ "  ||||||||||||  Working on the reply" }, row(), "a new turn starts with what it is for")
  T.wait(function()
    return (row()[1] or ""):find("Searching the project", 1, true)
  end, "the search")
  for _, w in ipairs({ { 33, 8, "Searching the proje…" }, { 35, 8, "Searching the project" }, { 24, 5, "Searching the…" }, { 40, 12, "Searching the project" } }) do
    resize(w[1])
    T.eq({ "  " .. string.rep("|", w[2]) .. "  " .. w[3] }, row(), "at width " .. w[1])
    T.eq(w[2], #ticks())
  end
  T.eq(before + 3, #panel.log_lines(), "only the question was logged")
  s:cancel()
  T.eq({}, row(), "gone with the turn")
end)

T.test("activity: true to the events, and long enough to read", function()
  local activity = require("sherpa.activity")
  local a = activity.new("plan")
  local hold = activity.HOLD_MS
  local function at(ms)
    return activity.current(a, ms)
  end
  T.eq("Working on the plan", at(0))
  activity.push(a, nil)
  T.eq("Working on the plan", at(0))
  activity.push(a, "read")
  activity.push(a, nil) -- over within a millisecond
  T.eq("Reading project files", at(1))
  T.eq("Reading project files", at(hold))
  T.eq("Working on the plan", at(hold + 1))
  for _, what in ipairs({ "read", "search", "read", "search", "run", "web" }) do
    activity.push(a, what)
    activity.push(a, nil)
  end
  activity.push(a, "reply:plan")
  local t = hold + 1
  local seen = {}
  for i = 1, 3 do
    seen[i] = at(t + i * hold)
  end
  T.eq({ "Searching the web", "Drafting plan", "Drafting plan" }, seen, "a burst does not pile up")
  T.eq("Reviewing changes", activity.current(activity.new("final"), 0))
  for _, kind in ipairs({ "plan", "replan", "step", "revise", "ask", "review", "final" }) do
    T.ok(#activity.current(activity.new(kind), 0) <= 26, "brief")
    T.ok(activity.current(activity.new(kind), 0) ~= "Working", "every turn has its own words: " .. kind)
  end
  a = activity.new("plan")
  activity.push(a, "reply:something_new")
  T.eq("Working on the plan", activity.current(a, 0), "nothing is made up for what is not known")
  T.eq({ "read", "search", "tool" }, { activity.of_tool("Read"), activity.of_tool("Glob"), activity.of_tool("mcp__x__y") })
  T.eq({ "read", "search", "search", "run", "run" }, vim.tbl_map(activity.of_command, {
    "sed -n 1,20p a.lua", 'bash -lc "/usr/bin/rg add"', "ls", "npm test", "",
  }))
end)

-- Outcomes -----------------------------------------------------------------------------

local function count(text)
  return select(2, H.log():gsub(vim.pesc(text), ""))
end

T.test("outcomes: one short message per action, proposed and applied told apart", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local s = H.to_change({
    plan = { H.plan },
    step = { H.fix, H.doc },
    revise = { H.fix },
    review = { { type = "review", verdict = "approve", feedback = "Fine." } },
    ask = { { delay = 200, response = { type = "answer", text = "because" } } },
  })
  s:revise("again")
  H.idle()
  H.edit(s, 4, 4, { "  return b + a" })
  s:accept()
  H.idle()
  s:send("why?")
  s:cancel()
  s:accept()
  H.idle()
  s:discard()
  s:next()
  H.idle()
  s:accept()
  H.idle()
  T.eq("done", s.state)
  for _, text in ipairs({
    "Plan proposed: Fix add and document it.",
    "Starting step 1 of 3: Fix add.",
    "Proposed, not applied yet: Fix add (calc.lua:4)",
    "Revised proposal, not applied yet: Fix add (calc.lua:4)",
    "Review of your edit (approve), not applied yet: Fine.",
    "Cancelled while replying to you. Nothing new was applied.",
    "Applied and saved: Fix add (calc.lua)",
    "Discarded, not applied: Document add",
    "Applied and saved: Document add (calc.lua)",
    "Final Review passed: add works.",
    "2 changes applied in 1 file.",
  }) do
    T.eq(1, count(text), text)
  end
  T.eq(1, count("Step 1/3"), "one header per task, also after a revision")
  T.eq(1, count("Step 2/3"), "and after a discard")
  -- Guidance belongs to Status: nothing in Chat is drawn in the hint color.
  for _, m in ipairs(api.nvim_buf_get_extmarks(panel.log_buf, panel.ns, 0, -1, { details = true })) do
    T.ok(m[4].hl_group ~= "SherpaHint" and m[4].line_hl_group ~= "SherpaHint", "no gray text")
  end
  for _, gone in ipairs({ "then accept it", "You decide", "Continue to", "toggle edit", "waiting for your review" }) do
    T.eq(0, count(gone), gone)
  end
end)

T.test("outcomes: what the agent said along the way is not said twice", function()
  H.fixture()
  local answer = { messages = { "It subtracts.", "It subtracts." }, response = { type = "answer", text = "It  subtracts." } }
  local plan = { messages = { H.plan.summary }, response = H.plan }
  local s = H.to_change({ plan = { plan }, step = { { messages = { "add subtracted" }, response = H.fix } }, ask = { answer, answer } })
  T.eq({ 1, 1 }, { count(H.plan.summary), count("Plan proposed.") })
  T.eq(1, count("add subtracted"))
  s:send("why?")
  H.idle()
  T.eq(1, count("It subtracts."))
  s:send("really?")
  H.idle()
  T.eq(2, count("It subtracts."), "but every question gets its answer")
end)

T.test("outcomes: a decision is one message with its options, and guidance is in Status", function()
  H.fixture()
  vim.g.mapleader = " "
  local decision = { type = "decision", question = "Style?", options = { { label = "A", detail = "plain" }, { label = "B" } } }
  local s = H.to_change({ plan = { H.plan }, step = { decision, { error = "boom" }, H.fix } }, { mappings = { prefix = "<leader>s" } })
  T.ok(H.log():find("  I need a decision before going on: Style?\n  1. A: plain\n  2. B", 1, true))
  s:decide(1)
  H.idle()
  T.ok(H.foot():find("paused: continue or replan", 1, true) and H.foot():find("<leader>sa continue", 1, true))
  s:next()
  H.idle()
  H.edit(s, 4, 4, { "  return b + a" })
  T.ok(H.foot():find("your edits need a review", 1, true) and H.foot():find("<leader>sa send your edits for review", 1, true))
end)

-- What the user did ------------------------------------------------------------------------

--- The text of every You entry, in order.
local function mine()
  local out, on = {}, false
  for _, l in ipairs(panel.log_lines()) do
    if l == "You" then
      out[#out + 1], on = "", true
    elseif not l:find("^  ") then
      on = false
    elseif on then
      out[#out] = out[#out] .. (out[#out] ~= "" and "\n" or "") .. l:sub(3)
    end
  end
  return out
end

T.test("you: every decision and workflow command is one entry, typed text is kept", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local decision = { type = "decision", question = "Style?", options = { { label = "A", detail = "plain" }, { label = "B" } } }
  local calls = H.script({
    plan = { H.plan },
    replan = { H.plan },
    step = { decision, H.fix, H.fix, H.fix, H.fix, H.doc, { type = "done" } },
    revise = { H.fix },
    ask = { { type = "answer", text = "because" }, { hang = true } },
    review = { { type = "review", feedback = "Fine." } },
  })
  local want = {}
  --- Do something and expect just these entries for it.
  local function check(entries, fn)
    fn()
    if H.session() and H.session().busy and not H.session().hangs then
      H.idle()
    end
    vim.list_extend(want, entries)
    T.eq(want, mine())
  end
  check({ "Goal: fix calc" }, function()
    sherpa.start("fix calc")
  end)
  local s = H.session()
  check({ "why?" }, function()
    sherpa.chat("why?", false)
  end)
  check({ "Revise the plan: shorter" }, function()
    sherpa.revise("shorter")
  end)
  check({ "Discarded the plan." }, sherpa.discard)
  check({ "Continued." }, sherpa.accept)
  check({ "Accepted the plan." }, sherpa.accept)
  check({ "Decision: A (plain)" }, function()
    sherpa.decide("1")
  end)
  check({ "Revise: smaller" }, function()
    sherpa.revise("smaller")
  end)
  check({ "Discarded the change." }, sherpa.discard)
  check({ "Continued." }, sherpa.next)
  check({}, function()
    H.edit(s, 4, 4, { "  return b + a" })
  end)
  check({ "Sent my edits for review." }, sherpa.accept)
  s.hangs = true
  check({ "sure?" }, function()
    sherpa.chat("sure?", false)
  end)
  check({ "Cancelled the agent." }, sherpa.cancel)
  s.hangs = nil
  check({ "Asked for a new plan." }, function()
    s:replan("")
  end)
  check({ "Replan: other order" }, function()
    sherpa.replan("other order")
  end)
  check({ "Accepted the plan." }, sherpa.accept)
  check({ "Accepted the change." }, sherpa.accept)

  -- Looking around is not an entry, and neither is what was refused.
  check({}, function()
    for _, command in ipairs({ "goto", "back", "follow off", "follow on", "activity", "activity", "panel", "panel", "status", "cancel", "next", "decide 1", "exit sideways" }) do
      vim.cmd("silent Sherpa " .. command)
    end
    sherpa.exit()
    api.nvim_feedkeys(api.nvim_replace_termcodes("<Esc>", true, false, true), "x", false)
  end)
  check({ "Stopped the session." }, sherpa.stop)
  T.ok(calls[#calls].prompt:find("Asked to replan: other order", 1, true), "the agent is told as before")
end)

T.test("you: the agent does not repeat it, and a fix and an exit say what was chosen", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local issues = { type = "final_review", verdict = "issues", summary = "The comment is wrong.", unverified = {} }
  local s = H.to_change({ plan = { H.plan }, step = { H.fix, { type = "done" }, H.doc }, final = { issues } })
  T.eq({ "Goal: fix calc", "Accepted the plan." }, mine())
  T.ok(H.log():find("You\n  Accepted the plan.\n\nAgent\n  Starting step 1 of 3: Fix add.", 1, true), H.log())
  s:accept()
  H.idle()
  T.eq("held", s.state)
  s:next()
  H.idle()
  T.eq({ "Accepted the change.", "Asked for a fix." }, vim.list_slice(mine(), 3))
  -- A refused Nuke stays in the log of the session that goes on.
  local disk = H.read("calc.lua")
  disk[4] = "  return a * b"
  vim.fn.writefile(disk, "calc.lua")
  s:exit("nuke")
  T.ok(H.log():find("You\n  Chose Nuke.\n\nx Nuke refused.", 1, true), H.log())
  s:exit("keep")
  T.eq({ "Chose Nuke.", "Chose Save & Exit." }, vim.list_slice(mine(), 5))
end)

T.test("log: how a proposed plan begins has a color of its own, and nothing else has it", function()
  H.fixture()
  local bare = { type = "plan", summary = "", steps = H.plan.steps }
  local quoting = { type = "plan", summary = "Plan proposed: is `not` the prefix here.", steps = H.plan.steps }
  local calls = H.script({ plan = { H.plan, quoting, bare }, replan = { H.plan }, ask = { { type = "answer", text = "Plan proposed: no, only a question." } } })
  sherpa.start("fix calc")
  local s = H.idle()
  s:revise("shorter")
  H.idle()
  s:revise("shorter still")
  H.idle()
  s:send("Plan proposed: what is that?")
  H.idle()
  s:replan("other order")
  H.idle()
  T.eq(5, #calls)
  for _, width in ipairs({ 56, 24 }) do
    api.nvim_win_set_width(panel.log_win, width)
    vim.cmd("doautocmd WinResized")
    local found = {}
    for _, m in ipairs(api.nvim_buf_get_extmarks(panel.log_buf, panel.ns, 0, -1, { details = true })) do
      if m[4].hl_group == "SherpaPlanProposed" then
        T.eq({ 0, "Agent" }, { m[3], H.log_buffer()[m[2]] }, "inline, right under the name")
        found[#found + 1] = H.log_buffer()[m[2] + 1]:sub(1, m[4].end_col)
      end
    end
    T.eq({ "Plan proposed:", "Plan proposed:", "Plan proposed.", "New plan proposed:" }, found, "width " .. width)
  end
end)

T.test("log: that color follows the theme and differs from the text, the names and the code", function()
  local tgc = vim.o.termguicolors
  local function fg(name, gui)
    local d = api.nvim_get_hl(0, { name = name, link = false })
    return d[gui and "fg" or "ctermfg"] or "none"
  end
  sherpa.setup({ mappings = false })
  for _, gui in ipairs({ true, false }) do
    vim.o.termguicolors = gui
    for _, theme in ipairs({ "default", "habamax", "retrobox", "slate", "koehler", "evening" }) do
      for _, background in ipairs({ "dark", "light" }) do
        vim.o.background = background
        vim.cmd("colorscheme " .. theme)
        for _, other in ipairs({ "SherpaAgent", "SherpaAgentName", "SherpaUser", "SherpaCode" }) do
          T.ok(fg("SherpaPlanProposed", gui) ~= fg(other, gui), string.format("%s in %s, %s, gui %s", other, theme, background, tostring(gui)))
        end
      end
    end
  end
  -- A theme without colors for terminals, in which the first choice looks like a name.
  vim.cmd("highlight clear")
  for name, color in pairs({ Normal = 0xeeeeee, Special = 0xffaa00, DiagnosticWarn = 0xffaa00, Identifier = 0x0000ff, String = 0x00ff00 }) do
    api.nvim_set_hl(0, name, { fg = color })
  end
  vim.cmd("doautocmd ColorScheme")
  T.eq(0x00ff00, fg("SherpaPlanProposed", true))
  api.nvim_set_hl(0, "SherpaPlanProposed", { fg = 0x123456 })
  sherpa.setup_highlights()
  T.eq(0x123456, fg("SherpaPlanProposed", true), "the user can choose")
  vim.o.background = "dark"
  vim.cmd("colorscheme default")
  vim.o.termguicolors = tgc
end)
