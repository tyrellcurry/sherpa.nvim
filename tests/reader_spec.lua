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
  elseif req.kind == "step" then
    return { hang = true }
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
    T.ok(now.winline >= top and now.winline <= height, "not on a border row: " .. vim.inspect(now))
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
    local wrapped = LONG
    T.eq({ wrapped .. "\n", "V" }, yank("GkVy"), "one wrapped message line, with no breaks in it")
    T.eq({ wrapped .. "\n", "V" }, yank("Gkyy"), "also without a selection")
    T.eq({ "first line\n" .. wrapped .. "\nlast line\n", "V" }, yank("GVkkkkkky"), "k goes over the wraps")

    -- From the start of the text to two displayed rows below it.
    t.keys("Gk0v")
    walk(t, "j", 2, 1)
    T.eq("v", t.lua("return where()").mode)
    local got = yank("y")
    T.eq("v", got[2])
    T.ok(vim.startswith(LONG, got[1]) and #got[1] > 60 and not got[1]:find("\n"), "a part of the line: " .. got[1])
    T.eq({ LONG, "v" }, yank("Gk0v4j$hy"), "all of it")
    T.eq("first line\n", yank("G6k0V3jky")[1]:match("^[^\n]*\n"))
    T.eq("fir\nThe", yank("G6k0<C-v>jlly")[1], "a block")
    T.eq({ "first line\n" .. wrapped .. "\n", "V" }, yank("G6kyj"), "an operator still takes whole lines")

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
      t.lua("S:send('why?')")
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
      t.see("the answer, as soon as the selection is over", function(rows)
        return tui.find(rows, "the answer") and not rows[1]:find("new below", 1, true)
      end)
    end
    -- An operator that waits for its motion.
    t.keys("G0wy")
    local before = t.lua(STATE)
    t.lua("S:log('agent', 'more')")
    T.eq({ before[1], before[2] }, { t.lua("return vim.fn.line('.')"), t.lua("return vim.fn.col('.') - 1") })
    t.keys("<Esc>")
    vim.wait(40)
    T.eq(t.lua("return vim.fn.line('$')"), t.lua("return vim.fn.line('.')"), "it is shown when the operator is given up")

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

-- New Agent messages --------------------------------------------------------------------------

local sent = 0

--- Log an Agent message of `n` numbered words, and check that Chat shows all of it, or as
--- much of its end as there is room for.
--- @return boolean cut whether it is too long
local function arrives(t, n, sep, when)
  sent = sent + 1 -- in every word, to tell this message from the ones before it
  local id = "m" .. sent .. "w"
  local room, need = unpack(t.lua([[
    local id, n, sep, words = ...
    for i = 1, n do words[i] = id .. i .. '.' end
    local win = vim.api.nvim_get_current_win
    local before = { win(), vim.api.nvim_get_mode().mode, vim.api.nvim_win_call(CODE_WIN, vim.fn.winsaveview) }
    S:log('agent', table.concat(words, sep))
    SAME = vim.deep_equal(before, { win(), vim.api.nvim_get_mode().mode, vim.api.nvim_win_call(CODE_WIN, vim.fn.winsaveview) })
    -- The rows of the message as Neovim counts them, with the name above it.
    local last = vim.api.nvim_buf_line_count(P.log_buf)
    local from = last
    while vim.fn.getbufline(P.log_buf, from)[1] ~= 'Agent' do from = from - 1 end
    local rows = vim.api.nvim_win_text_height(P.log_win, { start_row = from - 1, end_row = last - 1 }).all
    return { vim.api.nvim_win_get_height(P.log_win) - 2, rows } -- without the title and the blank row
  ]], id, n, sep, {}))
  T.ok(t.lua("return SAME"), "the focus, the mode and the code window stay, " .. when)

  local function check()
    local rows, seen = {}, {}
    for i, row in ipairs(t.rows()) do
      rows[i] = vim.trim((row:gsub("^┃", "")))
    end
    local first
    for i = 3, room + 2 do
      for w in rows[i]:gmatch(id .. "(%d+)%.") do
        seen[#seen + 1] = tonumber(w)
        first = first or i
      end
    end
    T.eq(n, seen[#seen], "the end is in view")
    for i = 2, #seen do
      T.eq(seen[i - 1] + 1, seen[i], "nothing is left out")
    end
    -- A paragraph that takes the whole window is all there, instead of the blank row above it.
    local full = rows[2] ~= "" and not t.lua("return P.pins.log_gap ~= nil")
    if full then
      T.eq({ true, room + 1 }, { rows[2]:find(id .. "1.", 1, true) == 1, need - 1 }, "from its first word")
    end
    T.eq({ full and rows[2] or "", "" }, { rows[2], rows[room + 3] }, "the blank rows stay")
    if need <= room then
      T.eq({ 1, "Agent" }, { seen[1], rows[first - 1] }, "all of it is in view, with the name")
    else
      -- With one row too few only the name is left out.
      T.ok(seen[1] > 1 or need == room + 1, "no more than its end fits")
      T.ok(first == 3 and rows[room + 2] ~= "", "its end fills Chat")
    end
  end
  local ok, err
  vim.wait(1000, function()
    ok, err = pcall(check)
    return ok
  end, 5)
  T.ok(ok, string.format("%s, %d words: %s\n%s", when, n, err, t.screen()))
  return need > room
end

T.test("reader: a new message is always shown, whole if it fits and else its end", function()
  for _, size in ipairs({ { 40, 56 }, { 40, 24 }, { 24, 56 }, { 24, 30 } }) do
    with({ lines = size[1] }, function(t)
      t.lua("CODE_WIN = require('sherpa.nav').editor_win() vim.api.nvim_win_set_width(P.log_win, ...)", size[2])
      vim.wait(40)
      T.eq(size[2], t.lua("return vim.api.nvim_win_get_width(P.log_win)"))
      fill(t, 6)
      local places = {
        { "from the code, Chat at its end", "", false },
        { "from the code, Chat scrolled up", "gg", false },
        { "in Chat, scrolled up", "gg5j", true },
        { "in Chat, in the middle of a message", "Gkkkk", true },
        { "in Chat, at its end", "G", true },
      }
      local cut, whole = 0, 0
      for _, n in ipairs({ 1, 40, 60, 83, 93, 130, 200, 260 }) do
        for i, place in ipairs(places) do
          focus(t)
          t.keys(place[2] == "" and "G" or place[2])
          if not place[3] then
            t.lua("vim.api.nvim_set_current_win(CODE_WIN)")
          end
          -- One wrapped paragraph, and several short lines.
          local long = arrives(t, n, (n + i) % 2 == 0 and " " or i % 2 == 0 and "\n" or " and ", string.format("%dx%d %s", size[1], size[2], place[1]))
          cut, whole = cut + (long and 1 or 0), whole + (long and 0 or 1)
        end
      end
      T.ok(cut > 0 and whole > 0, "both were tried")
    end)
  end
end)

T.test("reader: every new entry and the loading bar move Chat, the timer and a refresh do not", function()
  with({}, function(t)
    fill(t, 8)
    focus(t)
    local function still(place, when)
      T.eq(place, t.lua(STATE), when)
    end
    t.keys("gg12j")
    local place = t.lua(STATE)
    t.lua("S:refresh()")
    still(place, "a refresh")
    for _, kind in ipairs({ "user", "agent", "warn", "error", "step" }) do
      t.keys("gg12j")
      t.lua("S:log(..., 'news')", kind)
      T.eq(t.lua("return { vim.fn.line('$'), 'n' }"), t.lua("return { vim.fn.line('.'), vim.api.nvim_get_mode().mode }"), kind)
    end
    t.keys("gg12j")
    t.lua("S:send('why?')")
    t.see("the loading bar", function(rows)
      return tui.find(rows, "||||||||||||")
    end)
    t.keys("gg12j")
    place = t.lua(STATE)
    vim.wait(200)
    still(place, "its frames")
    t.see("the answer", function(rows)
      return tui.find(rows, "the answer")
    end)
    T.eq(t.lua("return P.log_win"), t.lua("return vim.api.nvim_get_current_win()"))

    -- Once it was shown, the reader is free to go. Nothing takes them back to it.
    local tick = "P.last.busy = { kind = 'ask', started = vim.uv.now(), activity = require('sherpa.activity').new('ask') } P.render(P.last)"
    t.lua(tick)
    t.keys("10k")
    place = t.lua(STATE)
    vim.wait(1300) -- the seconds in Status count too
    still(place, "after the timer")
    t.lua("P.last.busy = nil P.stop_timer() P.render(P.last)")
    still(place, "after the turn")
    t.keys("5k")
    local lines = t.lua("return table.concat(vim.fn.getline('.', vim.fn.line('.') + 1), '\\n') .. '\\n'")
    t.keys("yj")
    T.eq(lines, t.lua("return vim.fn.getreg('\"')"), "copying works as before")
  end)
end)

T.test("reader: a message waits for a selection, a search or a command in Chat to end", function()
  with({}, function(t)
    fill(t, 8)
    focus(t)
    for what, keys in pairs({ ["a yank"] = { "ggjVjj", "y" }, ["a search"] = { "ggj/Message", "<CR>" }, ["a range"] = { "ggj:.,.+1y", "<CR>" } }) do
      t.keys(keys[1])
      local place = t.lua(STATE)
      t.lua("S:log('agent', 'late news')")
      local now = t.lua(STATE)
      T.eq({ place[1], place[3], place[5], place[6] }, { now[1], now[3], now[5], now[6] }, what)
      t.keys(keys[2])
      t.see("the message after " .. what, function(rows)
        return tui.find(rows, "late news")
      end)
      T.eq(t.lua("return vim.fn.line('$')"), t.lua("return vim.fn.line('.')"))
      if what == "a range" then
        T.eq(t.lua("return table.concat(vim.fn.getline(3, 4), '\\n') .. '\\n'"), t.lua("return vim.fn.getreg('\"')"), what)
      end
    end
  end)
end)

T.test("reader: the Overview is not redrawn under a selection", function()
  with({}, function(t)
    t.lua("vim.api.nvim_set_current_win(P.plan_win)")
    t.keys("gg")
    t.keys("jVj")
    local before = t.lua(STATE)
    local text = t.lua("return P.plan_lines()")
    t.lua("S:send('why?')")
    T.eq({ before, text }, { t.lua(STATE), t.lua("return P.plan_lines()") })
    t.see("a live Status", function(rows)
      return tui.find(rows, "Status  ● replying to you")
    end)
    t.keys("y")
    T.eq(" ○ 0. Plan, waiting for your approval\n ○ 1. Task title 1\n", t.lua("return vim.fn.getreg('\"')"))
    t.see("the commands of the new state", function(rows)
      return tui.find(rows, "<leader>ss Focus chat")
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
      return tui.find(rows, "Planned Tasks  step 1 of 3") and tui.find(rows, "Cancel agent")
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

--- The rows of Chat on the screen, from below its title to the one above the Message box.
local function chat_rows(t)
  vim.wait(40)
  local rows = t.rows()
  local out = {}
  for i = 2, t.lua("return vim.api.nvim_win_get_height(P.log_win)") + 1 do
    out[#out + 1] = (rows[i]:gsub("^┃", ""))
  end
  return out
end

local function padded(t, when)
  local rows = chat_rows(t)
  local text = when .. ":\n" .. table.concat(rows, "\n")
  T.eq("", rows[1], "a blank row under the title, " .. text)
  T.ok(rows[2] ~= "", "and only one, " .. text)
  T.eq("", rows[#rows], "a blank row above the Message box, " .. text)
  -- Two only when the cursor is on the separator, or there is nothing more to scroll to.
  if t.lua("return vim.fn.line('w0', P.log_win) > 1 and vim.fn.line('w$', P.log_win) < vim.fn.line('$', P.log_win) and vim.fn.getbufline(P.log_buf, vim.api.nvim_win_get_cursor(P.log_win)[1])[1] ~= ''") then
    T.ok(rows[#rows - 1] ~= "", "and only one there, " .. text)
  end
  return rows
end

T.test("reader: one blank row at both borders of Chat, wherever it is scrolled to", function()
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
    -- The wheel, over a Chat that does not have the focus.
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
    t.lua("S:send('why?')")
    t.keys("G")
    rows = padded(t, "with the loading bar")
    T.ok(rows[#rows - 1]:find("||||", 1, true) or rows[#rows - 2]:find("||||", 1, true), "which is in view:\n" .. table.concat(rows, "\n"))
  end)
end)

T.test("reader: the end of Chat cannot be scrolled under the blank row at the top", function()
  with({ lines = 24 }, function(t)
    fill(t, 6)
    focus(t)
    for _, key in ipairs({ "<C-f>", "<C-e>", "zt" }) do
      t.keys("G$")
      for _ = 1, 15 do
        t.keys(key)
        T.ok(t.lua("return where()").winline >= 2, key .. ": " .. vim.inspect(t.lua("return where()")))
      end
      T.ok(chat_rows(t)[2]:find("too.", 1, true), key .. ": the last row stays:\n" .. table.concat(chat_rows(t), "\n"))
    end
  end)
end)

T.test("reader: the layout has its share, with Status at the bottom, while Chat is scrolled", function()
  with({ steps = 22 }, function(t)
    fill(t, 6)
    focus(t)
    t.keys("gg")
    local h = t.lua("return vim.tbl_map(vim.api.nvim_win_get_height, { P.log_win, P.input_win, P.plan_win })")
    T.eq(math.floor((h[1] + h[2] + h[3]) * 0.4 + 0.5), h[3])
    t.see("both", function(rows)
      local at = tui.find(rows, "─ Overview ─ Demo ──")
      return at and rows[at + 1] == "" and rows[at + 2]:find("Planned Tasks", 1, true) and rows[37]:find("^─ Status  ■ waiting")
    end)
  end)
end)
