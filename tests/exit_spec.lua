local H = require("helpers")
local sherpa = require("sherpa")
local diff = require("sherpa.diff")
local panel = require("sherpa.panel")
local merge = require("sherpa.merge")
local api = vim.api

local function keys(k)
  api.nvim_feedkeys(api.nvim_replace_termcodes(k, true, false, true), "x", false)
end

local function in_float()
  return api.nvim_win_get_config(0).relative ~= ""
end

local ORIGINAL = { "local M = {}", "", "function M.add(a, b)", "  return a - b", "end", "", "return M" }

local CREATE = {
  type = "change",
  step = 2,
  title = "Add util",
  file = "lib/deep/util.lua",
  create = true,
  content = "return {}\n",
}

--- Walk to the point where both scripted changes are accepted.
local function two_accepts(steps, opts)
  local s, calls = H.to_change({ plan = { H.plan }, step = steps or { H.fix, H.doc, { delay = 500, response = { type = "done" } } } }, opts)
  T.ok(s:accept())
  H.idle()
  T.ok(s:accept())
  return s, calls
end

T.test("merge: three way merge keeps separate edits and refuses overlapping ones", function()
  local base = { "a", "b", "c", "d", "e" }
  T.eq({ "A", "b", "c", "d", "E" }, merge.merge3(base, { "A", "b", "c", "d", "e" }, { "a", "b", "c", "d", "E" }))
  T.eq({ "a", "x", "b", "c", "e" }, merge.merge3(base, { "a", "x", "b", "c", "d", "e" }, { "a", "b", "c", "e" }))
  T.eq({ "a", "B", "c", "d", "e" }, merge.merge3(base, { "a", "B", "c", "d", "e" }, { "a", "B", "c", "d", "e" }), "identical change")
  T.eq(nil, (merge.merge3(base, { "a", "B", "c", "d", "e" }, { "a", "X", "c", "d", "e" })), "same line")
  T.eq(nil, (merge.merge3(base, { "a", "B", "c", "d", "e" }, { "a", "b", "C", "d", "e" })), "touching lines")
  T.eq({}, merge.revert({ "x" }, { { before = { "" }, after = { "x" } } }))
  local steps = { { before = { "a", "b" }, after = { "a", "B" } }, { before = { "a", "B" }, after = { "0", "a", "B" } } }
  T.eq({ "a", "b" }, merge.revert({ "0", "a", "B" }, steps), "steps are undone newest first")
end)

T.test("exit: the dialog explains, Cancel is the default and Esc does nothing", function()
  local dir = H.fixture()
  vim.g.mapleader = " "
  vim.cmd.edit("calc.lua")
  local win = api.nvim_get_current_win()
  local s = H.to_change({ plan = { H.plan }, step = { H.fix, H.doc } }, { mappings = { prefix = "<leader>a" } })
  s:accept()
  H.idle()
  for _, how in ipairs({ "<Esc>", "<CR>", "jjkk<CR>", "jj<Esc>" }) do
    keys(" ax")
    T.ok(in_float(), "dialog opened")
    T.eq({
      "Sessions are not saved. Exiting loses the plan progress, the conversation, and any work that is not accepted yet.",
      "",
      "! The proposal under review is not applied and will be lost.",
      "",
      "Accepted changes: 1 in 1 file",
      "",
      " Cancel        Keep the session running.",
      " Save & Exit   End the session. Accepted changes are saved.",
      " Nuke          End the session. All changes it made are discarded.",
      "",
      "Nuke takes every accepted change of this session back out of your files. Your own edits stay. If one overlaps a session change, nothing is discarded and the session goes on.",
    }, H.dialog().lines)
    T.ok(api.nvim_get_current_line():find("Cancel", 1, true), "Cancel is selected first")
    keys(how)
    vim.wait(30)
    T.eq(win, api.nvim_get_current_win(), how .. " closes the dialog")
    T.eq("change_review", s.state, how .. " changes nothing")
    T.ok(s.proposal, how)
    T.ok(#api.nvim_buf_get_extmarks(s.proposal.bufnr, diff.ns, 0, -1, {}) > 0)
    T.eq("  return a + b", H.read(dir .. "/calc.lua")[4])
  end
end)

--- The option rows that are highlighted as the selection.
local function selected(group)
  local ns = api.nvim_get_namespaces().sherpa_input
  local out = {}
  for _, m in ipairs(api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true })) do
    if m[4].line_hl_group == (group or "PmenuSel") then
      out[#out + 1] = api.nvim_buf_get_lines(0, m[2], m[2] + 1, false)[1]:match("^%s*(.-)%s%s")
      T.eq({ m[2] + 1, 0 }, api.nvim_win_get_cursor(0), "the cursor is on the selected row")
    else
      T.eq("WarningMsg", m[4].line_hl_group, "no other row is styled as an option")
    end
  end
  return table.concat(out, " ")
end

T.test("exit: the dialog only moves between the three choices", function()
  H.fixture()
  vim.g.mapleader = " "
  vim.cmd.edit("calc.lua")
  local s = H.to_change({ plan = { H.plan }, step = { H.fix } }, { mappings = { prefix = "<leader>a" } })
  sherpa.exit()
  local win = api.nvim_get_current_win()
  T.eq("Cancel", selected())
  for _, move in ipairs({
    { "k", "Cancel" },
    { "j", "Save & Exit" },
    { "<Down>", "Nuke" },
    { "j", "Nuke" },
    { "<Up>", "Save & Exit" },
    { "k", "Cancel" },
    { "<Down>", "Save & Exit" },
  }) do
    keys(move[1])
    T.eq(move[2], selected(), move[1])
  end

  -- With Save & Exit selected, nothing else moves, selects, confirms or closes.
  for c = 33, 126 do
    local key = string.char(c)
    if not key:find("[jk:]") then
      keys(key == "<" and "<lt>" or key)
      T.eq(win, api.nvim_get_current_win(), key .. " does not close the dialog")
      T.eq("Save & Exit", selected(), key)
      T.eq("n", api.nvim_get_mode().mode, key)
    end
  end
  for _, key in ipairs({ "<Left>", "<Right>", "<Home>", "<End>", "<PageDown>", "<C-d>", "<C-f>", "<C-v>", "<Space>", "<Tab>", "<BS>", " aa" }) do
    keys(key)
    T.eq("Save & Exit", selected(), key)
  end
  api.nvim_win_set_cursor(win, { 2, 9 })
  vim.cmd("doautocmd CursorMoved")
  T.eq("Save & Exit", selected(), "a cursor moved in any other way is put back")

  T.eq("j/k or Up/Down select   <CR> confirm   <Esc> cancel", H.dialog().keys)
  keys("<Esc>")
  vim.wait(30)
  T.eq(false, api.nvim_win_is_valid(win))
  T.eq("change_review", s.state)
  T.ok(s.proposal)
end)

T.test("dialogs: padded on both sides of the border, at every size, and gone as a whole", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  vim.o.showbreak = "> "
  local question = "Which test runner should the new tests use? The repo has both configured, and they do not work with each other."
  local decision = { type = "decision", question = question, options = { { label = "A", detail = ("long "):rep(30) }, { label = "B" } } }
  local s = H.to_change({ plan = { H.plan }, step = { decision } })
  local opens = {
    [question:sub(1, 5)] = sherpa.decide,
    Sessi = sherpa.exit,
    [""] = function()
      sherpa.ask(nil, false)
    end,
  }
  for start, open in pairs(opens) do
    for _, size in ipairs({ { 160, 50, 2, 1 }, { 80, 40, 2, 1 }, { 60, 40, 1, 1 }, { 80, 12, 2, 0 }, { 24, 12, 1, 0 } }) do
      -- Opened at this size, and then also resized to it.
      for _, first in ipairs({ size, { 100, 45 } }) do
        vim.o.columns, vim.o.lines = first[1], first[2]
        open()
        vim.o.columns, vim.o.lines = size[1], size[2]
        vim.cmd("doautocmd VimResized")
        local what = string.format("%q at %dx%d", start, size[1], size[2])
        local d = H.dialog()
        T.eq(start, d.lines[1]:sub(1, 5), what)
        local text, frame = api.nvim_win_get_config(d.win), api.nvim_win_get_config(d.frame)
        local x, y = size[3], size[4]
        T.eq({ 2 * x + 1, 2 * y + 1 }, { text.col - frame.col, text.row - frame.row }, what .. ": the room at the top left")
        T.eq({ 4 * x + 2, 4 * y + 2 }, { frame.width - text.width, frame.height - text.height }, what .. ": and as much on the other sides")
        T.ok(frame.row + frame.height < size[2] and frame.col + frame.width <= size[1], what .. ": it fits on the screen")
        T.ok(text.zindex > frame.zindex and not frame.focusable, what)
        for _, r in ipairs(d.rows) do
          T.eq(frame.width - x, api.nvim_strwidth(r), what .. ": a straight border: " .. r)
        end
        T.eq(frame.height - 2 * y, #d.rows, what)
        if size[2] >= 40 and start ~= "" then
          T.eq(api.nvim_win_text_height(d.win, {}).all, text.height, what .. ": all of the text is in view")
        end
        T.eq("NONE", vim.wo[d.win].showbreak)
        if first == size then
          keys("<Esc>")
          vim.cmd.stopinsert()
          vim.wait(10)
          pcall(api.nvim_win_close, d.win, true)
        else
          vim.cmd("close!") -- not one of its own keys
        end
        T.eq({ false, false }, { api.nvim_win_is_valid(d.win), api.nvim_win_is_valid(d.frame) }, what)
      end
    end
  end
  vim.o.showbreak = ""
  T.eq("decision", s.state)
end)

T.test("dialogs: the first prompt has the name in the middle of the room above its border", function()
  H.fixture()
  H.script({ plan = { H.plan } })
  local name = "Sherpa ⛰︎ AI pairing for Neovim"
  -- The room outside the border, which is the same above and below it.
  for _, size in ipairs({ { 160, 50, 3 }, { 60, 17, 3 }, { 60, 16, 1 }, { 60, 13, 1 }, { 60, 12, 0 } }) do
    vim.o.columns, vim.o.lines = size[1], size[2]
    sherpa.start()
    local d = H.dialog()
    local room = size[3]
    local rows = api.nvim_buf_get_lines(api.nvim_win_get_buf(d.frame), 0, -1, false)
    local top, bottom
    for i, row in ipairs(rows) do
      top = top or row:find("╭", 1, true) and i
      bottom = row:find("╰", 1, true) and i or bottom
    end
    local frame = api.nvim_win_get_config(d.frame)
    T.eq({ room, room }, { top - 1, frame.height - bottom }, "the same above and below at " .. size[2] .. " lines")
    T.eq({ "Agent: what do you want to build or change?", room > 0 and name or nil }, { d.title, d.heading })
    T.ok(frame.height <= size[2] - 1, "it fits the screen")
    local inner = room > 0 and 1 or 0
    T.eq(top + inner, api.nvim_win_get_config(d.win).row - frame.row, "the text is in the border")
    if room > 0 then
      local at = (room + 1) / 2
      for i = 1, top - 1 do
        T.eq(i == at and name or "", vim.trim(rows[i]), "in the middle")
      end
      T.eq(rows[at]:find("Sherpa", 1, true) - 1, api.nvim_strwidth(rows[top]:match("^(.-)Agent")), "in line with the title")
    end
    vim.cmd.stopinsert()
    api.nvim_win_close(d.win, true)
  end
  vim.o.columns, vim.o.lines = 28, 50
  sherpa.start()
  T.ok(H.dialog().heading:find("^Sherpa ⛰︎ .*…$"), "it is cut on a narrow screen")
  vim.cmd.stopinsert()
  vim.cmd("close")
  vim.o.columns, vim.o.lines = 160, 50
  sherpa.start("fix calc")
  H.idle()
  sherpa.ask(nil, false)
  T.eq(nil, H.dialog().heading, "only the first one")
end)

T.test("dialogs: the title and the keys have the background of the dialog in every theme", function()
  sherpa.setup({ mappings = false })
  local names = { "FloatTitle", "FloatFooter", "FloatBorder" }
  local ours = { "SherpaFloatTitle", "SherpaFloatKey", "SherpaFloatBorder" }
  local before = {}
  for i, name in ipairs(names) do
    before[name] = api.nvim_get_hl(0, { name = name })
    api.nvim_set_hl(0, name, { fg = 0x100000 + i, bg = 0x202020, bold = true })
    api.nvim_set_hl(0, ours[i], {})
    vim.cmd("hi clear " .. ours[i])
  end
  sherpa.setup_highlights()
  for i, name in ipairs(ours) do
    local d = api.nvim_get_hl(0, { name = name, link = false })
    T.eq({ 0x100000 + i, true, nil }, { d.fg, d.bold, d.bg }, name)
  end
  for name, def in pairs(before) do
    api.nvim_set_hl(0, name, def)
  end
end)

T.test("exit: the selected row is always told apart from the dialog", function()
  H.fixture()
  H.to_change({ plan = { H.plan }, step = { H.fix } })
  local before = {}
  for _, name in ipairs({ "PmenuSel", "Visual", "NormalFloat", "SherpaSelection" }) do
    before[name] = api.nvim_get_hl(0, { name = name })
  end
  local function check(want, groups)
    for name, def in pairs(groups) do
      api.nvim_set_hl(0, name, def)
    end
    sherpa.exit()
    T.eq("Cancel", selected(want))
    keys("jj")
    T.eq("Nuke", selected(want), "all three rows look the same when selected")
    keys("<Esc>")
    vim.wait(10)
  end
  vim.o.termguicolors = true
  local ok, err = pcall(function()
    check("PmenuSel", { NormalFloat = { bg = 0x3c3836 }, PmenuSel = { bg = 0x83a598 }, Visual = { bg = 0xffffff } })
    check("Visual", { PmenuSel = { bg = 0x504945 } })
    check("PmenuSel", { PmenuSel = { fg = 0xebdbb2, bg = 0x3c3836, reverse = true } })
    check("SherpaReverse", { PmenuSel = { bg = 0x504945 }, Visual = { bg = 0x504945 } })
    check("SherpaSelection", { SherpaSelection = { bg = 0x0000ff } })
  end)
  vim.o.termguicolors = false
  for name, def in pairs(before) do
    api.nvim_set_hl(0, name, def)
  end
  T.ok(ok, err)
end)

T.test("exit: Exit stops a running agent, drops the proposal and keeps accepted changes", function()
  local dir = H.fixture()
  vim.cmd.edit("calc.lua")
  local buf = api.nvim_get_current_buf()
  local s, calls = H.to_change({ plan = { H.plan }, step = { H.fix, { delay = 150, response = H.doc } } })
  s:accept()
  T.ok(s.busy, "the agent is preparing the next change")
  sherpa.exit()
  T.ok(table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("The agent is running and will be stopped", 1, true))
  keys("j<CR>")
  T.wait(function()
    return s.state == "stopped"
  end, "exit")
  T.eq(nil, s.busy)
  vim.wait(250)
  T.eq(nil, s.proposal, "late agent output is ignored")
  T.eq(0, #api.nvim_buf_get_extmarks(buf, diff.ns, 0, -1, {}))
  T.eq("  return a + b", H.read(dir .. "/calc.lua")[4], "the accepted change stays")
  T.eq(3, #calls)
  sherpa.start("again")
  T.eq("working", H.session().state, "a new session can start")
  H.idle()
end)

T.test("exit: Exit saves accepted changes but never the user's own unsaved edits", function()
  local dir = H.fixture()
  vim.fn.writefile({ "one" }, dir .. "/notes.txt")
  vim.cmd.edit("notes.txt")
  local notes = api.nvim_get_current_buf()
  api.nvim_buf_set_lines(notes, -1, -1, false, { "mine, unsaved" })
  local touch = { type = "change", step = 2, title = "Notes", file = "notes.txt", edits = { { search = "one\n", replace = "ONE\n" } } }
  local s = two_accepts({ H.fix, touch, { type = "done" } }, { write_on_accept = false })
  H.idle()
  T.eq("  return a - b", H.read(dir .. "/calc.lua")[4], "write_on_accept = false leaves it to the exit")
  T.ok(s:exit("keep"))
  T.eq("  return a + b", H.read(dir .. "/calc.lua")[4], "accepted change is saved on exit")
  T.eq({ "one" }, H.read(dir .. "/notes.txt"), "a buffer with the user's unsaved edits is not written")
  T.eq({ "ONE", "mine, unsaved" }, api.nvim_buf_get_lines(notes, 0, -1, false))
  T.eq(true, vim.bo[notes].modified)
  T.ok(H.log():find("Not written, because these buffers also hold unsaved edits of yours: notes.txt", 1, true))
end)

T.test("nuke: repeated accepts in one file are all taken back out", function()
  local dir = H.fixture()
  vim.cmd.edit("calc.lua")
  local buf = api.nvim_get_current_buf()
  local s = two_accepts()
  T.eq("-- Adds two numbers.", H.read(dir .. "/calc.lua")[3])
  sherpa.exit()
  keys("jj<CR>")
  T.wait(function()
    return s.state == "stopped"
  end, "nuke")
  T.eq(ORIGINAL, H.read(dir .. "/calc.lua"))
  T.eq(ORIGINAL, api.nvim_buf_get_lines(buf, 0, -1, false))
  T.eq(false, vim.bo[buf].modified)
  T.eq(nil, s.busy, "the agent was stopped")
  T.ok(H.log():find("2 accepted change(s) in 1 file(s) were taken back out", 1, true))
end)

T.test("nuke: a file the session created is removed again, with its directories", function()
  local dir = H.fixture()
  vim.fn.mkdir(dir .. "/lib")
  local s = two_accepts({ H.fix, CREATE, { type = "done" } })
  H.idle()
  T.eq({ "return {}" }, H.read(dir .. "/lib/deep/util.lua"))
  T.ok(s:exit("nuke"))
  T.eq(nil, vim.uv.fs_stat(dir .. "/lib/deep/util.lua"))
  T.eq(nil, vim.uv.fs_stat(dir .. "/lib/deep"), "a directory the session made is removed")
  T.ok(vim.uv.fs_stat(dir .. "/lib"), "a directory that was already there stays")
  T.eq(ORIGINAL, H.read(dir .. "/calc.lua"))
end)

T.test("nuke: no window is left on a file that it deleted", function()
  local dir = H.fixture()
  vim.cmd.edit("calc.lua")
  local s = two_accepts({ H.fix, CREATE, { type = "done" } })
  H.idle()
  vim.cmd.edit("lib/deep/util.lua")
  local buf = api.nvim_get_current_buf()
  vim.cmd("split")
  vim.cmd("enew")
  vim.cmd("buffer " .. buf)
  T.ok(s:exit("nuke"))
  T.eq(nil, vim.uv.fs_stat(dir .. "/lib/deep/util.lua"))
  T.ok(not api.nvim_buf_is_valid(buf), "its buffer is gone")
  T.eq("", vim.fn.execute("checktime"), "so Neovim does not report the file as lost")
  local names = vim.tbl_map(function(w)
    return vim.fs.basename(api.nvim_buf_get_name(api.nvim_win_get_buf(w)))
  end, api.nvim_list_wins())
  T.eq({ "", "calc.lua" }, names, "every window shows what it did before")
end)

T.test("nuke: unrelated edits made during the session survive, saved or not", function()
  local dir = H.fixture()
  vim.cmd.edit("calc.lua")
  local buf = api.nvim_get_current_buf()
  local s = two_accepts()
  api.nvim_buf_set_lines(buf, -1, -1, false, { "-- saved by the user" })
  vim.cmd("silent write")
  api.nvim_buf_set_lines(buf, 0, 1, false, { "local M = {} -- unsaved by the user" })
  T.ok(s:exit("nuke"))
  local want = vim.list_slice(ORIGINAL)
  want[#want + 1] = "-- saved by the user"
  T.eq(want, H.read(dir .. "/calc.lua"), "disk: session changes gone, the user's saved edit kept")
  want[1] = "local M = {} -- unsaved by the user"
  T.eq(want, api.nvim_buf_get_lines(buf, 0, -1, false), "buffer: the unsaved edit is kept as well")
  T.eq(true, vim.bo[buf].modified)
end)

T.test("nuke: unsaved work from before the session is kept and the disk is left alone", function()
  local dir = H.fixture()
  vim.cmd.edit("calc.lua")
  local buf = api.nvim_get_current_buf()
  api.nvim_buf_set_lines(buf, -1, -1, false, { "-- unsaved note" })
  local before = api.nvim_buf_get_lines(buf, 0, -1, false)
  local s = two_accepts()
  T.eq(ORIGINAL, H.read(dir .. "/calc.lua"), "nothing was written while unsaved work was there")
  T.ok(s:exit("nuke"))
  T.eq(before, api.nvim_buf_get_lines(buf, 0, -1, false))
  T.eq(true, vim.bo[buf].modified)
  T.eq(ORIGINAL, H.read(dir .. "/calc.lua"))
end)

T.test("nuke: a conflict refuses the whole rollback and changes nothing", function()
  local dir = H.fixture()
  vim.cmd.edit("calc.lua")
  local buf = api.nvim_get_current_buf()
  local s = two_accepts({ H.fix, CREATE, { type = "done" } })
  H.idle()
  -- The user rewrites the very line the session changed.
  api.nvim_buf_set_lines(buf, 3, 4, false, { "  return a * b" })
  vim.cmd("silent write")
  local disk = H.read(dir .. "/calc.lua")
  sherpa.exit()
  keys("jj<CR>")
  vim.wait(50)
  T.eq("done", s.state, "the session is still there")
  T.eq(disk, H.read(dir .. "/calc.lua"), "the conflicting file is untouched")
  T.eq({ "return {}" }, H.read(dir .. "/lib/deep/util.lua"), "and so is every other file: all or nothing")
  T.ok(H.log():find("Nuke refused", 1, true))
  T.ok(H.log():find("calc.lua:4: later edits overlap a session change", 1, true))
  T.ok(T.notes[#T.notes].msg:find("nothing was changed", 1, true))

  -- Once the overlap is gone the same rollback goes through.
  api.nvim_buf_set_lines(buf, 3, 4, false, { "  return a + b" })
  vim.cmd("silent write")
  T.ok(s:exit("nuke"))
  T.eq(ORIGINAL, H.read(dir .. "/calc.lua"))
  T.eq(nil, vim.uv.fs_stat(dir .. "/lib/deep/util.lua"))
end)

T.test("nuke: refuses to delete a created file the user added to, or a file that vanished", function()
  local dir = H.fixture()
  vim.cmd.edit("calc.lua")
  local s = two_accepts({ H.fix, CREATE, { type = "done" } })
  H.idle()
  vim.fn.writefile({ "return {}", "-- the user's own line" }, dir .. "/lib/deep/util.lua")
  T.eq(false, s:exit("nuke"))
  T.ok(H.log():find("this new file has content that did not come from the session", 1, true), H.log())
  T.eq("  return a + b", H.read(dir .. "/calc.lua")[4], "nothing was reverted")
  T.eq(2, #H.read(dir .. "/lib/deep/util.lua"))

  vim.fn.writefile({ "return {}" }, dir .. "/lib/deep/util.lua")
  vim.fn.delete(dir .. "/calc.lua")
  T.eq(false, s:exit("nuke"))
  T.ok(H.log():find("calc.lua: the file is gone from disk", 1, true))
  T.eq({ "return {}" }, H.read(dir .. "/lib/deep/util.lua"))
  T.ok(s:exit("keep"), "exiting and keeping the changes is still possible")
end)

T.test("nuke: leaves edit mode cleanly, and a refusal keeps the hand edits", function()
  local dir = H.fixture()
  vim.cmd.edit("calc.lua")
  local buf = api.nvim_get_current_buf()
  local s = H.to_change({ plan = { H.plan }, step = { H.fix, H.doc } })
  s:accept()
  H.idle()
  T.ok(s:edit())
  api.nvim_buf_set_lines(buf, 2, 3, false, { "-- Adds." })
  -- A conflicting edit elsewhere in the same file, made in edit mode, is part of the
  -- proposal and not of the file, so the rollback is clean.
  T.ok(s:exit("nuke"))
  T.eq(nil, s.editing)
  T.eq(ORIGINAL, api.nvim_buf_get_lines(buf, 0, -1, false))
  T.eq(ORIGINAL, H.read(dir .. "/calc.lua"))
  T.eq(false, vim.bo[buf].modified)
end)

-- The UI goes with the session --------------------------------------------------

local function no_ui(msg)
  T.eq({}, H.sherpa_wins(), msg .. ": no Sherpa window in any tab")
  T.eq(false, panel.is_open(), msg)
  T.eq(nil, panel.timer, msg .. ": the clock is stopped")
  T.eq(false, (pcall(api.nvim_get_autocmds, { group = "SherpaPanel" })), msg .. ": no sidebar autocommands are left")
end

local ENDS = {
  keep = function()
    sherpa.exit()
    keys("j<CR>")
  end,
  nuke = function()
    sherpa.exit()
    keys("jj<CR>")
  end,
  ["exit keep"] = function()
    vim.cmd("Sherpa exit keep")
  end,
  ["exit nuke"] = function()
    vim.cmd("Sherpa exit nuke")
  end,
  stop = function()
    vim.cmd("Sherpa stop")
  end,
}

T.test("exit ui: every way out closes the sidebar from every pane, idle or busy", function()
  for how, leave in pairs(ENDS) do
    for _, pane in ipairs({ "code", "log", "status" }) do
      for _, busy in ipairs({ false, true }) do
        local msg = string.format("%s from %s, %s", how, pane, busy and "busy" or "idle")
        local dir = H.fixture()
        vim.cmd.edit("calc.lua")
        vim.cmd("vsplit")
        vim.cmd("wincmd l")
        local win = api.nvim_get_current_win() -- the second of two code windows
        api.nvim_win_set_cursor(win, { 5, 0 })
        local s = H.to_change({
          plan = { H.plan },
          step = { H.fix, { delay = busy and 40 or 0, messages = { "late message" }, response = H.doc } },
        }, { follow = false })
        s:accept()
        if not busy then
          H.idle()
        end
        T.eq(busy, s.busy ~= nil, msg)
        if pane ~= "code" then
          api.nvim_set_current_win(pane == "log" and panel.log_win or panel.plan_win)
        end
        local cursor = api.nvim_win_get_cursor(win)
        leave()
        T.wait(function()
          return s.state == "stopped"
        end, msg)
        no_ui(msg)
        T.eq(win, api.nvim_get_current_win(), msg .. ": back in the window the user came from")
        T.eq(cursor, api.nvim_win_get_cursor(win), msg)
        T.eq("n", api.nvim_get_mode().mode, msg)
        T.eq(2, #api.nvim_tabpage_list_wins(0), msg .. ": the user's windows are left alone")

        -- Everything that was in flight gets its chance to bring something back.
        local log = H.log()
        vim.wait(busy and 90 or 10)
        vim.cmd("doautocmd WinResized")
        vim.cmd("doautocmd ColorScheme")
        s:refresh()
        s:log("agent", "too late")
        no_ui(msg .. ", later")
        T.eq(nil, s.proposal, msg)
        T.eq(log, H.log(), msg .. ": nothing is logged after the end")
        local kept = not how:find("nuke", 1, true)
        T.eq(kept and "  return a + b" or "  return a - b", H.read(dir .. "/calc.lua")[4], msg)
        vim.cmd("silent! only")
      end
    end
  end
end)

T.test("exit ui: during planning, a question, a review and a revision", function()
  local slow = function(response)
    return { delay = 40, messages = { "late message" }, response = response }
  end
  local answer, review = { type = "answer", text = "late" }, { type = "review", feedback = "late" }
  local turns = {
    plan = function() end,
    ask = function(s)
      s:ask("why?")
    end,
    revise = function(s)
      s:revise("shorter")
    end,
    review = function(s)
      s:edit()
      api.nvim_buf_set_lines(s.proposal.bufnr, 3, 4, false, { "  return b + a" })
      s:edit()
    end,
    edit = function(s) -- the agent is idle, but the buffer holds the proposal
      s:edit()
    end,
  }
  for kind, turn in pairs(turns) do
    local dir = H.fixture()
    vim.cmd.edit("calc.lua")
    local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
    H.script({ plan = { kind == "plan" and slow(H.plan) or H.plan }, step = { H.fix }, ask = { slow(answer) }, revise = { slow(H.fix) }, review = { slow(review) } })
    sherpa.start("fix calc")
    local s = H.session()
    if kind ~= "plan" then
      H.idle()
      s:accept()
      H.idle()
    end
    turn(s)
    T.eq(kind ~= "edit" and kind or nil, s.busy and s.busy.kind)
    api.nvim_set_current_win(panel.log_win)
    vim.cmd("Sherpa exit keep")
    no_ui(kind)
    vim.wait(80)
    no_ui(kind .. ", later")
    T.eq(win, api.nvim_get_current_win(), kind)
    T.eq(ORIGINAL, api.nvim_buf_get_lines(buf, 0, -1, false), kind .. ": nothing unaccepted stays in the buffer")
    T.eq(ORIGINAL, H.read(dir .. "/calc.lua"), kind)
  end
end)

T.test("exit ui: copies in splits and tabs, and an open prompt, go too", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local win = api.nvim_get_current_win()
  local s = H.to_change({ plan = { H.plan }, step = { H.fix } })
  api.nvim_set_current_win(panel.log_win)
  vim.cmd("split")
  vim.cmd("tab split")
  api.nvim_set_current_win(win)
  sherpa.ask()
  T.ok(in_float())
  T.ok(#H.sherpa_wins() >= 5)
  s:exit("keep")
  no_ui("copies")
  T.eq(1, #api.nvim_list_tabpages())
  T.eq(win, api.nvim_get_current_win())
end)

T.test("exit ui: works when the sidebar holds the last windows", function()
  for _, how in ipairs({ "keep", "nuke" }) do
    H.fixture()
    vim.cmd.edit("calc.lua")
    local buf = api.nvim_get_current_buf()
    local s = H.to_change({ plan = { H.plan }, step = { H.fix } })
    vim.o.hidden = true
    vim.cmd("close")
    T.eq({ panel.log_win, panel.plan_win }, vim.tbl_filter(function(w)
      return api.nvim_win_get_config(w).relative == ""
    end, api.nvim_list_wins()), "only the sidebar is left")
    T.ok(s:exit(how))
    no_ui(how)
    T.eq(1, #api.nvim_list_wins())
    T.eq(buf, api.nvim_get_current_buf(), "the file is shown again")
    T.eq("", vim.wo.winbar)
    T.eq("", vim.wo.statuscolumn)
    sherpa.start("again")
    T.eq(require("sherpa.config").options.panel.width, api.nvim_win_get_width(panel.log_win), "and the full width is not remembered")
    H.idle():stop()
  end
end)

T.test("exit ui: a prompt of the ended session cannot touch the next one", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local s = H.to_change({ plan = { H.plan }, step = { H.fix } })
  sherpa.ask()
  keys("iwhy?<CR>") -- the question is submitted from a scheduled callback
  s:exit("keep")
  vim.wait(20)
  no_ui("late question")
  T.eq(nil, s.busy)
  s:accept()
  T.eq(nil, s.busy, "no turn starts after the end")
  no_ui("late accept")

  vim.cmd("Sherpa")
  T.ok(in_float(), "a bare :Sherpa asks for the next goal instead of the old sidebar")
  keys("inext goal<CR>")
  T.wait(function()
    return H.session() ~= s
  end, "the next session")
  H.idle()
  T.ok(panel.is_open(), "a new session opens the sidebar")
  s:log("agent", "from the past")
  s:refresh()
  T.eq(H.session(), panel.last)
  T.eq(nil, H.log():find("from the past", 1, true))
end)

T.test("exit ui: Cancel and a refused Nuke leave everything where it is", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local buf = api.nvim_get_current_buf()
  local s = H.to_change({ plan = { H.plan }, step = { H.fix, H.doc } })
  s:accept()
  H.idle()
  local wins = api.nvim_list_wins()
  for _, w in ipairs({ api.nvim_get_current_win(), panel.log_win, panel.plan_win }) do
    api.nvim_set_current_win(w)
    sherpa.exit()
    keys("<Esc>")
    vim.wait(10)
    T.eq(wins, api.nvim_list_wins(), "cancel")
    T.eq(w, api.nvim_get_current_win(), "the focus stays in the pane")
  end
  api.nvim_buf_set_lines(buf, 3, 4, false, { "  return a * b" })
  vim.cmd("doautocmd ColorScheme")
  for _, w in ipairs({ panel.log_win, panel.plan_win }) do
    api.nvim_set_current_win(w)
    sherpa.exit()
    keys("jj<CR>")
    vim.wait(20)
    T.eq("change_review", s.state, "refused")
    T.eq(wins, api.nvim_list_wins())
    T.eq(w, api.nvim_get_current_win())
  end
  T.ok(H.log():find("Nuke refused", 1, true))
  T.ok(H.status():find("waiting for you", 1, true), "the status is still live")
end)

T.test("exit ui: what the user has to know is notified, since the log is gone", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  api.nvim_buf_set_lines(0, -1, -1, false, { "-- mine" })
  local s = H.to_change({ plan = { H.plan }, step = { H.fix, H.doc } })
  s:accept()
  H.idle()
  s:exit("keep")
  local said = table.concat(vim.tbl_map(function(n)
    return n.msg
  end, T.notes), "\n")
  T.ok(said:find("Not written, because these buffers also hold unsaved edits of yours: calc.lua", 1, true), said)
  T.ok(said:find("Session ended. 1 accepted change(s) were kept.", 1, true), said)
end)

T.test("exit: command forms and guards", function()
  H.fixture()
  vim.cmd("Sherpa exit")
  T.ok(T.notes[#T.notes].msg:find("no active session", 1, true))
  local s = H.to_change({ plan = { H.plan }, step = { H.fix } })
  vim.cmd("Sherpa exit sideways")
  T.eq("change_review", s.state)
  vim.cmd("Sherpa exit nuke")
  T.eq("stopped", s.state)
  T.ok(vim.tbl_contains(vim.fn.getcompletion("Sherpa e", "cmdline"), "exit"))
end)
