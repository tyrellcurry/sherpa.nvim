-- Reading in the sidebar: j and k by displayed row, the blank rows at the borders, and
-- selections and yanks that an update leaves alone. With real keys, see tui.lua.
local tui = require("tui")

local CHILD = [[
vim.cmd("runtime plugin/sherpa.lua")
vim.o.swapfile, vim.o.laststatus = false, 3
-- What a config may set, and what must not get into the sidebar.
vim.o.scrolloff, vim.o.showbreak, vim.o.linebreak, vim.o.smoothscroll = 999, "> ", true, false
vim.g.mapleader = " "
local steps = {}
for i = 1, STEPS do
  steps[i] = { title = "Task title " .. i }
end
require("sherpa").setup({ provider = "fake", providers = { fake = { script = function(req)
  if req.kind == "plan" then
    return { response = { type = "plan", summary = "Many tasks.", steps = steps } }
  end
  return { delay = 400, response = { type = "answer", text = "the answer" } }
end } } })
require("sherpa").start("fix calc")
S = require("sherpa").session
P = require("sherpa.panel")

--- Where the cursor is: its displayed row in the whole text as Neovim counts it, the row of
--- the window it is on, and the position.
function where()
  local win, l, c = 0, vim.fn.line("."), vim.fn.col(".")
  local rows = 1
  if vim.wo.wrap then
    rows = vim.api.nvim_win_text_height(win, { end_row = l - 1, end_vcol = math.max(1, vim.fn.virtcol({ l, c }, 1)[2]) }).all
  else
    rows = l
  end
  return { row = rows, winline = vim.fn.winline(), lnum = l, col = c, mode = vim.api.nvim_get_mode().mode }
end
]]

local LONG = "The banner sits in src/apps/workspace/insights/Insights.tsx and renders after the heading, "
  .. "so the smallest change is to move it below the view heading and to update both tests, größe 名前 too."

local function with(opts, fn)
  tui.with((CHILD:gsub("STEPS", tostring(opts.steps or 2))), 120, opts.lines or 40, function(t)
    t.lua("vim.wait(1000, function() return not S.busy end)")
    fn(t)
  end)
end

--- Add `n` messages that wrap, with blank rows between them.
local function fill(t, n)
  t.lua("for i = 1, ... do S:log('agent', 'Message ' .. i .. '. ' .. select(2, ...)) end", n, LONG)
end

local function focus(t)
  t.lua("vim.api.nvim_set_current_win(P.log_win)")
end

--- Press `key` `n` times. Every press moves by one displayed row, and the cursor stays off
--- the blank rows at the borders.
local function walk(t, key, n, by)
  local at = t.lua("return where()")
  local height = t.lua("return vim.api.nvim_win_get_height(0) - 1")
  for i = 1, n do
    t.keys(key)
    local now = t.lua("return where()")
    T.eq(at.row + by, now.row, string.format("press %d of %s, from %s to %s", i, key, vim.inspect(at), vim.inspect(now)))
    local top = t.lua("return P.pins.log_gap ~= nil") and 2 or 1
    T.ok(now.winline >= top and now.winline <= height - 1, "not on a border row: " .. vim.inspect(now))
    at = now
  end
end

T.test("reader: j and k move one displayed row, also across wraps and scrolling", function()
  with({}, function(t)
    fill(t, 12)
    focus(t)
    t.keys("gg")
    T.eq(2, t.lua("return where()").lnum, "the blank row at the top is not a place to be")
    walk(t, "j", 70, 1)
    walk(t, "k", 70, -1)
    t.keys("k")
    T.eq(2, t.lua("return where()").lnum, "and k does not get there")
    t.keys("G")
    walk(t, "k", 30, -1)
    t.keys("gg")
    walk(t, "\27[B", 12, 1)
    walk(t, "\27[A", 12, -1)
  end)
end)

T.test("reader: j and k keep the column, also where a row is shorter or ends in blanks", function()
  with({}, function(t)
    t.lua("S:log('agent', ...)", LONG)
    focus(t)
    -- The longest row of the message, with the cursor near its end.
    t.keys("G$k0")
    for _, col in ipairs({ 3, 30, 47, 51, 53 }) do
      t.lua([[
        vim.api.nvim_win_set_cursor(0, { vim.fn.line("$"), 0 })
        vim.cmd("normal! " .. ... .. "l")
      ]], col)
      walk(t, "j", 3, 1)
      walk(t, "k", 3, -1)
      T.eq(col + 1, t.lua("return where()").col, "back in the same column")
    end
    t.lua('vim.api.nvim_win_set_cursor(0, { vim.fn.line("$"), 0 })')
    t.keys("$")
    local last = t.lua("return where()")
    walk(t, "k", 3, -1)
    walk(t, "j", 3, 1)
    T.eq(last.col, t.lua("return where()").col, "$ stays at the end of the row")
  end)
end)

T.test("reader: counts go by displayed rows, and stop at the ends", function()
  with({}, function(t)
    fill(t, 4)
    focus(t)
    t.keys("gg")
    local from = t.lua("return where()").row
    t.keys("9j")
    T.eq(from + 9, t.lua("return where()").row)
    t.keys("4k")
    T.eq(from + 5, t.lua("return where()").row)
    t.keys("999j")
    T.eq(t.lua("return vim.api.nvim_win_text_height(0, {}).all") - t.lua("return P.loading or 0"), t.lua("return where()").row)
    t.keys("999k")
    T.eq(from, t.lua("return where()").row)
  end)
end)

T.test("reader: a paragraph that is taller than the window can be read to its end", function()
  with({ lines = 30 }, function(t)
    t.lua("S:log('agent', (('many words '):rep(200)))")
    focus(t)
    t.keys("gg")
    local total = t.lua("return vim.api.nvim_win_text_height(0, {}).all")
    walk(t, "j", total - 2, 1)
    T.eq(true, t.lua("return P.pins.log_gap ~= nil"), "with the blank row under the title")
    walk(t, "k", total - 2, -1)
    t.keys("GG0")
    local first = t.lua("return where()")
    T.eq({ 1, false }, { first.winline, t.lua("return P.pins.log_gap ~= nil") }, "which gives way to the first row of the paragraph")
  end)
end)

T.test("reader: visual selections by row, character and block yank the text as it was written", function()
  with({}, function(t)
    t.lua("S:log('agent', 'first line\\n' .. ... .. '\\nlast line')", LONG)
    focus(t)
    local function yank(keys)
      t.lua("vim.fn.setreg('\"', '')")
      t.keys(keys)
      T.eq("n", t.lua("return where()").mode)
      return t.lua("return { vim.fn.getreg('\"'), vim.fn.getregtype('\"') }")
    end
    local wrapped = "  " .. LONG
    T.eq({ wrapped .. "\n", "V" }, yank("GkVy"), "one wrapped message line, with no breaks in it")
    T.eq({ wrapped .. "\n", "V" }, yank("Gkyy"), "also without a selection")
    T.eq({ "  first line\n" .. wrapped .. "\n  last line\n", "V" }, yank("GVkkkkkky"), "k goes over the wraps")

    -- From the start of the text to two displayed rows below it.
    t.keys("Gk0wv")
    walk(t, "j", 2, 1)
    T.eq("v", t.lua("return where()").mode)
    local got = yank("y")
    T.eq("v", got[2])
    T.ok(vim.startswith(LONG, got[1]) and #got[1] > 60 and not got[1]:find("\n"), "a part of the line: " .. got[1])
    T.eq({ LONG, "v" }, yank("Gk0wv4j$hy"), "all of it")
    T.eq("  first line\n", yank("G6k0V3jky")[1]:match("^[^\n]*\n"))
    T.eq({ "fir\nThe", "\0223" }, yank("G6k0w<C-v>jlly"), "a block")
    T.eq({ "  first line\n" .. wrapped .. "\n", "V" }, yank("G6kyj"), "an operator still takes whole lines")

    -- The blank row at the top is not output.
    t.keys("gg")
    T.eq("You\n", yank("VGy")[1]:match("^[^\n]*\n"))
    t.keys("G")
    t.keys("V")
    t.keys("gg")
    T.eq("You\n", yank("y")[1]:match("^[^\n]*\n"))
    t.keys("ggVG")
    T.eq("You\n", yank("y")[1]:match("^[^\n]*\n"), "also when all of it is typed at once")

    T.eq(false, t.lua("return vim.bo.modifiable"))
    local before = t.lua("return P.log_lines()")
    t.keys("ddxp")
    t.keys("<Esc>")
    T.eq(before, t.lua("return P.log_lines()"), "read-only")
  end)
end)

T.test("reader: the Overview is read, selected and yanked the same way", function()
  with({ steps = 22 }, function(t)
    t.lua("vim.api.nvim_set_current_win(P.plan_win)")
    t.keys("gg")
    T.eq(2, t.lua("return where()").lnum)
    local function step(key, n, by)
      local last = t.lua("return vim.api.nvim_win_get_height(0) - 1 - P.foot")
      for _ = 1, n do
        local at = t.lua("return where()").lnum
        t.keys(key)
        local now = t.lua("return where()")
        T.eq(at + by, now.lnum, key)
        T.ok(now.winline >= 2 and now.winline <= last, "in view: " .. vim.inspect(now))
      end
    end
    step("j", 24, 1)
    step("k", 24, -1)
    t.keys("5j")
    T.eq(7, t.lua("return where()").lnum)
    t.keys("Vjjy")
    T.eq(" ○ 4. Task title 4\n ○ 5. Task title 5\n ○ 6. Task title 6\n", t.lua("return vim.fn.getreg('\"')"))
    T.eq(false, t.lua("return vim.bo.modifiable"))
  end)
end)

-- Updates --------------------------------------------------------------------------------

local STATE = [[
  local v = vim.fn.winsaveview()
  return { v.lnum, v.col, v.topline, v.skipcol, vim.fn.getpos("v"), vim.api.nvim_get_mode().mode }
]]

T.test("reader: updates leave the cursor and a selection where they are", function()
  with({ steps = 2 }, function(t)
    fill(t, 3)
    focus(t)
    for _, sel in ipairs({ { "Vk", "V" }, { "vkk", "v" }, { "<C-v>k", "\22" } }) do
      -- On the last line, which is where the log follows new output.
      t.keys("G0w")
      t.keys(sel[1])
      t.keys("jj")
      local before = t.lua(STATE)
      T.eq(sel[2], before[6])
      t.lua("S:ask('why?')")
      T.eq(before, t.lua(STATE), sel[2] .. ": a new message and the loading bar")
      vim.wait(200)
      t.lua("S:refresh()")
      T.eq(before, t.lua(STATE), sel[2] .. ": its frames")
      t.lua("vim.wait(1500, function() return not S.busy end)")
      T.eq(before, t.lua(STATE), sel[2] .. ": the answer, and the bar that goes away")
      t.see("the note that there is more", function(rows)
        return rows[1]:find("new below (G)", 1, true)
      end)
      t.keys("<Esc>")
    end
    -- An operator that waits for its motion.
    t.keys("G0wy")
    local before = t.lua(STATE)
    t.lua("S:log('agent', 'more')")
    T.eq({ before[1], before[2] }, { t.lua("return vim.fn.line('.')"), t.lua("return vim.fn.col('.') - 1") })
    t.keys("<Esc>")

    -- Without new text the column stays too.
    t.keys("G0ww")
    before = t.lua(STATE)
    t.lua("S:refresh() P.to_tail()")
    T.eq({ before[1], before[2] }, { t.lua("return vim.fn.line('.')"), t.lua("return vim.fn.col('.') - 1") })
    -- And in normal mode the end of the log is still followed.
    t.lua("S:log('agent', 'the end')")
    T.eq(t.lua("return vim.fn.line('$')"), t.lua("return vim.fn.line('.')"))
  end)
end)

T.test("reader: the Overview is not redrawn under a selection", function()
  with({}, function(t)
    t.lua("vim.api.nvim_set_current_win(P.plan_win)")
    t.keys("gg")
    t.keys("jVj")
    local before = t.lua(STATE)
    local text = t.lua("return P.plan_lines()")
    t.lua("S:ask('why?')")
    T.eq({ before, text }, { t.lua(STATE), t.lua("return P.plan_lines()") })
    t.see("a live Status", function(rows)
      return tui.find(rows, "Status  ● answering your question")
    end)
    t.keys("y")
    T.eq(" ○ 0. Plan, waiting for your approval\n ○ 1. Task title 1\n", t.lua("return vim.fn.getreg('\"')"))
    t.see("the commands of the new state", function(rows)
      return tui.find(rows, "cancel the agent")
    end)
  end)
end)

T.test("reader: the Overview is drawn again after an operator that was given up", function()
  with({}, function(t)
    t.lua("vim.api.nvim_set_current_win(P.plan_win)")
    t.keys("ggjy")
    T.eq("no", t.lua("return vim.api.nvim_get_mode().mode"))
    t.lua("S:accept()")
    t.keys("<Esc>")
    t.see("the accepted plan", function(rows)
      return tui.find(rows, "Planned Tasks  step 1 of 3") and tui.find(rows, "cancel the agent")
    end)
  end)
end)

T.test("reader: a copy of a section in another window scrolls on its own", function()
  with({ steps = 22, lines = 50 }, function(t)
    fill(t, 6)
    for _, win in ipairs({ "log_win", "plan_win" }) do
      t.lua("vim.api.nvim_set_current_win(P." .. win .. ") vim.cmd('vsplit | vertical resize 30') COPY = vim.api.nvim_get_current_win()")
      T.eq(true, t.lua("return COPY ~= P.log_win and COPY ~= P.plan_win"))
      t.keys("gg")
      for _ = 1, 12 do
        local at = t.lua("return where()")
        t.keys("j")
        T.eq(at.row + 1, t.lua("return where()").row, win)
      end
      T.eq(1, t.lua("return vim.fn.line('w0')"), "it has no pinned rows to scroll for")
      t.lua("vim.cmd('close')")
    end
  end)
end)

-- Blank rows at the borders ----------------------------------------------------------------

--- The rows of Comms on the screen, from below its title to above its bottom border.
local function comms(t)
  vim.wait(40)
  local rows = t.rows()
  local out = {}
  for i = 2, t.lua("return vim.api.nvim_win_get_height(P.log_win)") do
    out[#out + 1] = (rows[i]:gsub("^┃", ""))
  end
  return out
end

local function padded(t, when)
  local rows = comms(t)
  local text = when .. ":\n" .. table.concat(rows, "\n")
  T.eq("", rows[1], "a blank row under the title, " .. text)
  T.ok(rows[2] ~= "", "and only one, " .. text)
  T.eq("", rows[#rows], "a blank row above the bottom border, " .. text)
  -- Two only when the cursor is on the separator, or there is nothing more to scroll to.
  if t.lua("return vim.fn.line('w0', P.log_win) > 1 and vim.fn.line('w$', P.log_win) < vim.fn.line('$', P.log_win) and vim.fn.getbufline(P.log_buf, vim.api.nvim_win_get_cursor(P.log_win)[1])[1] ~= ''") then
    T.ok(rows[#rows - 1] ~= "", "and only one there, " .. text)
  end
  return rows
end

T.test("reader: one blank row at both borders of Comms, wherever it is scrolled to", function()
  with({}, function(t)
    fill(t, 12)
    padded(t, "at the end, from the code")
    focus(t)
    local rows = padded(t, "at the end")
    T.ok(rows[#rows - 1] ~= "", "the text ends right above it")
    t.keys("G")
    padded(t, "G")
    for i = 1, 25 do
      t.keys("<C-y>")
      padded(t, "<C-y> " .. i)
    end
    for i = 1, 12 do
      t.keys("<C-e>")
      -- The cursor may be pushed onto a separator: it is not taken off it.
      if t.lua("return vim.fn.getline('.')") ~= "" then
        padded(t, "<C-e> " .. i)
      end
    end
    -- The wheel, over a Comms that does not have the focus.
    t.lua("vim.o.mouse = 'a' vim.cmd('wincmd h')")
    for i, button in ipairs({ 64, 64, 64, 65, 64, 64, 65, 65 }) do
      t.keys(string.format("\27[<%d;100;10M", button))
      padded(t, "wheel " .. i)
    end
    focus(t)
    for _, key in ipairs({ "<C-u>", "<C-u>", "<C-d>", "<C-b>", "gg", "<C-f>", "G" }) do
      t.keys(key)
      padded(t, key)
    end
    for i = 1, 30 do
      t.keys("k")
      padded(t, "k " .. i)
    end
    t.lua("S:ask('why?')")
    t.keys("G")
    rows = padded(t, "with the loading bar")
    T.ok(rows[#rows - 1]:find("||||", 1, true) or rows[#rows - 2]:find("||||", 1, true), "which is in view:\n" .. table.concat(rows, "\n"))
  end)
end)

T.test("reader: the end of Comms cannot be scrolled under the blank row at the top", function()
  with({ lines = 24 }, function(t)
    fill(t, 6)
    focus(t)
    for _, key in ipairs({ "<C-f>", "<C-e>", "zt" }) do
      t.keys("G$")
      for _ = 1, 15 do
        t.keys(key)
        T.ok(t.lua("return where()").winline >= 2, key .. ": " .. vim.inspect(t.lua("return where()")))
      end
      T.ok(comms(t)[2]:find("too.", 1, true), key .. ": the last row stays:\n" .. table.concat(comms(t), "\n"))
    end
  end)
end)

T.test("reader: the layout has its share, with Status at the bottom, while Comms is scrolled", function()
  with({ steps = 22 }, function(t)
    fill(t, 6)
    focus(t)
    t.keys("gg")
    local h = t.lua("return { vim.api.nvim_win_get_height(P.log_win), vim.api.nvim_win_get_height(P.plan_win) }")
    T.eq(math.floor((h[1] + h[2]) * 0.4 + 0.5), h[2])
    t.see("both", function(rows)
      local at = tui.find(rows, "─ Overview ──")
      return at and rows[at + 1] == "" and rows[at + 2]:find("Planned Tasks", 1, true) and rows[37]:find("^─ Status  ■ waiting")
    end)
  end)
end)
