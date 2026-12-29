local H = require("helpers")
local sherpa = require("sherpa")
local panel = require("sherpa.panel")
local live = require("sherpa.live")
local api = vim.api

local ORIGINAL = { "local M = {}", "", "function M.add(a, b)", "  return a - b", "end", "", "return M" }
local REVIEW = { { type = "review", verdict = "concerns", feedback = "math.floor changes behavior." } }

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

--- What is drawn: "row sign fill" for each marked row, and "row -text fill" for removed lines.
local function drawn(buf)
  local out = {}
  for _, m in ipairs(api.nvim_buf_get_extmarks(buf, live.ns, 0, -1, { details = true })) do
    local d = m[4]
    if d.virt_lines then
      for _, l in ipairs(d.virt_lines) do
        out[#out + 1] = string.format("%d%s -%s %s", m[2] + 1, d.virt_lines_above and "^" or "v", vim.trim(l[2][1]), l[2][2])
      end
    else
      out[#out + 1] = string.format("%d %s %s", m[2] + 1, vim.trim(d.sign_text or ""), d.line_hl_group or "")
    end
  end
  table.sort(out)
  return out
end

T.test("live: the change is text in the real buffer, and edits are noticed without any command", function()
  local dir = H.fixture()
  vim.cmd.edit("calc.lua")
  local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
  local wins = #normal_wins()
  local s, calls = H.to_change({ plan = { H.plan }, step = { H.fix, { type = "done" } }, review = REVIEW })
  T.eq({ win, buf, wins + 3 }, { api.nvim_get_current_win(), api.nvim_win_get_buf(win), #normal_wins() }, "the same window and buffer, and the sidebar")
  T.eq({ "", true }, { vim.bo[buf].buftype, vim.bo[buf].modifiable }, "a normal buffer: normal editing and syntax")
  T.eq("  return a + b", api.nvim_buf_get_lines(buf, 3, 4, false)[1])
  T.eq({ "4 + SherpaAdd", "4^ -return a - b SherpaDelete" }, drawn(buf), "added is green, removed is red and virtual")
  T.eq(" CHANGE  :Sherpa accept accept the change ", badge())
  T.ok(H.foot():find(":Sherpa: accept accept the change", 1, true), H.foot())

  H.edit(s, 4, 4, { "  return math.floor(a + b)" })
  H.edit(s, 1, 0, { "-- mine" })
  T.eq({ "1 + SherpaUserEdit", "5 + SherpaUserEdit", "5^ -return a - b SherpaDelete" }, drawn(buf), "edits of the user are orange")
  T.eq(" YOUR EDIT  :Sherpa accept send your edits for review ", badge())
  T.ok(H.foot():find(":Sherpa accept send your edits for review", 1, true) or H.foot():find(":Sherpa: accept send your edits for review", 1, true), H.foot())
  T.eq(ORIGINAL, H.read(dir .. "/calc.lua"), "disk is untouched")

  T.ok(s:accept())
  H.idle()
  T.eq("review", calls[#calls].kind)
  T.ok(calls[#calls].prompt:find("+  return math.floor(a + b)", 1, true), "the review sees the edit")
  T.ok(H.log():find("math.floor changes behavior.", 1, true))
  T.eq({ "change", ORIGINAL }, { H.next(s), H.read(dir .. "/calc.lua") }, "the review applies nothing")
  T.eq(" YOUR EDIT  :Sherpa accept accept your version ", badge())

  H.edit(s, 1, 1, { "-- mine!" })
  T.eq("review", H.next(s), "a further edit needs another review")
  H.edit(s, 1, 1, { "-- mine" })
  T.eq("change", H.next(s), "the reviewed text itself does not")

  T.ok(s:accept())
  T.eq({ "-- mine", "local M = {}", "", "function M.add(a, b)", "  return math.floor(a + b)" }, vim.list_slice(H.read(dir .. "/calc.lua"), 1, 5))
  T.eq({ nil, {} }, { badge(), drawn(buf) })
  H.idle()
  T.ok(calls[#calls].prompt:find("user edited the proposal before accepting", 1, true))
end)

T.test("live: an edit that is taken back needs no review, and a change that is edited away is dropped", function()
  local dir = H.fixture()
  vim.cmd.edit("calc.lua")
  local s, calls = H.to_change({ plan = { H.plan }, step = { H.fix } })
  H.edit(s, 4, 4, { "  return 1" })
  T.eq("review", H.next(s))
  vim.cmd("silent undo")
  vim.wait(10)
  T.eq({ "change", false }, { H.next(s), s.proposal.user_edited })
  H.edit(s, 4, 4, { "  return a - b" })
  T.eq("drop", H.next(s))
  T.eq({ "4  SherpaUserEdit" }, drawn(s.live.buf), "the place where it was stays marked")
  T.ok(s:accept())
  T.eq({ "held", nil, #calls }, { s.state, s.proposal, 2 })
  T.eq({ ORIGINAL, false }, { api.nvim_buf_get_lines(0, 0, -1, false), vim.bo.modified })
  T.eq(ORIGINAL, H.read(dir .. "/calc.lua"))
end)

T.test("live: what is drawn for added, removed and edited lines everywhere in a file", function()
  local dir = H.fixture()
  vim.fn.writefile({ "a", "b", "c", "d", "e" }, dir .. "/t.txt")
  vim.cmd.edit("t.txt")
  local change = { type = "change", step = 1, title = "All", file = "t.txt", edits = {
    { search = "a\n", replace = "" },
    { search = "c\n", replace = "c1\nc2\n" },
    { search = "e\n", replace = "" },
  } }
  local s = H.to_change({ plan = { H.plan }, step = { change } })
  local buf = s.live.buf
  T.eq({ "b", "c1", "c2", "d" }, api.nvim_buf_get_lines(buf, 0, -1, false))
  T.eq({ "1^ -a SherpaDelete", "2 + SherpaAdd", "2^ -c SherpaDelete", "3 + SherpaAdd", "4v -e SherpaDelete" }, drawn(buf))
  -- The user takes one added line out and removes a line of the file themselves.
  H.edit(s, 3, 4, {})
  T.eq({ "1^ -a SherpaDelete", "2 + SherpaAdd", "2^ -c SherpaDelete", "2^ -d SherpaUserEdit", "2^ -e SherpaDelete" }, drawn(buf))
  -- Everything is taken out.
  H.edit(s, 1, 2, {})
  T.eq({ { "" }, "review" }, { api.nvim_buf_get_lines(buf, 0, -1, false), H.next(s) })
  s:discard()
  T.eq({ "a", "b", "c", "d", "e" }, api.nvim_buf_get_lines(buf, 0, -1, false))
end)

T.test("live: no way to write puts the change in the file before it is accepted", function()
  local dir = H.fixture()
  vim.cmd.edit("calc.lua")
  local s = H.to_change({ plan = { H.plan }, step = { H.fix } })
  local function refused()
    return vim.tbl_filter(function(n)
      return n.msg:find("not written, the change is not accepted", 1, true)
    end, T.notes)
  end
  for i, how in ipairs({ "write", "write!", "update", "wall", "3,5write! calc.lua", "write >> calc.lua" }) do
    if s.live.refused then
      s.live.refused = 0
    end
    vim.cmd("silent! " .. how)
    T.eq({ ORIGINAL, true }, { H.read(dir .. "/calc.lua"), vim.bo.modified }, how)
    T.eq(i, #refused(), how)
  end
  T.ok(refused()[1].msg:find(":Sherpa accept: accept the change", 1, true), "it says what to do instead")
  s.live.refused = 0
  local n = #refused()
  for _ = 1, 20 do
    vim.cmd("silent! update") -- an autosave on every change of the text
  end
  T.eq(n + 1, #refused(), "it is said once")
  -- An autosave plugin that writes in the background of another window.
  vim.cmd("vnew")
  api.nvim_buf_call(s.live.buf, function()
    vim.cmd("silent! lockmarks wall")
  end)
  T.eq(ORIGINAL, H.read(dir .. "/calc.lua"))
  -- A copy in another file is the user's own business.
  api.nvim_buf_call(s.live.buf, function()
    vim.cmd("silent write! copy.lua")
  end)
  T.eq("  return a - b", H.read(dir .. "/calc.lua")[4])
  -- Nothing can refuse this one, but it does not go unnoticed.
  api.nvim_buf_call(s.live.buf, function()
    vim.cmd("silent noautocmd write")
  end)
  T.eq(false, s:accept())
  T.eq("rebase", H.next(s))
end)

T.test("live: keeps viewport, cursor, unsaved text and undo history of the file", function()
  local dir = H.fixture()
  local long = {}
  for i = 1, 120 do
    long[i] = "line " .. i
  end
  vim.fn.writefile(long, dir .. "/long.txt")
  vim.cmd.edit("long.txt")
  local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
  api.nvim_buf_set_lines(buf, -1, -1, false, { "unsaved tail" })
  local original = api.nvim_buf_get_lines(buf, 0, -1, false)
  local grow = { type = "change", step = 1, title = "Grow", file = "long.txt", edits = { { search = "line 10\n", replace = "line 10\nnew a\nnew b\n" } } }
  H.script({ plan = { H.plan }, step = { grow }, review = REVIEW }, { follow = false })
  sherpa.start("fix calc")
  local s = H.idle()
  api.nvim_win_set_cursor(win, { 60, 3 })
  vim.cmd("normal! zt")
  local before = vim.fn.winsaveview()
  s:accept()
  H.idle()
  local v = vim.fn.winsaveview()
  T.eq({ "line 60", 3 }, { api.nvim_get_current_line(), v.col }, "the cursor is on the same text")
  T.eq("line 60", api.nvim_buf_get_lines(buf, v.topline - 1, v.topline, false)[1], "the viewport did not jump")
  T.eq(123, api.nvim_buf_line_count(buf))

  H.edit(s, 11, 11, { "new A" })
  s:discard()
  T.eq({ original, true }, { api.nvim_buf_get_lines(buf, 0, -1, false), vim.bo[buf].modified }, "with the unsaved work, still unsaved")
  T.eq(long, H.read(dir .. "/long.txt"), "disk never changed")
  local after = vim.fn.winsaveview()
  T.eq({ before.lnum, before.col, before.topline }, { after.lnum, after.col, after.topline })
  vim.cmd("silent! undo")
  T.eq(long, api.nvim_buf_get_lines(buf, 0, -1, false), "undo goes to the user's own earlier state")
  vim.cmd("silent! redo")
  T.eq(original, api.nvim_buf_get_lines(buf, 0, -1, false))
  vim.cmd("silent! redo")
  T.eq(original, api.nvim_buf_get_lines(buf, 0, -1, false), "and there is nothing of the change after it")
end)

T.test("live: unsaved work of the user is not written, whatever they do with the change", function()
  local dir = H.fixture()
  vim.cmd.edit("calc.lua")
  api.nvim_buf_set_lines(0, -1, -1, false, { "-- unsaved note" })
  local s, calls = H.to_change({ plan = { H.plan }, step = { H.fix, { type = "done" } }, review = REVIEW })
  T.ok(calls[2].prompt:find("-- unsaved note", 1, true))
  H.edit(s, 4, 4, { "  return b + a" })
  s:accept()
  H.idle()
  T.ok(calls[3].prompt:find("return a - b\nend\n\nreturn M\n-- unsaved note", 1, true), "the agent gets the text without the change")
  s:accept()
  T.eq({ "  return b + a", "-- unsaved note", true }, { api.nvim_buf_get_lines(0, 3, 4, false)[1], api.nvim_buf_get_lines(0, 7, 8, false)[1], vim.bo.modified })
  T.eq(ORIGINAL, H.read(dir .. "/calc.lua"))
  H.idle()
end)

T.test("live: discard, stop, replan and both exits leave the original buffer behind", function()
  for _, how in ipairs({ "discard", "replan", "stop", "keep", "nuke" }) do
    local dir = H.fixture()
    vim.cmd.edit("calc.lua")
    local buf = api.nvim_get_current_buf()
    local s = H.to_change({ plan = { H.plan }, step = { H.fix }, replan = { H.plan }, review = REVIEW })
    H.edit(s, 1, 1, { "scribble" })
    if how == "keep" or how == "nuke" then
      s:exit(how)
    else
      s[how](s, "again")
    end
    T.eq({ nil, nil }, { s.live, badge() }, how)
    T.eq({ ORIGINAL, false }, { api.nvim_buf_get_lines(buf, 0, -1, false), vim.bo[buf].modified }, how)
    T.eq(ORIGINAL, H.read(dir .. "/calc.lua"), how)
    vim.cmd("silent! undo")
    T.eq(ORIGINAL, api.nvim_buf_get_lines(buf, 0, -1, false), how .. ": undo cannot bring unaccepted text back")
    if s.state ~= "stopped" then
      H.idle():stop()
    end
    sherpa.session = nil
    vim.cmd("silent! %bwipeout!")
  end
end)

T.test("live: dropping edits of the user is asked about, dropping a proposal of the agent is not", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local s = H.to_change({ plan = { H.plan }, step = { H.fix }, replan = { H.plan } })
  H.edit(s, 4, 4, { "  return b + a" })
  local function keys(k)
    api.nvim_feedkeys(api.nvim_replace_termcodes(k, true, false, true), "x", false)
    vim.wait(20)
  end
  for _, drop in ipairs({ sherpa.discard, function()
    sherpa.replan("again")
  end }) do
    drop()
    local d = H.dialog()
    T.ok(table.concat(d.lines, "\n"):find("Your edits to the change are not accepted and will be lost", 1, true))
    keys("<CR>")
    T.eq({ "change_review", "  return b + a" }, { s.state, s.proposal.new_lines[4] }, "Cancel is the default")
  end
  sherpa.discard()
  keys("j<CR>")
  T.eq({ "held", nil }, { s.state, s.proposal })
  s:next()
  H.idle()
  sherpa.discard()
  T.eq({ "held", nil, nil }, { s.state, s.proposal, H.dialog() })
end)

T.test("live: quitting never trips over an untouched change, and never loses an edited one", function()
  local dir = H.fixture()
  vim.cmd.edit("calc.lua")
  local buf = api.nvim_get_current_buf()
  local s = H.to_change({ plan = { H.plan }, step = { H.fix } })
  api.nvim_exec_autocmds("ExitPre", {})
  T.eq({ false, ORIGINAL }, { vim.bo[buf].modified, api.nvim_buf_get_lines(buf, 0, -1, false) }, "nothing unaccepted is left")
  T.wait(function()
    return s.live
  end, "it comes back when something else kept Neovim from quitting")
  T.eq("change", H.next(s))
  H.edit(s, 4, 4, { "  return a + b + 1" })
  api.nvim_exec_autocmds("ExitPre", {})
  T.eq(true, vim.bo[buf].modified, "so that Neovim refuses to quit")
  vim.wait(20)
  T.ok(T.notes[#T.notes].msg:find("your edits in calc.lua are not accepted. :qa! drops them", 1, true))
  T.eq(ORIGINAL, H.read(dir .. "/calc.lua"))
end)

T.test("live: a new file is only text until it is accepted, also after edits", function()
  local dir = H.fixture()
  local create = { type = "change", step = 1, title = "Add util", file = "lib/util.lua", create = true, content = "return {}\n" }
  local s = H.to_change({ plan = { H.plan }, step = { create, { type = "done" } }, review = REVIEW })
  local buf = api.nvim_get_current_buf()
  T.eq({ buf, { "return {}" }, { "1 + SherpaAdd" } }, { s.live.buf, api.nvim_buf_get_lines(buf, 0, -1, false), drawn(buf) })
  H.edit(s, 1, 0, { "-- util" })
  vim.cmd("silent! write")
  T.eq(nil, vim.uv.fs_stat(dir .. "/lib"), "nothing is created")
  s:accept()
  H.idle()
  -- Somebody else makes that file in the meantime.
  vim.fn.mkdir(dir .. "/lib")
  vim.fn.writefile({ "return 'theirs'" }, dir .. "/lib/util.lua")
  T.eq(false, s:accept())
  T.eq({ "return 'theirs'" }, H.read(dir .. "/lib/util.lua"), "it is not overwritten")
  vim.fn.delete(dir .. "/lib", "rf")
  T.ok(s:accept())
  s:accept()
  T.eq({ "-- util", "return {}" }, H.read(dir .. "/lib/util.lua"))
end)

T.test("live: a change that was not on the screen is shown first, never applied blind", function()
  local dir = H.fixture()
  vim.fn.writefile({ "notes" }, dir .. "/notes.txt")
  vim.cmd.edit("notes.txt")
  local s = H.to_change({ plan = { H.plan }, step = { H.fix, { type = "done" } } }, { follow = false })
  T.eq({ "show", "notes.txt", nil }, { H.next(s), vim.fn.expand("%:t"), badge() })
  T.ok(s:accept())
  T.eq({ "calc.lua", 4, "change" }, { vim.fn.expand("%:t"), api.nvim_win_get_cursor(0)[1], H.next(s) })
  T.eq(ORIGINAL, H.read(dir .. "/calc.lua"))
  T.ok(s:accept())
  T.eq("  return a + b", H.read(dir .. "/calc.lua")[4])
end)

T.test("live: a reply that is a change waits until the user stops typing in its file", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local typing, before = true, live.typing_in
  live.typing_in = function()
    return typing
  end
  H.script({ plan = { H.plan }, step = { H.fix } })
  sherpa.start("fix calc")
  local s = H.idle()
  s:accept()
  vim.wait(60)
  T.eq({ true, nil }, { s.busy and s.busy.waiting, s.live }, "not under the cursor of somebody who types")
  typing = false
  api.nvim_exec_autocmds("ModeChanged", { pattern = "i:n" })
  live.typing_in = before
  H.idle()
  T.eq("change", H.next(s))
end)

T.test("live: a file that cannot be changed only has the proposal in the session", function()
  local dir = H.fixture()
  vim.cmd.edit("calc.lua")
  vim.bo.modifiable = false
  local s = H.to_change({ plan = { H.plan }, step = { H.fix, { type = "done" } } })
  T.eq({ "place", nil }, { H.next(s), s.live })
  T.ok(H.log():find("the change is not in the file: calc.lua is not modifiable", 1, true))
  T.eq(ORIGINAL, H.read(dir .. "/calc.lua"))
  vim.bo.modifiable = true
  s:accept()
  s:accept()
  T.eq("  return a + b", H.read(dir .. "/calc.lua")[4])
end)
