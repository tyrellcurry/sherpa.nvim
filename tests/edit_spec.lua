local H = require("helpers")
local sherpa = require("sherpa")
local panel = require("sherpa.panel")
local diff = require("sherpa.diff")
local edit = require("sherpa.edit")
local api = vim.api

local function keys(k)
  api.nvim_feedkeys(api.nvim_replace_termcodes(k, true, false, true), "x", false)
end

local function normal_wins()
  return vim.tbl_filter(function(w)
    return api.nvim_win_get_config(w).relative == ""
  end, api.nvim_list_wins())
end

local function badge()
  for _, w in ipairs(api.nvim_list_wins()) do
    local cfg = api.nvim_win_get_config(w)
    if cfg.relative == "win" and not vim.b[api.nvim_win_get_buf(cfg.win)].sherpa then
      return table.concat(api.nvim_buf_get_lines(api.nvim_win_get_buf(w), 0, -1, false), "\n")
    end
  end
end

local function marks(buf, field, value)
  local n = {}
  for _, m in ipairs(api.nvim_buf_get_extmarks(buf, edit.ns, 0, -1, { details = true })) do
    if m[4][field] and vim.trim(m[4][field]) == value then
      n[#n + 1] = m[2]
    end
  end
  table.sort(n)
  return n
end

local REVIEW = { { type = "review", verdict = "concerns", feedback = "math.floor changes behavior." } }

T.test("edit: toggles in place in the code window, review, then explicit accept", function()
  local dir = H.fixture()
  vim.cmd.edit("calc.lua")
  local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
  local s, calls = H.to_change({ plan = { H.plan }, step = { H.fix, { type = "done" } }, review = REVIEW })
  api.nvim_win_set_cursor(win, { 6, 0 })
  local wins = #normal_wins()

  T.ok(s:edit())
  T.eq(win, api.nvim_get_current_win(), "same window")
  T.eq(buf, api.nvim_win_get_buf(win), "the real buffer, not a scratch copy")
  T.eq(wins, #normal_wins(), "no split is opened")
  T.eq({ 6, 0 }, api.nvim_win_get_cursor(win), "the cursor stays where it was")
  T.eq("", vim.bo[buf].buftype, "a normal buffer: normal editing and syntax")
  T.eq("  return a + b", api.nvim_buf_get_lines(buf, 3, 4, false)[1], "starts from the AI proposal")
  T.eq(0, #api.nvim_buf_get_extmarks(buf, diff.ns, 0, -1, {}), "no preview fill in edit mode")
  T.eq({ 3 }, marks(buf, "sign_text", "+"), "the proposal is marked in the gutter")
  T.eq({}, marks(buf, "line_hl_group", "SherpaUserEdit"), "nothing is the user's yet")
  T.ok(badge():find("EDIT", 1, true), "a persistent EDIT indicator")
  T.ok(badge():find("finish and review", 1, true), "with the way out")
  T.ok(H.status():find("Status  ✎ EDIT MODE", 1, true))
  T.eq("  return a - b", H.read(dir .. "/calc.lua")[4], "disk is untouched")

  api.nvim_buf_set_lines(buf, 3, 4, false, { "  return math.floor(a + b)" })
  api.nvim_buf_set_lines(buf, 0, 0, false, { "-- mine" })
  vim.cmd("doautocmd TextChanged")
  T.eq({ 0, 4 }, marks(buf, "sign_text", "+"), "live edits are marked too")
  T.eq({ 0, 4 }, marks(buf, "line_hl_group", "SherpaUserEdit"), "user changes get the subtle fill")

  vim.cmd("silent! write")
  T.eq("  return a - b", H.read(dir .. "/calc.lua")[4], "a write in edit mode does not reach the disk")
  T.eq(7, #H.read(dir .. "/calc.lua"))
  T.ok(T.notes[#T.notes].msg:find("nothing was written", 1, true))
  T.eq(false, s:accept(), "accept waits until editing is finished")
  T.eq(false, s:revise("x"))
  T.eq(nil, s.busy)

  T.ok(s:edit(), "toggling again finishes")
  T.eq(nil, s.editing)
  T.eq(nil, badge())
  T.eq("local M = {}", api.nvim_buf_get_lines(buf, 0, 1, false)[1], "the buffer is back to the original text")
  T.eq("  return a - b", api.nvim_buf_get_lines(buf, 3, 4, false)[1])
  T.eq(false, vim.bo[buf].modified)
  T.eq(0, #api.nvim_buf_get_extmarks(buf, edit.ns, 0, -1, {}))
  T.ok(#api.nvim_buf_get_extmarks(buf, diff.ns, 0, -1, {}) > 0, "the preview shows the edited proposal")
  vim.cmd("silent! undo")
  T.eq("  return a - b", api.nvim_buf_get_lines(buf, 3, 4, false)[1], "undo cannot bring unaccepted text back")
  T.eq(7, api.nvim_buf_line_count(buf))
  H.idle()
  T.eq("review", calls[#calls].kind)
  T.ok(calls[#calls].prompt:find("+  return math.floor(a + b)", 1, true), "the review sees the user's edit")
  T.ok(H.log():find("math.floor changes behavior.", 1, true), "feedback is shown")
  T.eq("change_review", s.state, "still paused after the review")
  T.eq("  return a - b", H.read(dir .. "/calc.lua")[4], "the review applies nothing")
  T.eq(true, s.proposal.user_edited)

  T.ok(s:accept())
  T.eq({ "-- mine", "local M = {}" }, vim.list_slice(H.read(dir .. "/calc.lua"), 1, 2))
  T.eq("  return math.floor(a + b)", H.read(dir .. "/calc.lua")[5], "the user's version wins")
  H.idle()
  T.ok(calls[#calls].prompt:find("user edited the proposal before accepting", 1, true))
end)

T.test("edit: keeps viewport, cursor, unsaved text and undo history of the original", function()
  local dir = H.fixture()
  local long = {}
  for i = 1, 120 do
    long[i] = "line " .. i
  end
  vim.fn.writefile(long, dir .. "/long.txt")
  vim.cmd.edit("long.txt")
  local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
  api.nvim_buf_set_lines(buf, -1, -1, false, { "unsaved tail" })
  local grow = {
    type = "change",
    step = 1,
    title = "Grow",
    file = "long.txt",
    edits = { { search = "line 10\n", replace = "line 10\nnew a\nnew b\n" } },
  }
  local s = H.to_change({ plan = { H.plan }, step = { grow }, review = REVIEW }, { follow = false })
  api.nvim_win_set_cursor(win, { 60, 3 })
  vim.cmd("normal! zt")
  local before = vim.fn.winsaveview()
  local original = api.nvim_buf_get_lines(buf, 0, -1, false)

  T.ok(s:edit())
  local v = vim.fn.winsaveview()
  T.eq("line 60", api.nvim_get_current_line(), "the cursor is on the same text")
  T.eq(3, v.col)
  T.eq("line 60", api.nvim_buf_get_lines(buf, v.topline - 1, v.topline, false)[1], "the viewport did not jump")
  T.eq(123, api.nvim_buf_line_count(buf))

  api.nvim_buf_set_lines(buf, 10, 11, false, { "new A" })
  T.ok(s:edit())
  T.eq(original, api.nvim_buf_get_lines(buf, 0, -1, false), "original text including unsaved work is restored")
  T.eq(true, vim.bo[buf].modified, "and it is still unsaved")
  T.eq(long, H.read(dir .. "/long.txt"), "disk never changed")
  local after = vim.fn.winsaveview()
  T.eq({ before.lnum, before.col, before.topline }, { after.lnum, after.col, after.topline })
  T.eq("new A", s.proposal.new_lines[11])
  vim.cmd("silent! undo")
  T.eq(long, api.nvim_buf_get_lines(buf, 0, -1, false), "undo goes to the user's own earlier state")
  H.idle()
end)

T.test("edit: toggled from the sidebar it uses the code window and leaves its cursor", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local win = api.nvim_get_current_win()
  local s = H.to_change({ plan = { H.plan }, step = { H.fix }, review = REVIEW })
  api.nvim_win_set_cursor(win, { 2, 0 })
  sherpa.activity()
  T.eq(panel.log_win, api.nvim_get_current_win())
  T.ok(s:edit())
  T.eq(win, api.nvim_get_current_win())
  T.eq({ 2, 0 }, api.nvim_win_get_cursor(win))
  s:stop()
end)

T.test("edit: discard, stop and replan leave the original buffer behind", function()
  local dir = H.fixture()
  vim.cmd.edit("calc.lua")
  local buf = api.nvim_get_current_buf()
  local original = api.nvim_buf_get_lines(buf, 0, -1, false)
  local s = H.to_change({ plan = { H.plan }, step = { H.fix }, replan = { H.plan } })
  for _, how in ipairs({ "discard", "replan", "stop" }) do
    if not s.proposal then
      s:next()
      H.idle()
      if s.state == "plan_review" then
        s:accept()
        H.idle()
      end
    end
    T.ok(s:edit(), how)
    api.nvim_buf_set_lines(buf, 0, 1, false, { "scribble" })
    if how == "discard" then
      s:discard()
    elseif how == "replan" then
      s:replan("again")
    else
      s:stop()
    end
    T.eq(nil, s.editing, how)
    T.eq(original, api.nvim_buf_get_lines(buf, 0, -1, false), how .. " restores the buffer")
    T.eq(false, vim.bo[buf].modified, how)
    T.eq(original, H.read(dir .. "/calc.lua"), how)
    H.idle()
    if how == "replan" then
      s:accept()
      H.idle()
    end
  end
  T.eq("stopped", s.state)
end)

T.test("edit: an unchanged proposal is not sent for review", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local s, calls = H.to_change({ plan = { H.plan }, step = { H.fix }, review = REVIEW })
  local n = #calls
  s:edit()
  s:edit()
  vim.wait(50)
  T.eq(n, #calls)
  T.eq(false, s.proposal.user_edited)
  T.ok(H.log():find("No changes to the proposal.", 1, true))
  T.ok(#api.nvim_buf_get_extmarks(s.proposal.bufnr, diff.ns, 0, -1, {}) > 0, "the preview is back")
end)

T.test("edit: stale proposals and missing proposals cannot be edited", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local s = H.to_change({ plan = { H.plan }, step = { H.fix } })
  api.nvim_buf_set_lines(0, 0, 1, false, { "local M = { }" })
  T.eq(false, s:edit())
  T.eq(nil, s.editing)
  vim.cmd("silent undo")
  s:discard()
  T.eq(false, s:edit())
end)

T.test("edit: the mapping toggles, and quitting Neovim leaves edit mode first", function()
  local dir = H.fixture()
  vim.g.mapleader = " "
  vim.cmd.edit("calc.lua")
  local buf = api.nvim_get_current_buf()
  local s = H.to_change({ plan = { H.plan }, step = { H.fix }, review = REVIEW }, { mappings = { prefix = "<leader>a" } })
  keys(" ae")
  T.ok(s.editing, "entered")
  T.ok(badge():find("<leader>ae finish and review", 1, true))
  api.nvim_buf_set_lines(buf, 3, 4, false, { "  return a + b + 0" })
  keys(" ae")
  T.eq(nil, s.editing)
  H.idle()
  T.eq("  return a + b + 0", s.proposal.new_lines[4])

  keys(" ae")
  api.nvim_buf_set_lines(buf, 3, 4, false, { "  return a + b + 1" })
  vim.cmd("doautocmd ExitPre")
  T.eq(nil, s.editing)
  T.eq(false, vim.bo[buf].modified, "nothing unaccepted is left to trip the quit")
  T.eq("  return a - b", H.read(dir .. "/calc.lua")[4])
  T.eq("  return a + b + 1", s.proposal.new_lines[4], "the hand edit is kept in the proposal")
end)

T.test("edit: a proposed new file can be edited without creating it", function()
  local dir = H.fixture()
  local create = { type = "change", step = 1, title = "Add util", file = "lib/util.lua", create = true, content = "return {}\n" }
  local s = H.to_change({ plan = { H.plan }, step = { create, { type = "done" } }, review = REVIEW })
  T.ok(s:edit())
  local buf = api.nvim_get_current_buf()
  T.eq(s.proposal.bufnr, buf)
  T.eq({ "return {}" }, api.nvim_buf_get_lines(buf, 0, -1, false))
  api.nvim_buf_set_lines(buf, 0, 0, false, { "-- util" })
  vim.cmd("silent! write")
  T.eq(nil, vim.uv.fs_stat(dir .. "/lib"), "nothing is created by a write in edit mode")
  T.ok(s:edit())
  T.eq({ "" }, api.nvim_buf_get_lines(buf, 0, -1, false), "the placeholder buffer is empty again")
  T.eq(false, vim.bo[buf].modified)
  T.eq(nil, vim.uv.fs_stat(dir .. "/lib"))
  H.idle()
  T.ok(s:accept())
  T.eq({ "-- util", "return {}" }, H.read(dir .. "/lib/util.lua"))
end)
