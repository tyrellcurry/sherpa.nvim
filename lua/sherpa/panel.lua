--- Sherpa sidebar: the scrollable Comms log, and at the very bottom Status with the
--- planned tasks and the commands that apply. Status is as high as its content and the
--- log gets the rest. By default it is a full height split on the right, so the code
--- keeps the left side. It is opened and updated without taking focus, and it is made of
--- ordinary windows: move into it, scroll it and resize it like any other.
local config = require("sherpa.config")
local markup = require("sherpa.markup")
local nav = require("sherpa.nav")
local wrap = require("sherpa.wrap")

local M = {}

M.ns = vim.api.nvim_create_namespace("sherpa_panel")
M.loading_ns = vim.api.nvim_create_namespace("sherpa_loading")
M.meta = {} -- log line number -> { file = ... }
M.drawn = {} -- log line number -> how the line is painted, see paint_line
M.unseen = false

local ICON = { done = "✓", active = "▶", pending = "○" }
local LOG_HL = {
  user = "SherpaAgent",
  agent = "SherpaAgent",
  warn = "WarningMsg",
  error = "ErrorMsg",
  step = "SherpaStep",
}
-- Speakers get their name on its own line with the text indented under it, so long
-- replies wrap in a clean column. The other kinds are single marked lines.
local LOG_LABEL = { user = { "You", "SherpaUser" }, agent = { "Agent", "SherpaAgentName" } }
local LOG_PREFIX = { user = "  ", agent = "  ", warn = "! ", error = "x " }
-- What the user typed and error output are shown as they are, without markup.
local VERBATIM = { user = true, warn = true, error = true }
-- These start a new block: they get a blank line above them.
local SPACED = { user = true, agent = true, warn = true, error = true, step = true }
local RULE = string.rep("─", 400)
-- Every section has a one column left edge. It is only drawn while focused.
local EDGE = 1
local AUGROUP = "SherpaPanel"
local FRAME_MS = 300 -- one frame of the loading indicator

local function valid_buf(b)
  return b and vim.api.nvim_buf_is_valid(b)
end

local function valid_win(w)
  return w and vim.api.nvim_win_is_valid(w)
end

local function is_bottom()
  return config.options.panel.position == "bottom"
end

local function make_buf(name)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.b[buf].sherpa = true
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "sherpa"
  vim.bo[buf].modifiable = false
  vim.bo[buf].formatlistpat = [[^\s*\(·\|✓\|!\|x\|\d\+\.\)\s\+]]
  pcall(vim.api.nvim_buf_set_name, buf, name)
  vim.keymap.set("n", "q", function()
    M.leave()
  end, { buffer = buf, nowait = true, desc = "Agent: back to the code" })
  return buf
end

local function ensure_bufs()
  if not valid_buf(M.plan_buf) then
    M.plan_buf = make_buf("sherpa://plan")
  end
  if not valid_buf(M.log_buf) then
    M.log_buf = make_buf("sherpa://activity")
    M.meta, M.drawn = {}, {}
    vim.keymap.set("n", "<CR>", function()
      local m = M.meta[vim.api.nvim_win_get_cursor(0)[1]]
      if m and m.file and vim.uv.fs_stat(m.file) then
        nav.open_file(m.file, m.line)
      end
    end, { buffer = M.log_buf, nowait = true, desc = "Agent: explore the file on this line" })
  end
end

--- Set window options with :setlocal, so a file opened from the sidebar gets the
--- user's own values back.
local function setlocal(win)
  return setmetatable({}, {
    __newindex = function(_, name, value)
      vim.api.nvim_set_option_value(name, value, { win = win, scope = "local" })
    end,
  })
end

local function style(win, wrapped)
  local wo = setlocal(win)
  wo.number = false
  wo.relativenumber = false
  wo.signcolumn = "no"
  wo.foldcolumn = "0"
  wo.cursorline = false
  wo.list = false
  wo.spell = false
  wo.wrap = wrapped
  -- The log breaks its own lines, see paint_line.
  wo.linebreak = win ~= M.log_win
  -- Long lines wrap under their own text, without a wrap marker.
  wo.breakindent = win ~= M.log_win
  wo.breakindentopt = "list:-1" -- marked lines wrap under their text, see formatlistpat
  wo.showbreak = "NONE"
  wo.scrolloff = 0
  wo.sidescrolloff = 0
end

-- Section borders --------------------------------------------------------------
-- A border is the title rule, the left edge and, with a global statusline, the
-- separator under the section. All of it lives in window options of the sidebar
-- windows and only refers to groups the colorscheme defines.

local function hl_def(name)
  return vim.api.nvim_get_hl(0, { name = name, link = false, create = false })
end

local function fg_of(def)
  if vim.o.termguicolors or vim.fn.has("gui_running") == 1 then
    return def.fg
  end
  return def.ctermfg
end

--- The groups for a resting and a focused border. The focused one is the first accent
--- of the colorscheme that can be told apart from its separators and its plain text.
--- Defining SherpaBorder or SherpaBorderFocus overrides the choice.
function M.border_groups()
  local rest = next(hl_def("SherpaBorder")) and "SherpaBorder" or "WinSeparator"
  if next(hl_def("SherpaBorderFocus")) then
    return rest, "SherpaBorderFocus"
  end
  local taken = { [fg_of(hl_def(rest)) or -1] = true, [fg_of(hl_def("Normal")) or -1] = true }
  for _, name in ipairs({ "Title", "Special", "Function", "DiagnosticInfo", "Identifier", "Statement" }) do
    local def = hl_def(name)
    local fg = fg_of(def)
    if fg and not taken[fg] and not (def.bg or def.reverse or def.underline) then
      return rest, name
    end
  end
  return rest, "Title"
end

--- A rule and an edge glyph. Fill characters have to be one cell wide.
local function glyphs(focused)
  if vim.fn.strdisplaywidth("━") ~= 1 then
    return focused and "=" or "-", focused and "|" or " "
  end
  return focused and "━" or "─", focused and "┃" or " "
end

local function trunc(text, width)
  if vim.fn.strdisplaywidth(text) <= width then
    return text
  end
  return vim.fn.strcharpart(text, 0, math.max(1, width - 1)) .. "…"
end

--- Draw the title and the border of every window that shows a section.
function M.paint()
  local rest, accent = M.border_groups()
  local cur = vim.api.nvim_get_current_win()
  for _, buf in ipairs({ M.log_buf, M.plan_buf }) do
    for _, win in ipairs(valid_buf(buf) and vim.fn.win_findbuf(buf) or {}) do
      local focused = win == cur
      local group = focused and accent or rest
      local rule, edge = glyphs(focused)
      local title, note, note_hl = "Comms", M.unseen and "↓ new below (G)" or "", "SherpaWaiting"
      if buf == M.plan_buf then
        title = "Status"
        if M.last then
          note, note_hl = M.status(M.last)
        end
      end
      if note ~= "" then
        -- The rule, the title and the spaces around both take the rest of the row.
        note = trunc(note, math.max(1, vim.api.nvim_win_get_width(win) - #title - 5)):gsub("%%", "%%%%")
        note = "%#" .. note_hl .. "# " .. note .. " "
      end
      local wo = setlocal(win)
      wo.fillchars = string.format("eob:%s,wbr:%s", edge, rule)
      wo.statuscolumn = "%#" .. group .. "#" .. edge
      wo.winhighlight =
        string.format("EndOfBuffer:%s,WinSeparator:%s,WinBar:Normal,WinBarNC:NormalNC", group, group)
      wo.winbar = string.format("%%#%s#%s%%#SherpaTitle# %s %s%%#%s#%%=", group, rule, title, note, group)
    end
  end
end

--- Remember where the log is scrolled to. A resize squeezes the window before the
--- heights are put back, so the place to return to has to be known from before.
local function remember()
  if valid_win(M.log_win) then
    M.view = vim.api.nvim_win_call(M.log_win, vim.fn.winsaveview)
  end
end

local function restore()
  if M.view and valid_win(M.log_win) then
    vim.api.nvim_win_call(M.log_win, function()
      vim.fn.winrestview(M.view)
    end)
  end
end

function M.is_open()
  return (valid_win(M.log_win) and valid_win(M.plan_win)) or false
end

local function sidebar_width()
  local want = M.width or config.options.panel.width
  return math.max(24, math.min(want, math.floor(vim.o.columns * 0.5)))
end

--- Keep the width the user chose. Without code next to it the sidebar is as wide as
--- the screen, which nobody chose.
local function remember_width()
  if valid_win(M.log_win) and not is_bottom() then
    local width = vim.api.nvim_win_get_width(M.log_win)
    M.width = width < vim.o.columns and width or M.width
  end
end

function M.open()
  ensure_bufs()
  if M.is_open() then
    return
  end
  M.close()
  local p = config.options.panel
  if is_bottom() then
    M.log_win = vim.api.nvim_open_win(M.log_buf, false, { split = "below", win = -1, height = p.height })
    M.plan_win = vim.api.nvim_open_win(M.plan_buf, false, { split = "left", win = M.log_win, width = p.plan_width })
    setlocal(M.plan_win).winfixwidth = true
    setlocal(M.log_win).winfixheight = true
  else
    M.log_win = vim.api.nvim_open_win(M.log_buf, false, { split = "right", win = -1, width = sidebar_width() })
    M.plan_win = vim.api.nvim_open_win(M.plan_buf, false, { split = "below", win = M.log_win, height = 2 })
    -- Fixed so other splits do not squeeze it. Resize it like any window.
    setlocal(M.log_win).winfixwidth = true
    setlocal(M.plan_win).winfixwidth = true
  end
  setlocal(M.plan_win).winfixheight = true
  style(M.log_win, true)
  style(M.plan_win, is_bottom())
  M.layout()
  M.paint()

  local group = vim.api.nvim_create_augroup(AUGROUP, { clear = true })
  vim.api.nvim_create_autocmd("WinEnter", { group = group, callback = M.paint })
  -- Where the user works when not in the sidebar, for the way back.
  vim.api.nvim_create_autocmd("WinLeave", {
    group = group,
    callback = function()
      local win = vim.api.nvim_get_current_win()
      if nav.is_code_win(win) then
        M.prev_win = win
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinResized", {
    group = group,
    callback = function()
      if M.is_open() and not M.rendering then
        remember_width()
        local follow = M.at_tail()
        M.layout()
        if M.last then
          M.render(M.last)
        end
        if follow then
          M.to_tail()
        else
          restore()
        end
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinScrolled", {
    group = group,
    callback = function()
      -- Only a scroll by the reader counts, not the shift a resize causes.
      local e = M.log_win and vim.v.event[tostring(M.log_win)]
      if e and e.height == 0 and e.width == 0 and not M.rendering then
        remember()
      end
    end,
  })
  -- Reaching the end of the log again turns live following back on.
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = group,
    buffer = M.log_buf,
    callback = function()
      remember()
      if M.unseen and M.at_tail() then
        M.unseen = false
        M.paint()
      end
    end,
  })
  if M.last then
    M.render(M.last)
  end
  M.to_tail()
end

--- The window to go back to from the sidebar.
local function code_win()
  if valid_win(M.prev_win) and nav.is_code_win(M.prev_win) then
    return M.prev_win
  end
  return nav.editor_win()
end

local function close_wins(wins)
  if #wins == 0 then
    return
  end
  -- Neovim refuses to close its last window, so there has to be one for the code.
  if not vim.iter(vim.api.nvim_tabpage_list_wins(0)):any(nav.is_code_win) then
    nav.editor_win()
  end
  if vim.tbl_contains(wins, vim.api.nvim_get_current_win()) then
    vim.api.nvim_set_current_win(code_win())
  end
  for _, w in ipairs(wins) do
    if valid_win(w) then
      pcall(vim.api.nvim_win_close, w, true)
    end
  end
end

--- Hide the sidebar. The session goes on.
function M.close()
  remember_width()
  pcall(vim.api.nvim_del_augroup_by_name, AUGROUP)
  -- A sidebar window the user opened a file in is theirs now.
  close_wins(vim.tbl_filter(function(w)
    return valid_win(w) and nav.is_sherpa_buf(vim.api.nvim_win_get_buf(w))
  end, { M.plan_win or -1, M.log_win or -1 }))
  M.plan_win, M.log_win, M.view = nil, nil, nil
end

--- The session ended: close every Sherpa window in every tab (the sidebar, copies of
--- it, open prompts, the edit badge) and leave the cursor in the code.
function M.shutdown()
  M.stop_timer()
  M.close()
  local wins = vim.tbl_filter(function(w)
    return nav.is_sherpa_buf(vim.api.nvim_win_get_buf(w))
  end, vim.api.nvim_list_wins())
  if vim.tbl_contains(wins, vim.api.nvim_get_current_win()) then
    vim.cmd.stopinsert() -- a prompt was open
  end
  close_wins(wins)
  M.prev_win = nil
end

function M.toggle()
  if M.is_open() then
    M.close()
  else
    M.open()
  end
end

--- Move into the Comms log, or back to the code when already there.
function M.focus()
  if M.is_open() and vim.api.nvim_get_current_win() == M.log_win then
    return M.leave()
  end
  M.open()
  vim.api.nvim_set_current_win(M.log_win)
end

--- Return from the sidebar to the window the user came from.
function M.leave()
  if not nav.is_sherpa_buf(vim.api.nvim_get_current_buf()) then
    return
  end
  vim.api.nvim_set_current_win(code_win())
end

--- Forget the previous session's log.
function M.reset()
  M.stop_timer()
  for _, b in ipairs({ M.plan_buf, M.log_buf }) do
    if valid_buf(b) then
      vim.bo[b].modifiable = true
      vim.api.nvim_buf_set_lines(b, 0, -1, false, {})
      vim.api.nvim_buf_clear_namespace(b, M.ns, 0, -1)
      vim.bo[b].modifiable = false
    end
  end
  M.meta, M.drawn = {}, {}
  M.unseen = false
  M.last = nil
  M.paint()
end

--- True while the log window sits on the last line, which is what follows new output.
function M.at_tail()
  if not valid_win(M.log_win) then
    return true
  end
  return vim.api.nvim_win_get_cursor(M.log_win)[1] >= vim.api.nvim_buf_line_count(M.log_buf)
end

--- Go to the end of the log, with the loading indicator in view. Neovim does not scroll
--- to virtual lines below the last line by itself.
function M.to_tail()
  if valid_win(M.log_win) and vim.api.nvim_win_get_buf(M.log_win) == M.log_buf then
    local last = vim.api.nvim_buf_line_count(M.log_buf)
    local room = vim.fn.getwininfo(M.log_win)[1].height - (M.loading or 0)
    local top = last + 1
    repeat
      top = top - 1
      room = room - vim.api.nvim_win_text_height(M.log_win, { start_row = top - 1, end_row = top - 1 }).all
    until top == 1 or room < 0
    if room < 0 and top < last then
      top = top + 1
    end
    vim.api.nvim_win_call(M.log_win, function()
      vim.fn.winrestview({ lnum = last, col = 0, topline = top })
    end)
    remember()
  end
  if M.unseen then
    M.unseen = false
    M.paint()
  end
end

--- Draw one log line: its colors, and the blanks that wrap it to the window. The text is
--- never split, so it can be yanked and searched as it was written.
local function paint_line(lnum)
  local d = M.drawn[lnum]
  if not d then
    return
  end
  local buf, row = M.log_buf, lnum - 1
  local function mark(col, opts)
    vim.api.nvim_buf_set_extmark(buf, M.ns, row, col, opts)
  end
  if d.rule then
    -- A thin rule under the header, as wide as the window whatever its size.
    return mark(0, { virt_text = { { RULE, "SherpaDivider" } }, virt_text_pos = "overlay" })
  end
  local line = vim.api.nvim_buf_get_lines(buf, row, lnum, false)[1]
  if #d.code == 0 then
    mark(0, { line_hl_group = d.hl })
  else
    -- A line highlight that sets a text color would win over the code spans.
    mark(0, { end_col = #line, hl_group = d.hl, priority = 100 })
  end
  local indent = math.min(d.indent, math.floor(M.text_width / 3))
  local rows = wrap.rows(line, M.text_width, indent, vim.bo[buf].tabstop)
  for i, r in ipairs(rows) do
    local blank = r[3] + indent
    if i < #rows and blank > 0 then
      mark(r[2], { virt_text = { { string.rep(" ", blank) } }, virt_text_pos = "inline" })
    end
    for _, c in ipairs(d.code) do
      -- Only the text itself is filled, not the space around it.
      local from, to = math.max(c[1], r[1]), math.min(c[2], r[2])
      local text = line:sub(from + 1, to)
      from = from + #text:match("^%s*")
      to = to - #text:match("%s*$")
      if from < to then
        mark(from, { end_col = to, hl_group = d.block and "SherpaCodeBlock" or "SherpaCode", priority = 200 })
      end
    end
  end
end

--- Wrap the whole log again when the width of its window changed.
function M.layout()
  local width = (valid_win(M.log_win) and vim.api.nvim_win_get_width(M.log_win) or sidebar_width()) - EDGE
  if width == M.text_width then
    return
  end
  M.text_width = width
  vim.api.nvim_buf_clear_namespace(M.log_buf, M.ns, 0, -1)
  for lnum = 1, vim.api.nvim_buf_line_count(M.log_buf) do
    paint_line(lnum)
  end
end

--- Append an entry to the Comms log. The view only moves when it was already at
--- the end: a reader who scrolled back keeps their place.
function M.log(kind, text, meta)
  ensure_bufs()
  M.layout()
  local buf = M.log_buf
  local prefix = LOG_PREFIX[kind] or ""
  local pad = string.rep(" ", vim.fn.strdisplaywidth(prefix))
  local shown = VERBATIM[kind] and vim.tbl_map(function(l)
    return { l }
  end, vim.split(text, "\n", { plain = true })) or markup.lines(text)
  local count = vim.api.nvim_buf_line_count(buf)
  local last = vim.api.nvim_buf_get_lines(buf, count - 1, count, false)[1]
  local empty = count == 1 and last == ""
  local start = empty and 0 or count
  local follow = M.at_tail()

  local lines = {}
  local function add(line, drawn, about)
    lines[#lines + 1] = line
    M.drawn[start + #lines] = drawn
    M.meta[start + #lines] = about
  end
  if SPACED[kind] and not empty and last ~= "" then
    add("")
  end
  local label = LOG_LABEL[kind]
  if label then
    add(label[1], { hl = label[2], code = {}, indent = 0 })
  end
  for i, l in ipairs(shown) do
    local lead = l[1] == "" and "" or (i == 1 and prefix or pad)
    local code = l.block and { { #lead, #lead + #l[1] } } or vim.tbl_map(function(s)
      return { #lead + s[1], #lead + s[2] }
    end, l.spans or {})
    -- Wrapped rows go under the text, past the indentation and the mark of a list item.
    local hang = l[1]:match("^%s*%d+[.)]%s+") or l[1]:match("^%s*[-*]%s+") or l[1]:match("^%s*•%s+") or l[1]:match("^%s*")
    local indent = #pad + vim.fn.strdisplaywidth(hang)
    add(lead .. l[1], { hl = LOG_HL[kind], block = l.block, code = code, indent = indent }, meta)
  end
  if kind == "step" then
    add("", { rule = true })
  end
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, start, -1, false, lines)
  vim.bo[buf].modifiable = false
  for lnum = start + 1, start + #lines do
    paint_line(lnum)
  end
  if M.loading then
    M.show_loading()
  end
  if follow then
    M.to_tail()
  elseif not M.unseen then
    M.unseen = true
    M.paint()
  end
end

-- Loading indicator --------------------------------------------------------------

--- Three dots under the last message while the agent works. They are virtual lines:
--- never part of the log text, and one mark that moves along with the end of the log.
function M.show_loading()
  if not valid_buf(M.log_buf) then
    return
  end
  local on, off = "•", "·"
  if vim.fn.strdisplaywidth(on .. off) ~= 2 then
    on, off = "o", "."
  end
  local dots = { { "  " } }
  for i = 1, 3 do
    local lit = i == (M.frame or 0) % 3 + 1
    dots[#dots + 1] = { (lit and on or off) .. " ", lit and "SherpaBusy" or "SherpaHint" }
  end
  local short = valid_win(M.log_win) and vim.api.nvim_win_get_height(M.log_win) < 6
  local rows = short and { dots } or { { { "" } }, dots }
  M.loading = #rows
  vim.api.nvim_buf_set_extmark(M.log_buf, M.loading_ns, vim.api.nvim_buf_line_count(M.log_buf) - 1, 0, { id = 1, virt_lines = rows })
end

function M.hide_loading()
  if not M.loading then
    return
  end
  local follow = M.at_tail()
  M.loading = nil
  if valid_buf(M.log_buf) then
    vim.api.nvim_buf_clear_namespace(M.log_buf, M.loading_ns, 0, -1)
    if follow then
      M.to_tail()
    end
  end
end

function M.log_lines()
  ensure_bufs()
  return vim.api.nvim_buf_get_lines(M.log_buf, 0, -1, false)
end

function M.plan_lines()
  ensure_bufs()
  return vim.api.nvim_buf_get_lines(M.plan_buf, 0, -1, false)
end

-- Status, planned tasks and commands --------------------------------------------

local STATE_TEXT = {
  working = "working",
  plan_review = "waiting for you: review the plan",
  change_review = "waiting for you: review the change",
  decision = "waiting for you: decision needed",
  held = "paused: continue or replan",
  done = "done",
  stopped = "stopped",
}

local BUSY_TEXT = {
  plan = "planning",
  replan = "replanning",
  step = "preparing the next change",
  revise = "revising the change",
  ask = "answering your question",
  review = "reviewing your edit",
  final = "doing the final review",
}

local function hints(s)
  local pre = config.options.mappings and config.options.mappings.prefix or nil
  local function k(key, cmd, label)
    if pre then
      return pre .. key .. " " .. label
    end
    return ":Sherpa " .. cmd .. (label == cmd and "" or (" (" .. label .. ")"))
  end
  if s.state == "stopped" then
    return {}
  end
  local out = {}
  if s.editing then
    out = { k("e", "edit", "finish and review"), k("d", "discard", "discard") }
  elseif s.busy then
    out = { k("c", "cancel", "cancel the agent") }
  elseif s.state == "plan_review" then
    out = { k("a", "accept", "accept plan"), k("r", "revise", "revise"), k("q", "ask", "ask") }
  elseif s.state == "change_review" then
    out = {
      k("a", "accept", "accept"),
      k("q", "ask", "ask"),
      k("r", "revise", "revise"),
      k("e", "edit", "edit"),
      k("d", "discard", "discard"),
    }
  elseif s.state == "decision" then
    out = { k("a", "accept", "choose an option") }
  elseif s.state == "held" then
    out = { k("a", "accept", s.findings and "fix the issues" or "continue") }
  end
  out[#out + 1] = k("x", "exit", "exit")
  return out
end

function M.busy_text(kind)
  return BUSY_TEXT[kind] or kind
end

--- Completed and total plan steps. Only an accepted, completed step counts.
function M.progress(s)
  local done, total = 0, 0
  if s.plan then
    total = #s.plan.steps
    for _, st in ipairs(s.plan.steps) do
      if st.status == "done" then
        done = done + 1
      end
    end
  end
  return done, total
end

--- The step the session is on, and the total. That is the active step, or else the
--- first one that is not done.
function M.current_step(s)
  local _, total = M.progress(s)
  local steps = s.plan and s.plan.steps or {}
  for i, st in ipairs(steps) do
    if st.status == "active" then
      return i, total
    end
  end
  for i, st in ipairs(steps) do
    if st.status ~= "done" then
      return i, total
    end
  end
  return total, total
end

--- The live state, shown next to the Status title.
--- @return string text, string highlight
function M.status(s)
  if s.editing then
    return "✎ EDIT MODE: editing the proposal in place", "SherpaEditHint"
  elseif s.busy then
    local secs = math.floor((vim.uv.now() - s.busy.started) / 1000)
    return string.format("● %s (%ds)", M.busy_text(s.busy.kind), secs), "SherpaBusy"
  end
  local text = s.state == "held" and s.findings and "paused: the final review found issues" or STATE_TEXT[s.state]
  return "■ " .. (text or s.state), s.state == "done" and "SherpaOk" or "SherpaWaiting"
end

--- True while a proposed plan waits for the user to accept it, also during a question
--- about it. A plan that is being revised is not up for acceptance.
local function awaiting(s)
  return s.state == "plan_review" and s.plan ~= nil and not s.plan.accepted
end

-- The sections under the title are lists of { text, highlight }.

--- What the title has no room for, most important first.
local function detail_lines(s)
  local out = {}
  if s.proposal and s.proposal.stale then
    out[#out + 1] = { " ! stale: " .. s.proposal.rel, "WarningMsg" }
  end
  if s.notice then
    out[#out + 1] = { " ! " .. s.notice, "WarningMsg" }
  end
  if s.editing then
    out[#out + 1] = { " Nothing is saved or applied yet", "SherpaHint" }
  end
  if s.plan and (s.plan.accepted or s.state == "done") then
    local cur, total = M.current_step(s)
    local text = string.format(" Step %d of %d", cur, total)
    if s.state == "done" then
      text = total == 1 and " The 1 step is done" or string.format(" All %d steps done", total)
    end
    out[#out + 1] = { text }
  end
  if not s.follow then
    out[#out + 1] = { " Follow: off (explore)", "SherpaHint" }
  end
  return out
end

--- Task 0, wrapped under its own text so that a narrow sidebar still says all of it.
local function acceptance_lines(width)
  local out, line = {}, " ○ 0."
  for word in ("Plan, waiting for your approval"):gmatch("%S+") do
    if vim.fn.strdisplaywidth(line .. " " .. word) > width then
      out[#out + 1] = { line, "SherpaWaiting" }
      line = "     "
    end
    line = line .. " " .. word
  end
  out[#out + 1] = { line, "SherpaWaiting" }
  return out
end

--- The planned tasks in at most `rows` rows. A list that is too long shows the tasks
--- around the current one.
local function task_lines(s, width, rows)
  local steps = s.plan and s.plan.steps or {}
  if #steps == 0 then
    return {}
  end
  local out = { { " Planned Tasks", "SherpaTitle" } }
  if awaiting(s) then
    vim.list_extend(out, acceptance_lines(width))
  end
  local total, room = #steps, rows - #out
  local from, to = 1, total
  if total > room then
    local at = M.current_step(s)
    -- Two of the rows say how many tasks are left out, or one at either end.
    local n = math.max(1, room - 2)
    from = math.max(1, math.min(at - (n > 1 and 1 or 0), total - n + 1))
    to = from + n - 1
    if room >= 3 and from == 1 then
      to = to + 1
    elseif room >= 3 and to == total then
      from = from - 1
    end
  end
  local markers = room >= 3
  if from > 1 and markers then
    out[#out + 1] = { string.format("   … %d earlier", from - 1), "SherpaHint" }
  end
  for i = from, to do
    local st = steps[i]
    out[#out + 1] = {
      string.format(" %s %d. %s", ICON[st.status] or "○", i, st.title),
      st.status == "done" and "SherpaOk" or (st.status == "active" and "SherpaBusy" or nil),
    }
  end
  if to < total and markers then
    out[#out + 1] = { string.format("   … %d more", total - to), "SherpaHint" }
  end
  return out
end

local function decision_lines(s)
  local out = {}
  for _, d in ipairs(s.decisions) do
    out[1] = out[1] or { " Decisions", "SherpaTitle" }
    out[#out + 1] = { " • " .. d.question:gsub("\n", " ") }
    out[#out + 1] = { "   → " .. d.answer:gsub("\n", " "), "SherpaOk" }
  end
  return out
end

--- The commands that apply. They flow to the width, so a narrow sidebar gets more,
--- shorter lines.
local function command_lines(s, width)
  local hs = hints(s)
  if #hs == 0 then
    return {}
  end
  local out = { { " Sherpa Commands", "SherpaTitle" } }
  local line = ""
  for _, h in ipairs(hs) do
    if line ~= "" and vim.fn.strdisplaywidth(line .. "  " .. h) > math.max(4, width - 2) then
      out[#out + 1] = { " " .. line, "SherpaHint" }
      line = h
    else
      line = line == "" and h or (line .. "  " .. h)
    end
  end
  out[#out + 1] = { " " .. line, "SherpaHint" }
  return out
end

--- Lay out the lower window in `rows` content rows, or at its natural size without
--- them. When rows are short the task list shrinks to the current task first, then
--- the blank rows go, then the details. A plan that waits for acceptance is always
--- listed whole, because it is what the user has to read. If it does not fit it goes
--- last, so that it scrolls and the commands stay in view.
local function build(s, width, bottom, rows)
  local details = detail_lines(s)
  local commands = command_lines(s, width)
  local decisions = bottom and decision_lines(s) or {}
  local function join(tasks, spaced, tasks_last)
    local out = {}
    local parts = tasks_last and { details, commands, tasks } or { details, tasks, decisions, commands }
    for i, part in ipairs(parts) do
      if #part > 0 then
        if spaced and i > 1 then
          out[#out + 1] = { "" }
        end
        vim.list_extend(out, part)
      end
    end
    return out
  end

  local all = task_lines(s, width, math.huge)
  local out = join(all, true)
  if rows and #out > rows then
    if awaiting(s) then
      out = join(all, false)
      if #out > rows then
        all[1] = { string.format(" Planned Tasks  (%d, scroll to see all)", #s.plan.steps), "SherpaTitle" }
        out = join(all, false, true)
      end
    else
      out = join(task_lines(s, width, math.max(2, rows - (#out - #all))), true)
      if #out > rows then
        local current = task_lines(s, width, 2)
        out = join(current, false)
        while #out > rows and #details > 0 do
          details[#details] = nil
          out = join(current, false)
        end
      end
    end
  end
  for _, l in ipairs(out) do
    l[1] = bottom and l[1] or trunc(l[1], width)
  end
  return out
end

--- Split the sidebar rows: Status is as high as its content, the Comms log gets the
--- rest. The log keeps at least half, or a third while a long plan is up for acceptance.
--- On a terminal too short for that Status keeps its essentials and the log a few rows.
local function heights(s, width, room)
  local natural = #build(s, width, false) + 1 -- and the title
  local most = room - math.floor(room / (awaiting(s) and 3 or 2))
  local need = #command_lines(s, width) + #task_lines(s, width, 2) + 1
  return math.max(2, math.min(natural, math.max(most, math.min(need, room - 3))))
end

function M.render(s)
  ensure_bufs()
  M.last = s
  local bottom = is_bottom()
  local open = M.is_open()
  local stacked = open and not bottom
  local width = valid_win(M.plan_win) and vim.api.nvim_win_get_width(M.plan_win)
    or (bottom and config.options.panel.plan_width or sidebar_width())
  width = width - EDGE
  local want
  if stacked then
    want = heights(s, width, vim.api.nvim_win_get_height(M.plan_win) + vim.api.nvim_win_get_height(M.log_win))
  end
  local lines = build(s, width, bottom, want and want - 1)

  local buf = M.plan_buf
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.tbl_map(function(l)
    return l[1]
  end, lines))
  vim.bo[buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(buf, M.ns, 0, -1)
  for i, l in ipairs(lines) do
    if l[2] then
      vim.api.nvim_buf_set_extmark(buf, M.ns, i - 1, 0, { line_hl_group = l[2] })
    end
  end
  M.paint()

  if stacked and vim.api.nvim_win_get_height(M.plan_win) ~= want then
    M.rendering = true
    -- The log changes height with it: a reader who scrolled back keeps their place.
    local follow = M.at_tail()
    local view = vim.api.nvim_win_call(M.log_win, vim.fn.winsaveview)
    pcall(vim.api.nvim_win_set_height, M.plan_win, want)
    if follow then
      M.to_tail()
    else
      vim.api.nvim_win_call(M.log_win, function()
        vim.fn.winrestview(view)
      end)
    end
    M.rendering = false
  end
  if stacked then
    if vim.api.nvim_get_current_win() ~= M.plan_win then
      pcall(vim.api.nvim_win_set_cursor, M.plan_win, { 1, 0 })
    elseif #lines < want then
      -- It all fits: do not stay scrolled from when it did not.
      vim.api.nvim_win_call(M.plan_win, function()
        vim.fn.winrestview({ topline = 1 })
      end)
    end
  end

  if s.busy then
    M.start_timer(s)
  else
    M.stop_timer()
  end
end

--- Animate the loading indicator and count the seconds in the title. The timer ends
--- itself when the turn is over, whatever ended it.
function M.start_timer(s)
  if M.timer then
    return
  end
  local follow = M.at_tail()
  M.frame = 0
  M.show_loading()
  if follow then
    M.to_tail()
  end
  local timer = vim.uv.new_timer()
  local ticks = 0
  M.timer = timer
  timer:start(FRAME_MS, FRAME_MS, function()
    vim.schedule(function()
      if M.timer ~= timer then
        return
      elseif not s.busy then
        return M.stop_timer()
      end
      M.frame = M.frame + 1
      M.show_loading()
      local secs = math.floor((vim.uv.now() - s.busy.started) / 1000)
      if secs ~= ticks then
        ticks = secs
        M.render(s)
      end
    end)
  end)
end

function M.stop_timer()
  if M.timer then
    M.timer:stop()
    M.timer:close()
    M.timer = nil
  end
  M.hide_loading()
end

return M
