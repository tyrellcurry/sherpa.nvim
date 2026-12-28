-- Chat always shows what is new, whoever it is from, and the loading bar when it appears. The
-- focus, the draft, a selection and the code stay as they are. On a real screen, see tui.lua.
local tui = require("tui")

local CHILD = [[
vim.cmd("runtime plugin/sherpa.lua")
vim.o.swapfile, vim.o.laststatus = false, 3
vim.g.mapleader = " "
local d = vim.fn.tempname() vim.fn.mkdir(d, "p") vim.cmd.cd(d)
local code = { "local M = {}", "", "function M.add(a, b)", "  return a - b", "end", "", "return M" }
for i = 1, 60 do code[#code + 1] = "-- line " .. i end
vim.fn.writefile(code, "calc.lua")
vim.cmd.edit("calc.lua")
require("sherpa").setup({ provider = "fake", providers = { fake = { script = function(req)
  if req.kind == "plan" then
    return { response = { type = "plan", summary = "A plan.", steps = { { title = "Fix add" } } } }
  elseif req.kind == "step" then
    return { response = { type = "change", step = 1, step_complete = true, title = "Fix add", explanation = "add subtracted", file = "calc.lua", edits = { { search = "  return a - b\n", replace = "  return a + b\n" } } } }
  elseif req.kind == "review" then
    return { delay = 500, response = { type = "review", verdict = "approve", feedback = "Fine by me." } }
  end
  return { hang = true, activity = "search" }
end } } })
require("sherpa").start("fix calc")
S = require("sherpa").session
P = require("sherpa.panel")
CHAT = require("sherpa.chat")
CODE = require("sherpa.nav").editor_win()
vim.wait(1000, function() return not S.busy end)
LONG = "The banner sits in src/apps/workspace/insights/Insights.tsx and renders after the heading, so the smallest change is to move it. "
function FILL(n) for i = 1, n do S:log("agent", "Message " .. i .. ". " .. LONG) end end
--- Everything that a new message leaves alone.
function USER()
  local mode = vim.api.nvim_get_mode().mode
  return { vim.api.nvim_get_current_win(), mode, mode:find("^[vV\22]") and vim.fn.getpos("v") or false,
    vim.api.nvim_win_call(CODE, vim.fn.winsaveview), vim.api.nvim_buf_get_lines(CHAT.buf, 0, -1, false),
    vim.api.nvim_win_get_cursor(P.input_win), CHAT.context and CHAT.where(CHAT.context) or "" }
end
--- Scroll Chat back to its start, or to where `keys` go from there.
function UP(keys) vim.api.nvim_win_call(P.log_win, function() vim.cmd("normal! gg" .. (keys or "")) end) end
function VIEW() return vim.api.nvim_win_call(P.log_win, vim.fn.winsaveview) end
]]

--- The rows of Chat on the screen, from below its title to the one above the Message box.
local function chat_rows(t)
  local rows, out = t.rows(), {}
  for i = 2, t.lua("return vim.api.nvim_win_get_height(P.log_win)") do
    out[#out + 1] = vim.trim((rows[i]:gsub("^┃", "")))
  end
  return out
end

--- Wait until Chat ends with `text`, or with the loading bar and `text` above it.
local function ends_with(t, text, bar, when)
  local rows
  local ok = vim.wait(1500, function()
    rows = chat_rows(t)
    while rows[#rows] == "" do
      rows[#rows] = nil
    end
    local last = #rows
    if bar then
      if not (rows[last] or ""):find("^||||+  %u%l+ing") then
        return false
      end
      last = last - 1
      while rows[last] == "" do
        last = last - 1
      end
    end
    -- The end of the text can be broken over two rows.
    return ((rows[last - 1] or "") .. " " .. (rows[last] or "")):gsub("%s+", ""):find(text:gsub("%s+", ""), 1, true)
  end, 10)
  T.ok(ok, string.format("%s: Chat does not end with %q%s:\n%s", when, text, bar and " and the loading bar" or "", t.screen()))
end

T.test("latest: every entry and the loading bar are shown at every size, wherever Chat was", function()
  for _, size in ipairs({ { 120, 40, 56 }, { 100, 24, 24 }, { 110, 30, 37 }, { 90, 16, 45 } }) do
    tui.with(CHILD, size[1], size[2], function(t)
      t.lua("FILL(12) vim.api.nvim_win_set_width(P.log_win, ...)", size[3])
      vim.wait(40)
      local n = 0
      for _, from in ipairs({ "code", "message", "chat" }) do
        t.lua("vim.api.nvim_set_current_win(({ code = CODE, message = P.input_win, chat = P.log_win })[...])", from)
        for i, kind in ipairs({ "user", "agent", "warn", "error", "step", "agent" }) do
          n = n + 1
          local when = string.format("%s from the %s at %dx%d", kind, from, size[3], size[2])
          -- Back to the start of Chat, or into its middle.
          t.lua("UP(...)", i % 2 == 0 and "" or "20j")
          local before = t.lua("return USER()")
          -- From one row to more than Chat has.
          local text = ("words %d "):format(n):rep(({ 1, 9, 30, 80 })[n % 4 + 1]) .. "end" .. n .. "."
          t.lua("S:log(...)", kind, text)
          T.eq(before, t.lua("return USER()"), when)
          if kind ~= "step" then -- there is a rule under that one
            ends_with(t, "end" .. n .. ".", false, when)
          end
          T.eq(false, t.lua("return P.unseen"))
        end
        -- The loading bar, below a message that wraps.
        t.lua("UP()")
        local before = t.lua("return USER()")
        t.lua("S:send(...)", ("why "):rep(12 + n) .. "ask" .. n .. "?")
        T.eq(before, t.lua("return USER()"), "the question, from the " .. from)
        ends_with(t, "ask" .. n .. "?", true, "the question from the " .. from)
        t.lua("S:log('agent', LONG:rep(3) .. ...)", "said" .. n .. ".")
        ends_with(t, "said" .. n .. ".", true, "a message above the bar, from the " .. from)
        t.lua("S:cancel(true) S:refresh()")
      end
    end)
  end
end)

T.test("latest: the bar stays in view when Chat gets another size, by a draft, the window or the terminal", function()
  tui.with(CHILD, 120, 36, function(t)
    t.lua("FILL(12) S:send('why? ' .. LONG .. 'asked.')")
    ends_with(t, "asked.", true, "at first")
    t.keys("<C-w>l<C-w>b<C-w>ki" .. ("a draft that grows "):rep(20))
    T.eq(9, t.lua("return vim.api.nvim_win_get_height(P.input_win)"), "half of what it shares with Chat")
    ends_with(t, "asked.", true, "above a long draft")
    t.keys("<Esc>dd")
    ends_with(t, "asked.", true, "and without it")
    for _, width in ipairs({ 24, 31, 60, 44 }) do
      t.keys(":vertical resize " .. width .. "<CR>")
      ends_with(t, "asked.", true, "width " .. width)
    end
    for _, lines in ipairs({ 20, 14, 28, 12, 36 }) do
      t.lua("vim.o.lines = ...", lines)
      vim.wait(60)
      ends_with(t, "", true, lines .. " lines")
    end
  end)
end)

T.test("latest: a reader is not taken back by the frames, the clock or a refresh, only by what is new", function()
  tui.with(CHILD, 120, 36, function(t)
    t.lua("FILL(12) S:send('why?')")
    ends_with(t, "why?", true, "the question")
    for _, keys in ipairs({ "<C-w>l<C-w>b<C-w>2kgg7j", "Gkkk", "G<C-y><C-y><C-y>" }) do
      t.keys(keys)
      vim.wait(40)
      local view = t.lua("return VIEW()")
      vim.wait(1200) -- ten frames, and a second in Status
      T.eq(view, t.lua("return VIEW()"), keys)
      t.lua("S:refresh()")
      T.eq(view, t.lua("return VIEW()"), "a refresh after " .. keys)
      t.lua("S:log('user', 'more')")
      ends_with(t, "more", true, "a new entry after " .. keys)
    end
    -- By the wheel, from the draft.
    t.lua("vim.o.mouse = 'a'")
    t.keys("<C-w>jia draft")
    for _ = 1, 4 do
      t.keys("\27[<64;100;6M")
    end
    local view, before = t.lua("return VIEW()"), t.lua("return USER()")
    vim.wait(400)
    T.eq({ view, before }, t.lua("return { VIEW(), USER() }"), "the wheel")
    t.lua("S:log('agent', 'an answer')")
    ends_with(t, "an answer", true, "an answer after the wheel")
    T.eq(before, t.lua("return USER()"), "the draft is still being written")
    t.keys(" goes on")
    T.eq({ "a draft goes on" }, t.lua("return USER()[5]"))
  end)
end)

T.test("latest: the go on key shows what it did, with edits, and with a draft in the box", function()
  tui.with(CHILD, 120, 32, function(t)
    t.keys("<C-w>l<C-w>b<C-w>kia draft<Esc><C-w>h")
    t.lua("FILL(8)")
    t.lua("UP()")
    t.keys(" sa")
    t.see("the change", function(rows)
      return tui.find(rows, "Proposed, not applied yet: Fix add") and tui.find(rows, "add subtracted")
    end)
    t.keys(":4<CR>A -- mine<Esc>")
    t.lua("UP()")
    local before = t.lua("return USER()")
    t.keys(" sa")
    ends_with(t, "Sent my edits for review.", true, "the edits")
    T.eq(before, t.lua("return USER()"))
    t.lua("UP()")
    ends_with(t, "Fine by me.", false, "the review")
    t.lua("UP()")
    t.keys(" sa")
    t.see("that it is applied, and the next turn", function(rows)
      return tui.find(rows, "Accepted my version of the change.") and tui.find(rows, "Applied and saved: Fix add") and tui.find(rows, "||||")
    end)
    T.eq({ "a draft" }, t.lua("return USER()[5]"))
  end)
end)

T.test("latest: a selection is never changed: in the code at once, in Chat when it ends", function()
  tui.with(CHILD, 120, 36, function(t)
    t.lua("FILL(8)")
    -- From the first line on, and below the last one of Chat.
    for _, keys in ipairs({ "ggvjj", "ggVjj", "gg0<C-v>jjl", "Gvkk" }) do
      t.keys(keys)
      t.lua("UP()")
      local before = t.lua("return USER()")
      t.lua("S:send('why?') S:log('agent', LONG .. 'seen.')")
      ends_with(t, "seen.", true, "with " .. keys .. " in the code")
      T.eq(before, t.lua("return USER()"), keys)
      t.keys("<Esc>")
      t.lua("S:cancel(true) S:refresh()")
    end
    -- In Chat, also when it ends because the user goes away.
    t.keys("<C-w>l<C-w>b<C-w>2k")
    for _, over in ipairs({ "<Esc>", "y", "<C-w>j" }) do
      t.keys("gg3jVj")
      local before, view = t.lua("return USER()"), t.lua("return VIEW()")
      t.lua("S:send('why?') S:log('agent', LONG .. 'late.')")
      vim.wait(300)
      T.eq({ before, view }, t.lua("return { USER(), VIEW() }"), "the selection stays")
      T.ok(t.rows()[1]:find("new below (G)", 1, true), "the title says that there is more")
      t.keys(over)
      ends_with(t, "late.", true, "after " .. over)
      T.eq(false, t.lua("return P.unseen"))
      t.lua("S:cancel(true) S:refresh() vim.api.nvim_set_current_win(P.log_win)")
    end
  end)
end)
