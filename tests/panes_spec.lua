-- The windows of the sidebar belong to Sherpa: whatever a picker or a command opens in one of
-- them goes to the code. And the sidebar can be hidden for a while, see "hide:" below.
local H = require("helpers")
local tui = require("tui")
local sherpa = require("sherpa")
local panel = require("sherpa.panel")
local nav = require("sherpa.nav")
local api = vim.api

local PANES = { "log_win", "input_win", "plan_win" }

--- Let what is scheduled run.
local function settle()
  vim.wait(30, function()
    return false
  end, 5)
end

--- A buffer like the one of a dashboard plugin.
local function dashboard()
  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, { "NEOVIM", "", "Ship." })
  api.nvim_win_set_buf(0, buf)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].modifiable = false
end

local function files()
  local dir = H.fixture()
  vim.fn.writefile({ "one", "two", "three" }, dir .. "/notes.txt")
  vim.fn.writefile({ "a", "b", "c", "d" }, dir .. "/other.txt")
  vim.cmd("silent tabnew | silent tabonly")
  return dir
end

--- What a window shows: the name of a file, or the type of a buffer without one.
local function shows(win)
  local buf = api.nvim_win_get_buf(win)
  local name = vim.fs.basename(api.nvim_buf_get_name(buf))
  return name ~= "" and name or vim.bo[buf].buftype
end

--- The windows of the code, from the left and the top.
local function code()
  return vim.tbl_map(shows, vim.tbl_filter(nav.is_code_win, api.nvim_tabpage_list_wins(0)))
end

--- Every pane shows what belongs in it, one above the other at the right, and has its size.
local function intact(when)
  T.ok(panel.is_open(), when .. ": the sidebar is there")
  T.eq({ panel.log_buf, panel.message.buf, panel.plan_buf }, {
    api.nvim_win_get_buf(panel.log_win),
    api.nvim_win_get_buf(panel.input_win),
    api.nvim_win_get_buf(panel.plan_win),
  }, when .. ": the panes")
  local screen = vim.fn.winlayout()[2]
  T.eq({ "col", { { "leaf", panel.log_win }, { "leaf", panel.input_win }, { "leaf", panel.plan_win } } }, screen[#screen], when .. ": nothing else is in the sidebar")
  for _, name in ipairs(PANES) do
    T.eq({ 56, true }, { api.nvim_win_get_width(panel[name]), vim.wo[panel[name]].winfixwidth }, when .. ": the width of " .. name)
  end
  T.ok(panel.pins.foot and panel.pins.box_foot, when .. ": with the pinned rows")
  T.eq("Chat", (H.title(panel.log_win):gsub("[─━ ]", "")), when)
end

local function start()
  H.script({ plan = { H.plan }, step = { H.fix, H.doc } })
  sherpa.start()
  vim.cmd.stopinsert()
  api.nvim_buf_set_lines(panel.message.buf, 0, -1, false, { "my draft" })
  settle()
end

--- What pickers do: go to a window, show a buffer in it and put the cursor there.
local function pick(win, file, line)
  api.nvim_set_current_win(win)
  vim.cmd("buffer " .. vim.fn.bufadd(file))
  if line then
    api.nvim_win_set_cursor(0, { line, 0 })
  end
  settle()
end

local function hidden(when)
  T.eq({ false, 0 }, { panel.is_open(), #vim.tbl_filter(function(w)
    return api.nvim_win_get_config(w).focusable
  end, H.sherpa_wins()) }, when .. ": no window of the sidebar is left")
end

T.test("panes: a file that is opened in any of them replaces the dashboard, and the pane stays", function()
  for _, name in ipairs(PANES) do
    for how, open in pairs({
      picker = function(win)
        pick(win, "notes.txt", 2)
      end,
      edit = function(win)
        api.nvim_set_current_win(win)
        vim.cmd("edit +2 notes.txt")
        settle()
      end,
    }) do
      files()
      dashboard()
      local win = api.nvim_get_current_win()
      start()
      local chat = H.log()
      local when = how .. " in " .. name
      open(panel[name])
      intact(when)
      T.eq({ { "notes.txt" }, win, { 2, 0 } }, { code(), api.nvim_get_current_win(), api.nvim_win_get_cursor(0) }, when)
      T.eq({ chat, "my draft" }, { H.log(), require("sherpa.chat").text() }, when)
      T.eq({ "", false }, { vim.wo[win].winbar, vim.wo[win].winfixwidth }, when .. ": the file looks like a file")
      H.session():stop()
      sherpa.session = nil
    end
  end
end)

T.test("panes: a file goes to the window that was used last, and every other window stays", function()
  files()
  vim.cmd.edit("calc.lua")
  vim.cmd("rightbelow vsplit other.txt")
  vim.cmd("wincmd h")
  local left = api.nvim_get_current_win()
  start()
  api.nvim_set_current_win(left)
  pick(panel.log_win, "notes.txt")
  intact("two files")
  T.eq({ { "notes.txt", "other.txt" }, left }, { code(), api.nvim_get_current_win() })
  -- One that is in view already is only gone to, and the cursor stays unless a line was asked for.
  local right = vim.fn.bufwinid("other.txt")
  api.nvim_win_set_cursor(right, { 3, 0 })
  pick(panel.plan_win, "other.txt")
  T.eq({ { "notes.txt", "other.txt" }, right, 3 }, { code(), api.nvim_get_current_win(), vim.fn.line(".") }, "in view already")
  pick(panel.plan_win, "other.txt", 4)
  T.eq({ right, 4 }, { api.nvim_get_current_win(), vim.fn.line(".") }, "with a line")
  intact("in view already")
  -- A script that opens one without going there does not take the focus either.
  api.nvim_set_current_win(left)
  api.nvim_win_set_buf(panel.plan_win, vim.fn.bufadd("calc.lua"))
  settle()
  T.eq({ { "calc.lua", "other.txt" }, left }, { code(), api.nvim_get_current_win() }, "without the focus")
  intact("without the focus")
end)

T.test("panes: unsaved text stays, also when Neovim does not hide it", function()
  files()
  vim.cmd.edit("other.txt")
  local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
  api.nvim_buf_set_lines(buf, 0, 1, false, { "unsaved" })
  start()
  pick(panel.log_win, "notes.txt")
  intact("hidden")
  T.eq({ { "notes.txt" }, true, "unsaved" }, { code(), vim.bo[buf].modified, api.nvim_buf_get_lines(buf, 0, 1, false)[1] }, "as any :edit does with 'hidden'")
  api.nvim_win_set_buf(win, buf)
  local ok, err = pcall(function()
    vim.o.hidden = false
    pick(panel.log_win, "calc.lua")
    intact("nohidden")
    local all = code()
    table.sort(all)
    T.eq({ { "calc.lua", "other.txt" }, "calc.lua" }, { all, shows(0) }, "next to it")
    T.eq({ true, "unsaved" }, { vim.bo[buf].modified, api.nvim_buf_get_lines(buf, 0, 1, false)[1] })
  end)
  vim.o.hidden = true
  T.ok(ok, err)
end)

T.test("panes: a terminal, a list, a file tree or a fixed window does not make room for a file", function()
  local function scratch(buftype, opts)
    return function()
      dashboard()
      if buftype ~= "nofile" then
        vim.bo.bufhidden, vim.bo.modifiable = "hide", true
        api.nvim_buf_set_lines(0, 0, -1, false, {})
        vim.bo.buftype = buftype
      end
      for name, value in pairs(opts or {}) do
        vim.wo[name] = value
      end
    end
  end
  for what, open in pairs({
    list = function()
      vim.fn.setqflist({ { filename = "calc.lua", lnum = 1, text = "x" } })
      vim.cmd("copen | only")
    end,
    help = scratch("help"),
    tree = scratch("nofile", { winfixwidth = true }),
    fixed = scratch("nofile", { winfixbuf = true }),
  }) do
    files()
    open()
    local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
    start()
    pick(panel.log_win, "notes.txt")
    intact(what)
    T.eq({ buf, "notes.txt", 2 }, { api.nvim_win_get_buf(win), shows(0), #code() }, what .. ": the file is next to it")
    H.session():stop()
    sherpa.session = nil
    vim.cmd("silent! only")
    vim.wo.winfixbuf, vim.wo.winfixwidth = false, false
  end
end)

T.test("panes: with no window for code left a file gets one next to the sidebar", function()
  files()
  vim.cmd.edit("calc.lua")
  local win = api.nvim_get_current_win()
  start()
  api.nvim_win_close(win, true)
  settle()
  pick(panel.input_win, "notes.txt")
  T.eq({ "notes.txt" }, code())
  intact("no code")
end)

T.test("panes: a split of a file from a pane goes to the code", function()
  for _, name in ipairs(PANES) do
    for _, start_with in ipairs({ "dashboard", "calc.lua" }) do
      for cmd, layout in pairs({ split = "col", vsplit = "row", ["rightbelow vsplit"] = "row", sbuffer = "col" }) do
        files()
        if start_with == "dashboard" then
          dashboard()
        else
          vim.cmd.edit(start_with)
        end
        start()
        local buf = vim.fn.bufadd("notes.txt")
        api.nvim_set_current_win(panel[name])
        vim.cmd(cmd .. " " .. (cmd == "sbuffer" and buf or "notes.txt"))
        settle()
        local when = string.format("%s from %s over %s", cmd, name, start_with)
        intact(when)
        T.eq({ "notes.txt", 2 }, { shows(0), #code() }, when)
        local screen = vim.fn.winlayout()[2]
        T.eq(layout == "row" and { "leaf", "leaf", "col" } or { "col", "col" }, vim.tbl_map(function(n)
          return n[1]
        end, screen), when .. ": both are next to the sidebar")
        T.eq({ "", false, false }, { vim.wo.winbar, vim.wo.winfixwidth, vim.wo.winfixheight }, when .. ": it looks like a file")
        H.session():stop()
        sherpa.session = nil
      end
    end
  end
end)

T.test("panes: every other split is left alone", function()
  files()
  vim.cmd.edit("calc.lua")
  start()
  vim.cmd("wincmd t")
  vim.cmd("split notes.txt")
  vim.cmd("vsplit other.txt")
  settle()
  intact("splits of the code")
  T.eq({ "col", 2 }, { vim.fn.winlayout()[2][1][1], #vim.fn.winlayout()[2][1][2] })
  T.eq({ "other.txt", "notes.txt", "calc.lua" }, code())
  -- A copy of Chat is one of the windows that can be made of it.
  api.nvim_set_current_win(panel.log_win)
  vim.cmd("split")
  settle()
  T.eq(panel.log_buf, api.nvim_get_current_buf())
  T.eq(2, #vim.fn.win_findbuf(panel.log_buf))
  vim.cmd("close")
  -- Below everything, and in another tab.
  api.nvim_set_current_win(panel.log_win)
  vim.cmd("botright split notes.txt")
  settle()
  T.eq({ "col", "notes.txt" }, { vim.fn.winlayout()[1], shows(vim.fn.winlayout()[2][2][2]) }, "below everything")
  vim.cmd("close")
  api.nvim_set_current_win(panel.log_win)
  vim.cmd("tab split notes.txt")
  settle()
  T.eq({ 2, { "notes.txt" } }, { vim.fn.tabpagenr("$"), code() }, "another tab")
  vim.cmd("tabclose")
  intact("in the end")
end)

T.test("panes: Chat keeps its place, a selection in it ends, and the change under review stays", function()
  files()
  vim.cmd.edit("calc.lua")
  local s = H.to_change({ plan = { H.plan }, step = { H.fix } })
  api.nvim_buf_set_lines(panel.message.buf, 0, -1, false, { "my draft" })
  for i = 1, 60 do
    s:log("agent", "message " .. i)
  end
  api.nvim_set_current_win(panel.log_win)
  vim.cmd("normal! 20G")
  settle()
  local buf, change = s.live.buf, H.marks(s.live.buf)
  pick(panel.log_win, "notes.txt", 3)
  intact("while a change is under review")
  T.eq({ "change_review", change, 20 }, { s.state, H.marks(buf), api.nvim_win_get_cursor(panel.log_win)[1] })
  T.eq("notes.txt", shows(0))
  sherpa.goto_change()
  T.eq("calc.lua", shows(0), "it can be gone back to")
  -- The next entry is shown as always.
  s:log("agent", "news")
  T.ok(panel.at_tail())
end)

T.test("panes: hiding the sidebar right after a file was opened in it loses neither", function()
  files()
  dashboard()
  start()
  api.nvim_set_current_win(panel.log_win)
  vim.cmd("buffer " .. vim.fn.bufadd("notes.txt"))
  sherpa.panel()
  settle()
  T.eq({ { "notes.txt" }, 1, "notes.txt" }, { code(), #api.nvim_tabpage_list_wins(0), shows(0) })
  sherpa.panel()
  intact("shown again")
end)

T.test("panes: what a script opens in one of them from another tab waits there", function()
  files()
  vim.cmd.edit("calc.lua")
  start()
  vim.cmd("tabnew other.txt")
  for _, name in ipairs(PANES) do
    api.nvim_win_set_buf(panel[name], vim.fn.bufadd("notes.txt"))
    settle()
    T.eq({ "other.txt" }, code(), name .. ": this tab stays as it is")
    require("sherpa.chat").focus()
    settle()
    T.eq({ 1, panel.input_win }, { vim.fn.tabpagenr(), api.nvim_get_current_win() }, name)
    intact(name)
    T.eq({ "notes.txt" }, code(), name)
    vim.cmd("tabnext")
  end
  vim.cmd("tabclose")
end)

T.test("panes: a buffer that is wiped when no window has it gets to the code", function()
  files()
  dashboard()
  start()
  api.nvim_set_current_win(panel.plan_win)
  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, { "a listing" })
  vim.bo[buf].bufhidden = "wipe"
  api.nvim_win_set_buf(0, buf)
  settle()
  intact("wiped")
  T.eq({ true, buf }, { api.nvim_buf_is_valid(buf), api.nvim_get_current_buf() })
end)

T.test("panes: typing a message does not go on in a file", function()
  tui.with([[
    vim.cmd("runtime plugin/sherpa.lua")
    vim.o.swapfile = false
    vim.g.mapleader = " "
    vim.fn.chdir(vim.fs.dirname(vim.fn.tempname()))
    vim.fn.writefile({ "beta" }, "beta.txt")
    require("sherpa").setup({ provider = "fake" })
  ]], 120, 36, function(t)
    t.keys(" ssdraft<C-o>:edit beta.txt<CR>")
    vim.wait(60)
    t.keys("x")
    T.eq({ "n", "beta.txt", { "eta" }, "draft" }, t.lua([[
      return { vim.api.nvim_get_mode().mode, vim.fn.expand("%:t"), vim.api.nvim_buf_get_lines(0, 0, -1, false), require("sherpa.chat").text() }
    ]]))
  end)
end)

T.test("panes: a window that opens or closes next to the sidebar does not change its width", function()
  tui.with([[
    vim.cmd("runtime plugin/sherpa.lua")
    vim.o.swapfile, vim.g.mapleader = false, " "
    require("sherpa").setup({ provider = "fake" })
    P = require("sherpa.panel")
    function WIDTHS()
      return vim.tbl_map(vim.api.nvim_win_get_width, { P.log_win, P.input_win, P.plan_win })
    end
  ]], 150, 36, function(t)
    t.keys(" ss<Esc><C-w>h")
    for _, want in ipairs({ 56, 47 }) do
      if want == 47 then
        t.keys("<C-w>l:vertical resize 47<CR><C-w>h") -- by the user, which counts
        vim.wait(40)
      end
      -- Like a file tree at the right.
      t.keys(":botright 40vnew | set winfixwidth<CR>")
      vim.wait(40)
      T.eq({ want, want, want }, t.lua("return WIDTHS()"), "opened")
      T.eq(40, t.lua("return vim.api.nvim_win_get_width(0)"))
      t.keys(":close<CR>")
      vim.wait(40)
      T.eq({ want, want, want }, t.lua("return WIDTHS()"), "closed")
      t.keys("<C-w>t:vsplit<CR>:vsplit<CR>:close<CR>:close<CR>")
      vim.wait(40)
      T.eq({ want, want, want }, t.lua("return WIDTHS()"), "splits of the code")
      T.eq(150 - 1 - want, t.lua("return vim.api.nvim_win_get_width(vim.fn.win_getid(1))"), "the code has the rest")
    end
    -- What leaves no trace, or is in another tab, does not count against the next resize.
    t.lua("vim.cmd('topleft vsplit | close')")
    t.keys(":tabnew<CR>:close<CR>")
    vim.wait(100)
    t.keys("<C-w>b:vertical resize 40<CR>")
    vim.wait(40)
    T.eq({ 40, 40, 40 }, t.lua("return WIDTHS()"), "by the user")
    -- The last window of the code is closed, and then Sherpa or the user makes one.
    for _, open in ipairs({ ":lua require('sherpa.nav').show(vim.fn.bufadd('x'), 1, true)<CR>", ":topleft vnew<CR>" }) do
      t.keys("<C-w>t:close<CR>")
      vim.wait(100)
      T.eq({ 150, 150, 150 }, t.lua("return WIDTHS()"), "all of the screen")
      t.keys(open)
      vim.wait(100)
      T.eq({ 40, 40, 40 }, t.lua("return WIDTHS()"), open)
      T.eq({ "row", 2 }, t.lua("local l = vim.fn.winlayout() return { l[1], #l[2] }"), open)
    end
  end)
end)

T.test("panes: the same with the sidebar at the bottom", function()
  for _, name in ipairs(PANES) do
    for _, cmd in ipairs({ "edit", "split", "vsplit" }) do
      files()
      dashboard()
      H.script({}, { panel = { position = "bottom" } })
      sherpa.start()
      vim.cmd.stopinsert()
      settle()
      local before = vim.fn.winlayout()[2][2]
      local height = api.nvim_win_get_height(panel.plan_win)
      api.nvim_set_current_win(panel[name])
      vim.cmd(cmd .. " notes.txt")
      settle()
      local when = cmd .. " in " .. name
      local screen = vim.fn.winlayout()[2]
      T.eq({ before, height }, { screen[#screen], api.nvim_win_get_height(panel.plan_win) }, when)
      T.eq({ "notes.txt", cmd == "edit" and 1 or 2 }, { shows(0), #code() }, when)
      sherpa.panel()
      hidden(when)
      sherpa.panel()
      T.ok(panel.is_open())
      H.session():stop()
      sherpa.session = nil
    end
  end
end)

-- Hide and show --------------------------------------------------------------------

local ON = { mappings = { prefix = "<leader>s" } }

local function keys(k)
  api.nvim_feedkeys(api.nvim_replace_termcodes(k, true, false, true), "x", false)
end

T.test("hide: from the code and from every section, with all of the screen for the code, and back", function()
  files()
  vim.g.mapleader = " "
  vim.cmd.edit("calc.lua")
  vim.cmd("rightbelow vsplit other.txt")
  local left, right = vim.fn.bufwinid("calc.lua"), vim.fn.bufwinid("other.txt")
  H.script({ plan = { H.plan }, step = { H.fix } }, ON)
  sherpa.start("fix calc")
  H.idle()
  api.nvim_buf_set_lines(panel.message.buf, 0, -1, false, { "my draft", "second" })
  api.nvim_win_set_cursor(panel.input_win, { 2, 3 })
  api.nvim_win_set_width(panel.log_win, 48)
  settle()
  for _, from in ipairs({ "code", "log_win", "input_win", "plan_win" }) do
    api.nvim_set_current_win(left)
    api.nvim_win_set_cursor(left, { 3, 2 })
    if from ~= "code" then
      api.nvim_set_current_win(panel[from])
    end
    local log = H.log()
    keys(" sh")
    hidden(from)
    T.eq({ left, { 3, 2 }, "n" }, { api.nvim_get_current_win(), api.nvim_win_get_cursor(0), api.nvim_get_mode().mode }, from .. ": in the code, where it was")
    T.eq(vim.o.columns - 1, api.nvim_win_get_width(left) + api.nvim_win_get_width(right), from .. ": all of the screen")
    T.eq({ "calc.lua", "other.txt" }, code())
    keys(" sh")
    T.ok(panel.is_open(), from)
    T.eq({ left, { 3, 2 } }, { api.nvim_get_current_win(), api.nvim_win_get_cursor(0) }, from .. ": it comes back without the focus")
    T.eq({ 48, log, { "my draft", "second" }, { 2, 3 } }, {
      api.nvim_win_get_width(panel.log_win),
      H.log(),
      api.nvim_buf_get_lines(panel.message.buf, 0, -1, false),
      api.nvim_win_get_cursor(panel.input_win),
    }, from .. ": as it was")
  end
  -- The start key shows it as well, and goes to the Message box.
  keys(" sh")
  keys(" ss")
  T.eq({ panel.input_win, { 2, 3 }, "n" }, { api.nvim_get_current_win(), api.nvim_win_get_cursor(0), api.nvim_get_mode().mode })
end)

T.test("hide: nothing that happens brings the sidebar back, and the work goes on", function()
  files()
  vim.g.mapleader = " "
  vim.cmd.edit("calc.lua")
  local win = api.nvim_get_current_win()
  local decision = { type = "decision", question = "Which one?", options = { { label = "A", detail = "" }, { label = "B", detail = "" } } }
  local calls = H.script({
    plan = { { delay = 40, response = H.plan } },
    step = { { delay = 40, response = H.fix }, { delay = 40, response = decision }, { delay = 40, response = H.doc } },
    ask = { { delay = 40, response = { type = "answer", text = "Because." } } },
  }, ON)
  sherpa.start("fix calc")
  local s = H.session()
  keys(" sh")
  T.ok(s.busy, "hidden while the agent works")
  hidden("while the agent works")
  H.idle()
  T.eq("plan_review", s.state)
  hidden("a plan")
  s:refresh()
  s:accept()
  hidden("the next turn")
  H.idle()
  T.eq({ "change_review", "calc.lua", win }, { s.state, shows(win), api.nvim_get_current_win() })
  T.ok(H.marks(s.live.buf) > 0, "the change is in the file")
  hidden("a change")
  H.edit(s, 4, 4, { "  return b + a" })
  T.eq("review", H.next(s))
  s:chat("why?")
  H.idle()
  hidden("an answer")
  vim.o.columns = 140
  vim.cmd("doautocmd VimResized")
  s:use({ provider = "fake", model = "other" })
  hidden("other settings")
  -- Shown again it has all of that, and hiding it changes none of it.
  keys(" sh")
  T.eq({ "change_review", true, "  return b + a", 3 }, { s.state, s.proposal.user_edited, api.nvim_buf_get_lines(s.live.buf, 3, 4, false)[1], #calls })
  T.ok(H.log():find("Because.", 1, true) and table.concat(panel.plan_lines(), "\n"):find("▶ 1. Fix add", 1, true))
  T.ok(panel.at_tail(), "at what is new")
  keys(" sh")
  T.eq({ "change_review", true, "  return b + a", 3 }, { s.state, s.proposal.user_edited, api.nvim_buf_get_lines(s.live.buf, 3, 4, false)[1], #calls })
  hidden("again")
  s:cancel(true)
  s:stop()
  hidden("the end")
end)

T.test("hide: Chat comes back where it was read, or at its end when something is new", function()
  files()
  vim.g.mapleader = " "
  vim.cmd.edit("calc.lua")
  local code_win = api.nvim_get_current_win()
  H.script({ plan = { H.plan } }, ON)
  sherpa.start("fix calc")
  local s = H.idle()
  for i = 1, 80 do
    s:log("agent", "message " .. i)
  end
  api.nvim_set_current_win(panel.log_win)
  vim.cmd("normal! 40Gzt")
  panel.settle(panel.log_win, true)
  api.nvim_set_current_win(code_win)
  local function view()
    local v = api.nvim_win_call(panel.log_win, vim.fn.winsaveview)
    return { v.lnum, v.topline, v.skipcol }
  end
  local before = view()
  T.eq(40, before[1])
  keys(" sh")
  s:refresh()
  keys(" sh")
  T.eq(before, view())
  T.eq(false, panel.at_tail())
  keys(" sh")
  s:log("agent", "news")
  keys(" sh")
  T.ok(panel.at_tail())
end)

T.test("hide: in another tab the key shows the sidebar there", function()
  files()
  vim.g.mapleader = " "
  vim.cmd.edit("calc.lua")
  H.script({ plan = { H.plan } }, ON)
  sherpa.start("fix calc")
  H.idle()
  vim.cmd("tabnew other.txt")
  keys(" sh")
  T.eq({ 2, "other.txt", true }, { vim.fn.tabpagenr(), vim.fn.expand("%:t"), panel.is_open() })
  intact("in this tab")
  vim.cmd("tabprevious")
  T.eq(1, #api.nvim_tabpage_list_wins(0), "and only there")
end)

T.test("hide: the key is only there in a session, and one that the user has stays theirs", function()
  files()
  vim.g.mapleader = " "
  local function key()
    return vim.fn.maparg("<leader>sh", "n", false, true)
  end
  H.script({ plan = { H.plan } }, ON)
  T.eq({}, key())
  sherpa.start()
  T.eq("<Cmd>Sherpa panel<CR>", key().rhs)
  H.session():stop()
  T.eq({}, key())
  local ran = 0
  vim.keymap.set("n", "<leader>sh", function()
    ran = ran + 1
  end, { desc = "Search Help" })
  sherpa.start()
  vim.cmd.stopinsert()
  T.eq({ "Search Help", ":Sherpa panel" }, { key().desc, require("sherpa.keys").label("panel") })
  api.nvim_set_current_win(panel.plan_win)
  keys(" sh")
  T.eq({ 1, true }, { ran, panel.is_open() })
  T.ok(vim.tbl_contains(require("sherpa.keys").conflicts(), "n <leader>sh"))
  vim.cmd("Sherpa panel")
  hidden("with the command")
  vim.cmd("Sherpa panel")
  intact("with the command")
  H.session():stop()
  T.eq("Search Help", key().desc)
  vim.keymap.del("n", "<leader>sh")
end)
