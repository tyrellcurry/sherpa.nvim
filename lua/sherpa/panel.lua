--- Sherpa sidebar: the scrollable Chat log, below it the Message box, and at the bottom the
--- Overview in a fixed 40 percent of the height with the planned tasks and, pinned to its end,
--- the commands that apply and the live Status. By default it is a full height split on the
--- right, so the code keeps the left side. It is opened and updated without taking focus, and
--- it is made of ordinary windows: move into it, scroll it and resize it like any other. Only
--- what never scrolls is a float, on top of the window it belongs to: the blank row under
--- each title, the border of the Message box, and the last rows of the Overview.
local activity = require("sherpa.activity")
local config = require("sherpa.config")
local keys = require("sherpa.keys")
local markup = require("sherpa.markup")
local motion = require("sherpa.motion")
local nav = require("sherpa.nav")
local proposal = require("sherpa.proposal")
local settings = require("sherpa.settings")
local util = require("sherpa.util")
local wrap = require("sherpa.wrap")

local M = {}

M.ns = vim.api.nvim_create_namespace("sherpa_panel")
M.loading_ns = vim.api.nvim_create_namespace("sherpa_loading")
M.rule_ns = vim.api.nvim_create_namespace("sherpa_rule")
M.foot = 0 -- how many rows are pinned to the bottom of the Overview
M.pins = {} -- windows with what never scrolls: foot, plan_gap, log_gap, box_left, box_right, box_foot
M.box_bufs = {} -- the buffers with the border of the Message box
M.message = nil -- the Message box of the session, see M.use_message
M.tops = {} -- window -> the topline and skipcol it was last settled at
M.pushed = {} -- window -> where a scroll moved its cursor to
M.tall = false -- whether the blank row of Chat makes room for the text, see M.settle
M.meta = {} -- log line number -> { file = ... }
M.drawn = {} -- log line number -> how the line is painted, see paint_line
M.unseen = false
M.owed = false -- whether something new waits to be shown, see M.show_latest
M.place = nil -- where Chat and the Overview were read when the sidebar was hidden, see keep_place
M.strays = {} -- windows that were split off from a section -> the width the user chose before
M.last_width, M.last_height = nil, nil -- see M.remember_size
M.held_width = nil -- what the width was before another window opened or closed, see hold_width
M.moving = false -- while they are moved to the code, see M.put_back

local ICON = { done = "✓", active = "▶", pending = "○" }
local LOG_HL = {
  user = "SherpaAgent",
  agent = "SherpaAgent",
  warn = "WarningMsg",
  error = "ErrorMsg",
  step = "SherpaStep",
}
-- Speakers get their name on its own line with the text indented under it, so long
-- replies wrap in a clean column. The other kinds are single marked lines. The indentation
-- is only drawn: it is not in the text, so it cannot be selected or yanked.
local LOG_LABEL = { user = { "You", "SherpaUser" }, agent = { "Agent", "SherpaAgentName" } }
local LOG_MARK = { warn = "! ", error = "x " }
local LOG_INDENT = 2 -- under a name or a mark
-- What the user typed and error output are shown as they are, without markup.
local VERBATIM = { user = true, warn = true, error = true }
-- These start a new block: they get a blank line above them.
local SPACED = { user = true, agent = true, warn = true, error = true, step = true }
local RULE = string.rep("─", 400)
-- Every section has a one column left edge. It is only drawn while focused.
local EDGE = 1
local AUGROUP = "SherpaPanel"
local FRAME_MS = 120 -- one frame of the loading bar
local HOLD_MS = 50 -- within which the sizes change after a window opened or closed
local SHARE = 0.4 -- of the height of the sidebar, for the Overview
-- The title, two rows of tasks, three of commands and Status.
local MIN_ROWS = 7
local GAP_ROWS = 9 -- from this height on it also has a blank row under the title
local COMMAND_ROWS = 3 -- <leader>, and two rows of keys
local MOST_COMMAND_ROWS = 6 -- in a narrow sidebar, when the tasks can spare them
-- The Message box: its rows of text, and what is left of them for a long message. The border
-- has a blank column outside and inside of it, on both sides.
local BOX_ROWS, BOX_MAX = 3, 8
local BOX_SIDE = 3

local function valid_buf(b)
  return b and vim.api.nvim_buf_is_valid(b)
end

local function valid_win(w)
  return w and vim.api.nvim_win_is_valid(w)
end

--- True while text is selected, or an operator, a search or a command waits for the rest of it.
local function selecting()
  local mode = vim.api.nvim_get_mode().mode
  return mode:find("^[vV\22]") ~= nil or mode:find("^no") ~= nil or (mode == "c" and vim.fn.getcmdtype():find("[/?:]") ~= nil)
end

--- True while that goes on in Chat, where a cursor that moves would change its outcome.
local function occupied()
  return vim.api.nvim_get_current_win() == M.log_win and selecting()
end

--- The window and the buffer of every section, Chat first.
local function sections()
  return {
    { M.log_win or -1, M.log_buf },
    { M.input_win or -1, M.message and M.message.buf },
    { M.plan_win or -1, M.plan_buf },
  }
end

--- A section stays one while something else is shown in it, and a file that was split off from
--- one is not where it belongs yet: see M.put_back.
function nav.is_pane(win)
  return M.strays[win] ~= nil or vim.iter(sections()):any(function(s)
    return s[1] == win
  end)
end

--- Whether a window is in the part of the screen that has the sections.
local function in_column(win)
  local function wins(node)
    if node[1] == "leaf" then
      return { node[2] }
    end
    return vim.iter(node[2]):map(wins):flatten():totable()
  end
  local tab = vim.api.nvim_win_get_tabpage(M.log_win)
  if vim.api.nvim_win_get_tabpage(win) ~= tab then
    return false
  end
  local node = vim.fn.winlayout(vim.api.nvim_tabpage_get_number(tab))
  while node do
    local inside = wins(node)
    if not vim.tbl_contains(inside, win) then
      return false
    end
    -- Smaller, as long as all of the sections are in it.
    node = node[1] ~= "leaf" and vim.iter(node[2]):find(function(n)
      local has = wins(n)
      return vim.iter(sections()):all(function(s)
        return not valid_win(s[1]) or vim.tbl_contains(has, s[1])
      end)
    end)
  end
  return true
end

local function is_bottom()
  return config.options.panel.position == "bottom"
end

--- Move between the sections with <C-j> and <C-k>, unless the user has these keys mapped.
local function window_keys(buf)
  local taken = {}
  for _, m in ipairs(vim.api.nvim_get_keymap("n")) do
    taken[m.lhs:lower()] = true
  end
  for key, motion_key in pairs({ ["<C-j>"] = "<C-w>j", ["<C-k>"] = "<C-w>k" }) do
    if taken[key:lower()] or (key == "<C-j>" and taken["<nl>"]) then
      pcall(vim.keymap.del, "n", key, { buffer = buf })
    else
      vim.keymap.set("n", key, motion_key, { buffer = buf, nowait = true, desc = "Agent: the section " .. (key == "<C-j>" and "below" or "above") })
    end
  end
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
  for by, keys in pairs({ [1] = { "j", "<Down>", "gj" }, [-1] = { "k", "<Up>", "gk" } }) do
    for _, key in ipairs(keys) do
      vim.keymap.set({ "n", "x" }, key, function()
        M.move(by * vim.v.count1)
      end, { buffer = buf, nowait = true, desc = "Agent: " .. (by > 0 and "down" or "up") .. " by displayed rows" })
    end
  end
  return buf
end

local function ensure_bufs()
  if not valid_buf(M.plan_buf) then
    M.plan_buf = make_buf("sherpa://plan")
  end
  if not valid_buf(M.foot_buf) then
    M.foot_buf = make_buf("sherpa://status")
  end
  if not valid_buf(M.gap_buf) then
    M.gap_buf = make_buf("sherpa://gap")
  end
  for _, part in ipairs({ "box_left", "box_right", "box_foot" }) do
    if not valid_buf(M.box_bufs[part]) then
      M.box_bufs[part] = make_buf("sherpa://" .. part)
    end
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
  -- These two break their own lines, see paint_line and chat.lua.
  local own = win == M.log_win or win == M.input_win
  -- The edge is a 'statuscolumn'. This gives it its width before it is drawn as well, or
  -- a scroll before the next redraw would count the rows of a wrapped line at another width.
  wo.number = true
  wo.numberwidth = win == M.input_win and BOX_SIDE or EDGE
  wo.relativenumber = false
  wo.signcolumn = "no"
  wo.foldcolumn = "0"
  wo.cursorline = false
  wo.list = false
  wo.spell = false
  wo.wrap = wrapped
  wo.linebreak = not own
  -- Long lines wrap under their own text, without a wrap marker.
  wo.breakindent = not own
  wo.breakindentopt = "list:-1" -- marked lines wrap under their text, see formatlistpat
  wo.showbreak = "NONE"
  -- M.settle keeps the cursor off the pinned rows, by the row and not by the line.
  wo.scrolloff = 0
  wo.smoothscroll = true
  wo.sidescrolloff = 0
end

-- Section borders --------------------------------------------------------------
-- A border is the title rule, the left edge and, with a global statusline, the
-- separator under the section. The rows under Chat and under the Message box are left blank:
-- they keep the box, which has a border on all sides, apart from its neighbors. All of it
-- lives in window options of the sidebar windows and in the pinned windows, and only refers
-- to groups the colorscheme defines.

--- The window of the Message box, while that is what it shows.
local function box_win()
  local win = M.input_win
  if valid_win(win) and M.message and vim.api.nvim_win_get_buf(win) == M.message.buf then
    return win
  end
end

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

--- How many cells `text` takes in a row. strdisplaywidth() also counts what 'linebreak',
--- 'breakindent' and 'showbreak' add where the current window would wrap it, and that window is
--- not the one the text is for. So it is only asked about a <Tab>.
local function cells_of(text)
  return text:find("\t", 1, true) and vim.fn.strdisplaywidth(text) or vim.api.nvim_strwidth(text)
end

local function trunc(text, width)
  if cells_of(text) <= width then
    return text
  end
  return vim.fn.strcharpart(text, 0, math.max(1, width - 1)) .. "…"
end

--- Draw the rule that Status is in, like the ones of the titles, and the left edge next to
--- the other pinned rows.
local function paint_status(rule, edge, group)
  local row = M.status_row
  if M.foot == 0 or not valid_win(M.pins.foot) or vim.api.nvim_buf_line_count(M.foot_buf) < row then
    return
  end
  setlocal(M.pins.foot).statuscolumn = string.format("%%#%s#%%{v:lnum==%d?'%s':'%s'}", group, row, rule, edge)
  local text = vim.api.nvim_buf_get_lines(M.foot_buf, row - 1, row, false)[1]
  vim.api.nvim_buf_set_extmark(M.foot_buf, M.rule_ns, row - 1, #text, {
    id = 1,
    virt_text = { { " " }, { RULE:gsub("─", rule), group } },
    virt_text_pos = "inline",
  })
end

--- Fill characters that leave out the separator under a section, and keep the one at its left
--- in one piece.
local function no_separator()
  local vert = vim.opt_global.fillchars:get().vert or (vim.fn.strdisplaywidth("│") == 1 and "│" or "|")
  if is_bottom() then
    return M.input_win and ",horiz: ,vertright:" .. vert or "" -- there is a separator above it as well
  end
  return ",horiz: ,horizup: ,horizdown: ,vertleft:" .. vert .. ",vertright:" .. vert .. ",verthoriz:" .. vert
end

local BLANK_LINE = "%{repeat(' ',winwidth(0))}"

--- Without a global statusline every window has one. Under Chat and the Message box it only
--- has the name of a buffer, so it is the blank row there.
local function blank_statusline(win, focused)
  local wo = setlocal(win)
  if vim.o.laststatus ~= 3 then
    wo.statusline = "%#" .. (focused and "Normal" or "NormalNC") .. "#" .. BLANK_LINE
  elseif vim.wo[win].statusline:find(BLANK_LINE, 1, true) then
    wo.statusline = ""
  end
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
      local title, note = "Chat", ""
      if buf == M.plan_buf then
        title = "Overview"
        if M.last and M.last.agent then
          local s = M.last
          local later = s.busy and not settings.same(s.busy.agent, s.agent)
          note = trunc((later and "next turn: " or "") .. settings.describe(s.agent), math.max(1, vim.api.nvim_win_get_width(win) - #title - 7))
          note = "%#" .. group .. "#" .. rule .. "%#SherpaHint# " .. note:gsub("%%", "%%%%") .. " "
        end
      elseif M.unseen then
        -- The rule, the title and the spaces around both take the rest of the row.
        note = trunc("↓ new below (G)", math.max(1, vim.api.nvim_win_get_width(win) - #title - 5))
        note = "%#SherpaWaiting# " .. note .. " "
      end
      local wo = setlocal(win)
      local apart = win == M.log_win and box_win() ~= nil
      wo.fillchars = string.format("eob:%s,wbr:%s", edge, rule) .. (focused and not apart and "" or no_separator())
      local column = "%#" .. group .. "#" .. edge
      wo.statuscolumn = column
      wo.winhighlight =
        string.format("EndOfBuffer:%s,WinSeparator:%s,WinBar:Normal,WinBarNC:NormalNC", group, group)
      wo.winbar = string.format("%%#%s#%s%%#SherpaTitle# %s %s%%#%s#%%=", group, rule, title, note, group)
      if win == M.plan_win then
        paint_status(rule, edge, group)
      elseif win == M.log_win then
        blank_statusline(win, focused)
      end
      -- Pinned rows have the background of the window they are in.
      for _, pin in ipairs(win == M.plan_win and { "foot", "plan_gap" } or win == M.log_win and { "log_gap" } or {}) do
        if valid_win(M.pins[pin]) then
          local pinned = setlocal(M.pins[pin])
          pinned.winhighlight = "NormalFloat:" .. (focused and "Normal" or "NormalNC")
          if pin ~= "foot" then
            pinned.statuscolumn = column
          end
        end
      end
    end
  end
  M.paint_message()
end

--- The keys of the Message box in Insert mode, as many as there is room for in its border.
local function box_keys(room)
  if M.typing_mode() == "insert" then
    for _, text in ipairs({ " <CR> send | <C-j> new line | <C-x> drop lines ", " <CR> send | <C-j> new line ", " <CR> send " }) do
      if #text <= room and (M.message.about or not text:find("drop", 1, true)) then
        return text
      end
    end
  end
  return ""
end

--- The title of the Message box, with the lines that the message is about. Those are never cut:
--- the other words go first.
local function box_title(room)
  local about = M.message.about
  if not about then
    return trunc("Message", room)
  end
  for _, text in ipairs({ "Message - " .. about, about }) do
    if vim.api.nvim_strwidth(text) <= room then
      return text
    end
  end
  return trunc(about:match("%d.*"), room)
end

--- Draw the border of the Message box: the title in its winbar, and the rest in pinned windows.
function M.paint_message()
  local win = box_win()
  if not win then
    return
  end
  local rest, accent = M.border_groups()
  local focused = win == vim.api.nvim_get_current_win()
  local group = focused and accent or rest
  local B = vim.fn.strdisplaywidth("╭") == 1 and { "╭", "╮", "╰", "╯", "─", "│" } or { "+", "+", "+", "+", "-", "|" }
  local width, height = vim.api.nvim_win_get_width(win), vim.api.nvim_win_get_height(win)
  local base = focused and "Normal" or "NormalNC"
  local wo = setlocal(win)
  wo.fillchars = "eob: ,lastline: ,wbr:" .. B[5] .. no_separator()
  wo.statuscolumn = string.rep(" ", BOX_SIDE)
  wo.winhighlight = string.format("EndOfBuffer:%s,WinSeparator:%s,WinBar:Normal,WinBarNC:NormalNC", rest, rest)
  wo.winbar = string.format("%%#%s# %s%s%%#SherpaTitle# %s %%#%s#%%=%s ", group, B[1], B[5], box_title(math.max(1, width - 7)), group, B[2])
  blank_statusline(win, focused)

  local side = math.max(1, height - 1)
  local line = math.max(0, width - 4) -- between the corners
  local hint = box_keys(line - 2)
  local left = " " .. B[3] .. (hint ~= "" and B[5] or "")
  local rule = string.rep(B[5], hint ~= "" and line - 1 - #hint or line)
  local parts = {
    box_left = vim.fn["repeat"]({ " " .. B[6] .. " " }, side),
    box_right = vim.fn["repeat"]({ B[6] .. " " }, side),
    box_foot = { left .. hint .. rule .. B[4] .. " " },
  }
  for part, lines in pairs(parts) do
    local buf = M.box_bufs[part]
    if not vim.deep_equal(lines, vim.api.nvim_buf_get_lines(buf, 0, -1, false)) then
      vim.bo[buf].modifiable = true
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
      vim.bo[buf].modifiable = false
    end
    vim.api.nvim_buf_clear_namespace(buf, M.rule_ns, 0, -1)
    for i, l in ipairs(lines) do
      vim.api.nvim_buf_set_extmark(buf, M.rule_ns, i - 1, 0, { end_col = #l, hl_group = group, priority = 100 })
    end
    if part == "box_foot" and hint ~= "" then
      vim.api.nvim_buf_set_extmark(buf, M.rule_ns, 0, #left, { end_col = #left + #hint, hl_group = "SherpaHint", priority = 200 })
    end
    if valid_win(M.pins[part]) then
      setlocal(M.pins[part]).winhighlight = "NormalFloat:" .. base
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

function nav.code_width()
  return M.is_open() and not is_bottom() and math.max(1, vim.o.columns - sidebar_width() - 1) or nil
end

--- Keep the width the user chose. Without code next to it the sidebar is as wide as
--- the screen, which nobody chose.
local function remember_width()
  if valid_win(M.log_win) and not is_bottom() and not next(M.strays) then
    local width = vim.api.nvim_win_get_width(M.log_win)
    M.width = width < vim.o.columns and width or M.width
  end
end

--- The size of the sidebar while nothing of the code is in it.
function M.remember_size()
  if not next(M.strays) then
    M.last_width, M.last_height = vim.api.nvim_win_get_width(M.log_win), vim.api.nvim_win_get_height(M.plan_win)
  end
end

--- Another window opens or closes: what that does to the width of the sidebar is not a choice.
--- 'winfixwidth' does not prevent it for a window right next to it.
local function hold_width(win)
  if not M.is_open() or is_bottom() or M.moving or M.held_width or vim.api.nvim_win_get_config(win).relative ~= "" then
    return
  elseif vim.api.nvim_win_get_tabpage(win) == vim.api.nvim_win_get_tabpage(M.log_win) then
    -- With no code next to it the sidebar had the width of the screen.
    local width = M.last_width < vim.o.columns and M.last_width or sidebar_width()
    local held = { width, vim.o.columns }
    M.held_width = held
    -- It may not change any size, and the next one to do that is the user.
    vim.defer_fn(function()
      if M.held_width == held then
        M.held_width = nil
      end
    end, HOLD_MS)
  end
end

--- Give the columns back that the sidebar got or lost by that.
local function release_width()
  local held = M.held_width
  M.held_width = nil
  if held and held[2] == vim.o.columns and not next(M.strays) and vim.api.nvim_win_get_width(M.log_win) ~= held[1] then
    vim.api.nvim_win_set_width(M.log_win, held[1])
  end
  M.remember_size()
end

--- Open the window of the Message box, between Chat and the Overview. Without a session there
--- is no message to write.
local function open_box()
  if valid_win(M.input_win) or not (M.message and valid_buf(M.message.buf)) then
    return
  end
  -- The rows for it come from Chat, and not from the code above a sidebar at the bottom.
  local fixed = vim.wo[M.log_win].winfixheight
  setlocal(M.log_win).winfixheight = false
  local ok, win = pcall(vim.api.nvim_open_win, M.message.buf, false, { split = "below", win = M.log_win, height = BOX_ROWS })
  setlocal(M.log_win).winfixheight = fixed
  M.input_win = ok and win or nil -- it fails when the screen has no row left
  if ok then
    setlocal(win).winfixheight = true
    setlocal(win).winfixwidth = not is_bottom()
    style(win, true)
    pcall(vim.api.nvim_win_set_cursor, win, M.message.cursor or { 1, 0 })
  end
end

--- Remember where Chat and the Overview are read, for when the sidebar is shown again.
local function keep_place()
  if not M.is_open() then
    return
  end
  local function view(win)
    return vim.api.nvim_win_call(win, vim.fn.winsaveview)
  end
  M.place = {
    log = not M.at_tail() and not M.owed and view(M.log_win) or nil,
    width = M.text_width,
    plan = view(M.plan_win),
    lines = vim.api.nvim_buf_get_lines(M.plan_buf, 0, -1, false),
  }
end

--- Go back there. Chat is at its end instead when something came in since, and the Overview at
--- its start when it says something else now.
local function find_place()
  local place = M.place
  M.place = nil
  if place and vim.deep_equal(place.lines, vim.api.nvim_buf_get_lines(M.plan_buf, 0, -1, false)) then
    vim.api.nvim_win_call(M.plan_win, function()
      vim.fn.winrestview(place.plan)
    end)
    M.settle(M.plan_win, true)
  end
  if not (place and place.log) then
    return M.to_tail()
  end
  if place.width ~= M.text_width then
    place.log.skipcol = 0 -- its rows are others now
  end
  vim.api.nvim_win_call(M.log_win, function()
    vim.fn.winrestview(place.log)
  end)
  M.settle(M.log_win, true)
end

function M.open()
  ensure_bufs()
  if M.is_open() then
    if not valid_win(M.input_win) then
      open_box()
      M.fit()
    end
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
  style(M.plan_win, false)
  open_box()
  for _, buf in ipairs({ M.log_buf, M.plan_buf, M.message and M.message.buf }) do
    window_keys(buf)
  end
  M.split()
  M.layout()
  M.place_pins()
  M.paint()
  M.held_width = nil
  M.remember_size()

  local group = vim.api.nvim_create_augroup(AUGROUP, { clear = true })
  vim.api.nvim_create_autocmd("WinEnter", {
    group = group,
    callback = function()
      M.place_pins() -- windows can trade places without a new size
      -- The Overview has other keys while the cursor is in the Message box.
      if M.last and M.typing ~= M.typing_mode() then
        M.render(M.last)
      else
        M.paint()
      end
    end,
  })
  vim.api.nvim_create_autocmd("ModeChanged", {
    group = group,
    callback = vim.schedule_wrap(function()
      if M.last and M.is_open() and M.typing ~= M.typing_mode() then
        M.render(M.last)
      end
    end),
  })
  -- Where the user works when not in the sidebar, for the way back.
  vim.api.nvim_create_autocmd("WinLeave", {
    group = group,
    callback = function()
      local win = vim.api.nvim_get_current_win()
      if nav.is_code_win(win) then
        nav.last_win = win
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinResized", {
    group = group,
    callback = function()
      if M.is_open() and not M.rendering then
        release_width()
        remember_width()
        local follow = M.following()
        M.fit()
        M.layout()
        if M.last then
          M.render(M.last)
        end
        if M.loading then
          M.show_loading()
        end
        if follow then
          M.to_tail()
        elseif vim.api.nvim_win_get_buf(M.log_win) == M.log_buf then
          restore()
          M.settle(M.log_win, true)
        end
        M.settle(M.plan_win, true)
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinScrolled", {
    group = group,
    callback = function()
      for _, win in ipairs({ M.log_win or -1, M.plan_win or -1 }) do
        -- Only a scroll by the reader counts, not the shift a resize causes.
        local e = vim.v.event[tostring(win)]
        if e and e.height == 0 and e.width == 0 and not M.rendering then
          M.settle(win, false)
        end
      end
      local e = vim.v.event[tostring(M.input_win or -1)]
      if e and e.height == 0 and e.width == 0 then
        M.settle_message(true)
      end
    end,
  })
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = group,
    buffer = M.plan_buf,
    callback = function()
      M.cursor_moved()
    end,
  })
  -- What changed in the Overview, and what is new in Chat, while text was being selected.
  vim.api.nvim_create_autocmd("ModeChanged", {
    group = group,
    pattern = "*:n",
    callback = vim.schedule_wrap(function()
      if M.held and M.last then
        M.render(M.last)
      end
      if M.owed and not occupied() then
        M.to_tail()
      end
    end),
  })
  -- A split of a section, which is a copy of it until something else is opened there.
  vim.api.nvim_create_autocmd("WinNew", {
    group = group,
    callback = function()
      local win = vim.api.nvim_get_current_win()
      hold_width(win)
      if not M.moving and vim.api.nvim_win_get_config(win).relative == "" and not nav.is_pane(win) and nav.is_pane(vim.fn.win_getid(vim.fn.winnr("#"))) and in_column(win) then
        M.strays[win] = M.width or false
      end
    end,
  })
  -- Where Chat is, for when it is back after something else was opened in its window.
  vim.api.nvim_create_autocmd("BufLeave", {
    group = group,
    buffer = M.log_buf,
    callback = function()
      if vim.api.nvim_get_current_win() == M.log_win then
        remember()
      end
    end,
  })
  -- The pinned rows go with their window: not over a file that was opened in it, and not
  -- on their own when it is closed.
  vim.api.nvim_create_autocmd({ "BufEnter", "BufWinEnter" }, {
    group = group,
    callback = function()
      M.look_after()
      M.place_pins()
      M.paint()
    end,
  })
  vim.api.nvim_create_autocmd("WinClosed", {
    group = group,
    callback = function(ev)
      local win = tonumber(ev.match)
      M.strays[win] = nil
      hold_width(win)
      if win == M.plan_win or win == M.log_win then
        M.close_pins()
      elseif win == M.input_win then
        -- By the user. The draft stays, and opening the sidebar again brings the box back.
        if box_win() then
          M.message.cursor = vim.api.nvim_win_get_cursor(win)
        end
        M.input_win = nil
        vim.schedule(M.fit)
      end
    end,
  })
  -- Reaching the end of the log again turns live following back on.
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = group,
    buffer = M.log_buf,
    callback = function()
      M.cursor_moved()
      if M.unseen and M.following() then
        M.unseen = false
        M.paint()
      end
    end,
  })
  if M.last then
    M.render(M.last)
  end
  find_place()
end

--- The window to go back to from the sidebar.
function M.code_win()
  if valid_win(nav.last_win) and nav.is_code_win(nav.last_win) then
    return nav.last_win
  end
  return nav.work_win() or nav.editor_win()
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
    local to = M.code_win()
    local typing, cursor = vim.api.nvim_get_mode().mode:find("^i"), vim.api.nvim_win_get_cursor(to)
    vim.api.nvim_set_current_win(to)
    vim.cmd.stopinsert() -- also when Insert mode was only about to start
    if typing then
      -- Leaving Insert mode moves the cursor back by one, also when it is in another window by then.
      vim.schedule(function()
        if valid_win(to) and vim.api.nvim_get_current_win() == to and vim.api.nvim_get_mode().mode == "n" then
          pcall(vim.api.nvim_win_set_cursor, to, cursor)
        end
      end)
    end
  end
  for _, w in ipairs(wins) do
    if valid_win(w) then
      pcall(vim.api.nvim_win_close, w, true)
    end
  end
end

--- Hide the sidebar. The session goes on.
function M.close()
  M.put_back()
  keep_place()
  remember_width()
  pcall(vim.api.nvim_del_augroup_by_name, AUGROUP)
  M.close_pins()
  if box_win() then
    M.message.cursor = vim.api.nvim_win_get_cursor(M.input_win)
  end
  -- One with something in it that could not be moved to the code is the user's now.
  close_wins(vim.tbl_filter(function(w)
    return valid_win(w) and nav.is_sherpa_buf(vim.api.nvim_win_get_buf(w))
  end, { M.input_win or -1, M.plan_win or -1, M.log_win or -1 }))
  M.plan_win, M.log_win, M.input_win, M.view = nil, nil, nil, nil
  M.strays = {}
  M.tops, M.pushed, M.held, M.tall, M.owed = {}, {}, nil, false, false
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
  nav.last_win = nil
end

--- Hide the sidebar, or show it in this tab. The focus is only moved to take it out of there.
function M.toggle()
  local here = M.is_open() and vim.api.nvim_win_get_tabpage(M.log_win) == vim.api.nvim_get_current_tabpage()
  M.close()
  if not here then
    M.open()
  end
end

--- Move into the Chat log, also from another tab.
function M.focus()
  if M.is_open() then
    vim.api.nvim_set_current_tabpage(vim.api.nvim_win_get_tabpage(M.log_win))
  end
  M.put_back()
  M.open()
  vim.api.nvim_set_current_win(M.log_win)
  vim.cmd.stopinsert()
end

--- Return from the sidebar to the window the user came from.
function M.leave()
  if not nav.is_sherpa_buf(vim.api.nvim_get_current_buf()) then
    return
  end
  vim.api.nvim_set_current_win(M.code_win())
end

--- Forget the previous session's log.
function M.reset()
  M.stop_timer()
  M.foot = 0
  M.place_pins()
  for _, b in ipairs({ M.plan_buf, M.foot_buf, M.log_buf }) do
    if valid_buf(b) then
      vim.bo[b].modifiable = true
      vim.api.nvim_buf_set_lines(b, 0, -1, false, {})
      vim.api.nvim_buf_clear_namespace(b, M.ns, 0, -1)
      vim.bo[b].modifiable = false
    end
  end
  M.meta, M.drawn = {}, {}
  M.tops, M.pushed, M.tall = {}, {}, false
  M.unseen, M.owed, M.place = false, false, nil
  M.last, M.typing = nil, nil
  M.paint()
end

--- True while the log window sits on the last line, which is what follows new output.
function M.at_tail()
  if not valid_win(M.log_win) then
    return true
  end
  return vim.api.nvim_win_get_cursor(M.log_win)[1] >= vim.api.nvim_buf_line_count(M.log_buf)
end

--- True when new output may move the log: at its end, and with nothing selected in it.
function M.following()
  return M.at_tail() and not occupied()
end

--- How a log line is wrapped.
local function log_rows(lnum)
  local d = M.drawn[lnum] or {}
  local line = vim.api.nvim_buf_get_lines(M.log_buf, lnum - 1, lnum, false)[1]
  local most = math.floor(M.text_width / 3)
  return wrap.rows(line, M.text_width, math.min(d.indent or 0, most), vim.bo[M.log_buf].tabstop, math.min(d.lead or 0, most))
end

--- Go to the end of the log, with the loading bar in view. The
--- cursor keeps its column when it is there already.
function M.to_tail()
  if valid_win(M.log_win) and vim.api.nvim_win_get_buf(M.log_win) == M.log_buf then
    M.layout()
    local last = vim.api.nvim_buf_line_count(M.log_buf)
    local gap = M.has_gap(M.log_win) and 1 or 0
    local room = math.max(1, vim.api.nvim_win_get_height(M.log_win) - 1 - (M.loading or 0))
    local top, skip = last + 1, 0
    repeat
      top = top - 1
      local rows = #log_rows(top)
      skip = math.max(0, rows - room)
      room = room - rows
    until top == 1 or room <= 0
    local at = vim.api.nvim_win_get_cursor(M.log_win)
    local col = at[1] == last and at[2] or 0
    if top == last then
      -- Only the end of this line is in view. The blank row covers one more row of it, and
      -- a cursor on that one would scroll the end back out.
      local rows = log_rows(last)
      col = math.max(col, rows[math.min(#rows, skip + 1 + gap)][1])
    end
    vim.api.nvim_win_call(M.log_win, function()
      vim.fn.winrestview({ lnum = last, col = col, topline = top, skipcol = skip * M.text_width })
    end)
    M.settle(M.log_win, true)
  end
  M.owed = false
  if M.unseen then
    M.unseen = false
    M.paint()
  end
end

--- Draw one log line: its colors, and the blanks that indent it and wrap it to the window.
--- The text is never split, so it can be yanked and searched as it was written.
local function paint_line(lnum)
  local d = M.drawn[lnum] or { code = {} } -- a blank line between two messages
  local buf, row = M.log_buf, lnum - 1
  local function mark(col, opts)
    vim.api.nvim_buf_set_extmark(buf, M.ns, row, col, opts)
  end
  if d.rule then
    -- A thin rule under the header, as wide as the window whatever its size.
    return mark(0, { virt_text = { { RULE, "SherpaDivider" } }, virt_text_pos = "overlay" })
  end
  local line = vim.api.nvim_buf_get_lines(buf, row, lnum, false)[1]
  if d.hl and line ~= "" then
    mark(0, { end_col = #line, hl_group = d.hl, priority = 100 })
  end
  if d.accent then
    mark(0, { end_col = math.min(d.accent, #line), hl_group = "SherpaPlanProposed", priority = 150 })
  end
  local rows = log_rows(lnum)
  if rows.lead > 0 then
    mark(0, { virt_text = { { string.rep(" ", rows.lead) } }, virt_text_pos = "inline" })
  end
  for i, r in ipairs(rows) do
    -- A selection only shows on text: not on the space a row breaks at, and not on the
    -- cell that stands for the end of the line.
    local from, n = wrap.trailing(line, rows, i)
    n = n + (i == #rows and 1 or 0)
    if n > 0 then
      mark(from, { virt_text = { { string.rep(" ", n) } }, virt_text_pos = "overlay" })
    end
    local blank = r[3] + rows.indent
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

--- Go to the end of Chat because there is something new: an entry or the loading bar. Only a
--- selection in Chat is left alone. It is shown when that ends.
--- @return boolean shown
function M.show_latest()
  M.owed = occupied()
  if M.place then
    M.place.log = nil
  end
  if not M.owed then
    M.to_tail()
  end
  return not M.owed
end

--- Append an entry to the Chat log. Whoever it is from, it is always shown: all of it if it
--- fits, or else its end.
--- @param meta table|nil { file, line, lead }: where <CR> on it goes, and how the text begins
--- when that has a color of its own
function M.log(kind, text, meta)
  ensure_bufs()
  M.layout()
  local buf = M.log_buf
  local lead = (LOG_LABEL[kind] or LOG_MARK[kind]) and LOG_INDENT or 0
  local shown = VERBATIM[kind] and vim.tbl_map(function(l)
    return { l }
  end, vim.split(text, "\n", { plain = true })) or markup.lines(text)
  local count = vim.api.nvim_buf_line_count(buf)
  local last = vim.api.nvim_buf_get_lines(buf, count - 1, count, false)[1]
  -- The first line stays empty: it is the one under the blank row.
  local empty = count == 1
  local start = count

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
    add(label[1], { hl = label[2], code = {} })
  end
  for i, l in ipairs(shown) do
    local mark = i == 1 and LOG_MARK[kind] or ""
    local code = l.block and { { #mark, #mark + #l[1] } } or vim.tbl_map(function(s)
      return { #mark + s[1], #mark + s[2] }
    end, l.spans or {})
    -- Wrapped rows go under the text, past the indentation and the mark of a list item.
    local hang = l[1]:match("^%s*%d+[.)]%s+") or l[1]:match("^%s*[-*]%s+") or l[1]:match("^%s*•%s+") or l[1]:match("^%s*")
    add(mark .. l[1], {
      hl = LOG_HL[kind],
      block = l.block,
      code = code,
      lead = mark == "" and l[1] ~= "" and lead or 0,
      accent = i == 1 and meta and meta.lead and #meta.lead or nil,
      indent = lead + vim.fn.strdisplaywidth(hang),
    }, meta)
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
  if not M.show_latest() and not M.unseen then
    M.unseen = true
    M.paint()
  end
end

-- Loading bar ----------------------------------------------------------------------

--- One row of thin ticks with a lit group that moves along, and next to it what the agent
--- is doing. It shows that work goes on, not how much of it is done.
local function loading_row(busy)
  local width = M.text_width
  local ticks = width >= 36 and 12 or (width >= 28 and 8 or 5)
  local lit = math.ceil(ticks / 3)
  local row = { { "  " } }
  for i = 0, ticks - 1 do
    row[#row + 1] = { "|", (i - (M.frame or 0)) % ticks < lit and "SherpaLoading" or "SherpaLoadingMuted" }
  end
  local text = trunc(busy.waiting and "Waiting for you to leave Insert mode" or activity.current(busy.activity, vim.uv.now()), math.max(1, width - ticks - 4))
  row[#row + 1] = { "  " .. text, "SherpaHint" }
  return row
end

--- The loading bar under the last message while the agent works. It is made of virtual
--- lines: never part of the log text, and one mark that moves along with its end.
function M.show_loading()
  local busy = M.last and M.last.busy
  if not busy then
    return M.hide_loading()
  elseif not valid_buf(M.log_buf) then
    return
  end
  local row = loading_row(busy)
  local short = valid_win(M.log_win) and vim.api.nvim_win_get_height(M.log_win) < 6
  local rows = short and { row } or { { { "" } }, row }
  M.loading = #rows
  vim.api.nvim_buf_set_extmark(M.log_buf, M.loading_ns, vim.api.nvim_buf_line_count(M.log_buf) - 1, 0, { id = 1, virt_lines = rows })
end

function M.hide_loading()
  if not M.loading then
    return
  end
  local follow = M.following()
  M.loading = nil
  if valid_buf(M.log_buf) then
    vim.api.nvim_buf_clear_namespace(M.log_buf, M.loading_ns, 0, -1)
    if follow then
      M.to_tail()
    end
  end
end

--- The log as it reads: its lines with their indentation, without the empty one at the top.
function M.log_lines()
  ensure_bufs()
  local lines = vim.api.nvim_buf_get_lines(M.log_buf, 1, -1, false)
  for i, l in ipairs(lines) do
    lines[i] = string.rep(" ", (M.drawn[i + 1] or {}).lead or 0) .. l
  end
  return lines
end

--- The text of the Overview, without the empty line at the top and the rows that are
--- pinned to the bottom.
function M.plan_lines()
  ensure_bufs()
  return vim.api.nvim_buf_get_lines(M.plan_buf, M.has_gap(M.plan_win) and 1 or 0, -1, false)
end

--- The pinned rows of the Overview. The last one is Status.
function M.foot_lines()
  ensure_bufs()
  return vim.api.nvim_buf_get_lines(M.foot_buf, 0, -1, false)
end

-- Overview: planned tasks, commands and Status -------------------------------------

local STATE_TEXT = {
  new = "waiting for you: say what to work on",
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
  ask = "replying to you",
  review = "reviewing your edit",
  final = "doing the final review",
}

--- What can be done right now, the most important first. How to write and send is in the
--- Message box itself.
--- @return table[] list of { key, label, brief, keep, leader, alone }. `brief` is a shorter
--- label, and `keep` says what stays longest when there is no room. `leader` is the key without
--- its <leader>. `alone` is a command that stands in for a key, which says enough by itself.
local function hints(s)
  if s.state == "stopped" then
    return {}
  end
  local out = {}
  local function named(keep, name, label, brief)
    local key = keys.label(name)
    out[#out + 1] = {
      keep = keep,
      key = key,
      label = label,
      brief = brief or label:match("^%S+"),
      leader = key:match("^<[Ll]eader>(.+)$"),
      alone = key:find("^:") ~= nil,
    }
  end
  if M.typing == "insert" then
    return { { keep = 1, key = "<Esc>", label = "Normal mode", brief = "Normal mode" } }
  end
  local act = s.state ~= "new" and s:action()
  if act then
    named(4, "accept", act.label)
  elseif s.busy then
    named(4, "cancel", "Cancel agent")
  end
  if not M.typing then
    named(3, "start", "Focus chat", "Chat")
  end
  named(0, "panel", "Hide/Show Sherpa", "Hide Sherpa")
  named(1, "settings", "Configure", "Setup")
  named(2, "exit", "Exit")
  return out
end

--- Whether the cursor is in one of the sections, and not in a dialog or in the code.
function M.in_sidebar()
  local win = vim.api.nvim_get_current_win()
  return nav.is_sherpa_buf(vim.api.nvim_win_get_buf(win)) and (win == M.log_win or win == M.input_win or win == M.plan_win)
end

--- How the user is in the Message box right now: "insert", "normal", or not at all.
function M.typing_mode()
  if not box_win() or vim.api.nvim_get_current_win() ~= M.input_win then
    return nil
  end
  return vim.api.nvim_get_mode().mode:find("^[iR]") and "insert" or "normal"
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

--- The live state, shown next to Status.
--- @return string text, string highlight
function M.status(s)
  if s.busy and s.busy.waiting then
    return "● change ready: leave Insert mode to see it", "SherpaWaiting"
  elseif s.busy then
    local secs = math.floor((vim.uv.now() - s.busy.started) / 1000)
    return string.format("● %s (%ds)", M.busy_text(s.busy.kind), secs), "SherpaBusy"
  end
  local text = STATE_TEXT[s.state]
  if s.confirm == "replan" then
    text = "waiting for you: replace the plan?"
  elseif s.state == "held" and s.findings then
    text = "paused: the final review found issues"
  elseif s.state == "held" and not s.plan then
    text = "waiting for you: no plan yet"
  elseif s.state == "change_review" and s:unreviewed() then
    text = "waiting for you: your edits need a review"
  end
  return "■ " .. (text or s.state), s.state == "done" and "SherpaOk" or "SherpaWaiting"
end

--- True while a proposed plan waits for the user to accept it, also during a question
--- about it. A plan that is being revised is not up for acceptance.
local function awaiting(s)
  return s.state == "plan_review" and s.plan ~= nil and not s.plan.accepted
end

-- Rows are { text, highlight, note, note highlight }. The note follows the text.

--- Status, with an empty row above and below it. By the height alone, so that it stays
--- where it is while the content changes. paint_status draws the rule it is in.
local function status_rows(s, width, rows)
  local label = " Status  "
  local text, group = M.status(s)
  local room = width - #label - 2 -- a blank and some of the rule
  if cells_of(text) > room then
    text = text:gsub("waiting for you: ", "")
    -- The time is the last thing to go.
    local time = text:match(" %(%d+s%)$") or ""
    text = trunc(text:sub(1, #text - #time), room - #time) .. time
  end
  local line = { label, "SherpaTitle", text, group }
  if rows >= 10 then
    return { { "" }, line, { "" } }, 1
  end
  return rows >= 8 and { { "" }, line } or { line }, 0
end

--- What else the user has to know right now, most important first.
local function detail_lines(s)
  local out = {}
  if s.proposal and s.proposal.changed_on_disk then
    out[#out + 1] = { " ! changed on disk: " .. s.proposal.rel, "WarningMsg" }
  end
  if s.notice then
    out[#out + 1] = { " ! " .. s.notice, "WarningMsg" }
  end
  local missing = s.state ~= "stopped" and settings.missing(s.agent.provider)
  if missing then
    out[#out + 1] = { " ! " .. missing .. " is not on your PATH", "WarningMsg" }
  end
  if not s.follow then
    out[#out + 1] = { " Follow: off (explore)", "SherpaHint" }
  end
  return out
end

--- `text` after `lead`, wrapped under itself so that a narrow sidebar still says all of it.
--- @param hang string|nil what the rows after the first start with instead
local function flow(lead, text, width, group, hang)
  local out, line = {}, lead
  local blank = hang or string.rep(" ", vim.fn.strdisplaywidth(lead))
  for word in text:gmatch("%S+") do
    if line ~= lead and line ~= blank and cells_of(line .. " " .. word) > width then
      out[#out + 1] = { line, group }
      line = blank
    end
    line = line .. " " .. word
  end
  out[#out + 1] = { line, group }
  return out
end

--- The planned tasks in at most `rows` rows, or all of them. A list that is too long
--- shows the tasks around the current one.
local function task_lines(s, width, rows)
  local steps = s.plan and s.plan.steps or {}
  if #steps == 0 then
    return {}
  end
  local out = { { " Planned Tasks", "SherpaTitle" } }
  if awaiting(s) then
    vim.list_extend(out, flow(" ○ 0.", "Plan, waiting for your approval", width, "SherpaWaiting"))
  elseif s.state == "done" then
    vim.list_extend(out[1], { "  all done", "SherpaHint" })
  elseif s.plan.accepted then
    vim.list_extend(out[1], { string.format("  step %d of %d", M.current_step(s)), "SherpaHint" })
  end
  local total, room = #steps, (rows or math.huge) - #out
  local from, to = 1, total
  if total > room then
    local at = M.current_step(s)
    -- Two of the rows say how many tasks are left out, or one at either end. With fewer rows
    -- there is only the current one and what comes next.
    local n = math.max(1, room >= 3 and room - 2 or room)
    from = math.max(1, math.min(at - (room >= 3 and n > 1 and 1 or 0), total - n + 1))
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

local function decision_lines(s, width)
  local out = {}
  for _, d in ipairs(s.decisions) do
    out[1] = out[1] or { " Decisions", "SherpaTitle" }
    vim.list_extend(out, flow(" •", d.question, width))
    vim.list_extend(out, flow("   →", d.answer, width, "SherpaOk"))
  end
  return out
end

-- How the commands can be laid out, the best first. Three columns are for five commands, so that
-- they take two rows as well: two commands, and three under them. `alone`: the commands that
-- stand in for a key that something else has are without their label, "others" except the one
-- that comes next. `brief`: shorter labels, "all" also for the one that comes next.
local LAYOUTS = {
  { columns = 3, pipe = " | " },
  { columns = 3, pipe = " | ", alone = "others" },
  { columns = 3, pipe = " | ", alone = "others", brief = true },
  { columns = 2, pipe = " | " },
  { columns = 2, pipe = " | ", alone = "others" },
  { columns = 3, pipe = " | ", alone = "all" },
  { columns = 3, pipe = " | ", alone = "all", brief = true },
  { columns = 2, pipe = " | ", alone = "all" },
  { columns = 2, pipe = " | ", alone = "all", brief = true },
  { columns = 2, pipe = "|", alone = "all" },
  { columns = 2, pipe = "|", alone = "all", brief = true },
  { columns = 3, pipe = "|", alone = "all", brief = true },
  { columns = 2, pipe = " | ", alone = "all", brief = "all" },
  { columns = 3, pipe = " | ", alone = "all", brief = "all" },
  { columns = 3, pipe = "|", alone = "all", brief = "all" },
  { columns = 2, pipe = "|", alone = "all", brief = "all" },
  { columns = 1, alone = "all", brief = true },
}

--- The commands that apply, in at most `most` rows: columns with aligned pipes between them, under
--- a row with the <leader> that the keys begin with. A command is never wrapped or cut, unless
--- the sidebar is too narrow for a single one. The first of LAYOUTS that has room is used. What
--- matters least goes when none has. Without a row for <leader> the keys are written in full.
local function command_lines(s, width, most)
  local hs = hints(s)
  local has_leader = vim.iter(hs):any(function(h)
    return h.leader ~= nil
  end)
  local function cell(h, header, how)
    local key = header and h.leader or h.key
    if h.alone and (how.alone == "all" or (how.alone and h.keep < 4)) then
      return key
    end
    local brief = how.brief == "all" or (how.brief and h.keep < 4)
    return key .. " " .. (brief and h.brief or h.label)
  end
  --- The rows, or nothing when there is no room.
  local function lay_out(header, how)
    local cells = vim.tbl_map(function(h)
      return cell(h, header, how)
    end, hs)
    local grid = { {} } -- the commands of every row
    for i in ipairs(cells) do
      local row = grid[#grid]
      if #row == how.columns or (how.columns == 3 and #grid == 1 and #row == #cells - 3) then
        row = {}
        grid[#grid + 1] = row
      end
      row[#row + 1] = i
    end
    local widths = {}
    for _, row in ipairs(grid) do
      for column = 1, #row - 1 do -- something is next to it
        widths[column] = math.max(widths[column] or 0, vim.api.nvim_strwidth(cells[row[column]]))
      end
    end
    local rows = { header and " <leader>" or nil }
    for _, row in ipairs(grid) do
      local line = " "
      for column, i in ipairs(row) do
        -- A label is only shorter where that makes the column narrower.
        local whole = cell(hs[i], header, { alone = how.alone })
        local text = vim.api.nvim_strwidth(whole) <= (widths[column] or 0) and whole or cells[i]
        local pad = row[column + 1] and string.rep(" ", widths[column] - vim.api.nvim_strwidth(text)) .. how.pipe or ""
        line = line .. text .. pad
      end
      if vim.api.nvim_strwidth(line) >= width then
        return nil
      end
      rows[#rows + 1] = line
    end
    return #rows <= most and rows or nil
  end
  local function best()
    for _, how in ipairs(LAYOUTS) do
      -- Four commands are two rows with two columns already.
      local rows = (how.columns < 3 or #hs > 4) and lay_out(has_leader and most > 1, how)
      if rows then
        return rows
      end
    end
  end
  local rows = #hs == 0 and {} or best()
  while not rows do
    if #hs == 1 then
      rows = { trunc(" " .. cell(hs[1], false, {}), width - 1) }
    else
      local least = 1
      for i, h in ipairs(hs) do
        least = h.keep < hs[least].keep and i or least
      end
      table.remove(hs, least)
      rows = best()
    end
  end
  return vim.tbl_map(function(row)
    return { row, "SherpaHint" }
  end, rows)
end

--- The parts under each other, with blank rows between them when `spaced`.
local function stack(parts, spaced)
  local out = {}
  for _, part in ipairs(parts) do
    if #part > 0 then
      if spaced and #out > 0 then
        out[#out + 1] = { "" }
      end
      vim.list_extend(out, part)
    end
  end
  return out
end

--- Lay out the Overview in `rows` rows: the tasks from the top, and pinned to the bottom what
--- else the user has to know, the commands and Status. The height is given, so the tasks get
--- what is left: when that is short the list around the current one shrinks, and the blank row
--- under it goes. A plan that waits for acceptance is always listed whole, because it is what
--- the user has to read: if it does not fit it scrolls.
--- @return table body, table foot, integer below how many rows there are under Status
local function compose(s, width, rows)
  local status, below = status_rows(s, width, rows)
  local spare = rows - #status
  local details = detail_lines(s)
  -- More rows than usual only when the title, two tasks and the blank row under them stay.
  local most = math.max(1, math.min(COMMAND_ROWS, spare - 1), math.min(MOST_COMMAND_ROWS, spare - #details - 4))
  local commands = command_lines(s, width, most)
  while #details > 0 and spare - #commands <= #details do
    details[#details] = nil
  end
  local room = spare - #commands - #details
  local all = task_lines(s, width)
  if room < 1 then
    -- There is only a row for both, so they are read by scrolling.
    return stack({ commands, all }), status, below
  end
  local gap = {}
  if room > #all or (room < #all and room > 4) then -- not when it is all that is missing
    gap, room = { { "" } }, room - 1
  end
  local foot = stack({ gap, details, commands, status })
  if #all <= room then
    return all, foot, below
  elseif not awaiting(s) then
    return room > 1 and task_lines(s, width, room) or vim.list_slice(task_lines(s, width, 2), 2), foot, below
  end
  all[1] = { " Planned Tasks", "SherpaTitle", string.format("  %d, scroll to see all", #s.plan.steps), "SherpaHint" }
  if room < 2 then
    table.remove(all, 1)
  end
  return all, foot, below
end

--- Give the Overview its share of the sidebar, the Message box the rows of its text, and Chat
--- the rest. Only a very short sidebar gives the Overview more, for the commands and Status.
function M.split()
  if not M.is_open() then
    return
  end
  local height = vim.api.nvim_win_get_height
  local box = box_win()
  local room = height(M.log_win) + (box and height(box) or 0)
  local plan
  if not is_bottom() then
    room = room + height(M.plan_win)
    plan = math.max(math.floor(room * SHARE + 0.5), math.min(MIN_ROWS, room - (box and 5 or 4)), 2)
    room = room - plan
  end
  -- With its title and its border. There is no room for the border below when it gets two rows.
  local rows = box and (room < 7 and 2 or math.max(3, math.min(M.message.rows + 2, math.floor(room / 2))))
  local function fits()
    return (not plan or height(M.plan_win) == plan) and (not box or height(box) == rows)
  end
  if fits() then
    return
  end
  local was = M.rendering
  M.rendering = true
  -- The log changes height with it: a reader who scrolled back keeps their place.
  local follow = M.following()
  local view = vim.api.nvim_win_call(M.log_win, vim.fn.winsaveview)
  for _ = 1, 3 do
    -- Neovim takes the rows of one window from another, so one round may not be enough.
    pcall(vim.api.nvim_win_set_height, M.log_win, room - (rows or 0))
    if box then
      pcall(vim.api.nvim_win_set_height, box, rows)
    end
    if plan then
      pcall(vim.api.nvim_win_set_height, M.plan_win, plan)
    end
    if fits() then
      break
    end
  end
  if M.loading then
    M.show_loading() -- it has fewer rows in a short window
  end
  if follow then
    M.to_tail()
  else
    vim.api.nvim_win_call(M.log_win, function()
      vim.fn.winrestview(view)
    end)
  end
  M.rendering = was
end

--- True when there is room for a blank row between the title and the text.
function M.has_gap(win)
  return not valid_win(win) or vim.api.nvim_win_get_height(win) >= (win == M.plan_win and GAP_ROWS or MIN_ROWS)
end

function M.close_pins()
  local pins = M.pins
  M.pins = {}
  for _, win in pairs(pins) do
    if valid_win(win) then
      pcall(vim.api.nvim_win_close, win, true)
    end
  end
end

--- Put a part of `buf` over a section, where it does not scroll. It cannot be entered, and the
--- mouse goes through to the window below.
--- @param at table|nil { rows, anchor, row, col, width }. Without it there is nothing to show.
local function pin(name, buf, win, section, at)
  local old = M.pins[name]
  if not at or at.rows == 0 or not M.is_open() or not valid_win(win) or vim.api.nvim_win_get_buf(win) ~= section then
    if valid_win(old) then
      pcall(vim.api.nvim_win_close, old, true)
    end
    M.pins[name] = nil
    return
  end
  local cfg = {
    relative = "win",
    win = win,
    anchor = at.anchor or "NW",
    row = at.row or 0, -- the title does not count
    col = at.col or 0, -- with the edge: a line that is cut at the top has a "<<<" there
    width = at.width or vim.api.nvim_win_get_width(win),
    height = at.rows,
    focusable = false,
    zindex = 20, -- below every dialog and menu
  }
  if vim.fn.has("nvim-0.12") == 0 then
    -- Before that a window that moved takes these along one redraw later, so they are placed
    -- on the screen instead.
    local pos = vim.api.nvim_win_get_position(win)
    cfg.relative, cfg.win = "editor", nil
    cfg.row, cfg.col = cfg.row + pos[1] + 1, cfg.col + pos[2]
  end
  if valid_win(old) then
    local now = vim.api.nvim_win_get_config(old)
    for key, value in pairs(cfg) do
      if now[key] ~= value then
        vim.api.nvim_win_set_config(old, cfg)
        break
      end
    end
    return
  end
  local opts = vim.tbl_extend("error", cfg, { style = "minimal", border = "none", noautocmd = true })
  local ok, new = pcall(vim.api.nvim_open_win, buf, false, opts)
  M.pins[name] = ok and new or nil
  if ok then
    local wo = setlocal(new)
    wo.wrap = false
    wo.winblend = 0
  end
end

function M.place_pins()
  local function inner(win)
    return valid_win(win) and vim.api.nvim_win_get_height(win) - 1 or 0
  end
  pin("foot", M.foot_buf, M.plan_win, M.plan_buf, { rows = M.foot, anchor = "SW", row = inner(M.plan_win) })
  pin("plan_gap", M.gap_buf, M.plan_win, M.plan_buf, M.has_gap(M.plan_win) and { rows = 1 } or nil)
  pin("log_gap", M.gap_buf, M.log_win, M.log_buf, M.has_gap(M.log_win) and not M.tall and { rows = 1 } or nil)
  local win = box_win()
  local buf, rows = win and M.message.buf, inner(win)
  local foot = rows >= 2 and 1 or 0
  pin("box_left", M.box_bufs.box_left, win, buf, win and { rows = rows - foot, width = BOX_SIDE })
  pin("box_right", M.box_bufs.box_right, win, buf, win and { rows = rows - foot, width = 2, col = vim.api.nvim_win_get_width(win) - 2 })
  pin("box_foot", M.box_bufs.box_foot, win, buf, { rows = foot, anchor = "SW", row = rows })
end

-- Message box ------------------------------------------------------------------

--- Have a Message box in the sidebar from now on, or none.
--- @param message table|nil { buf, about, rows, draw }: the buffer, what the message is about,
--- and how many rows of text there are. draw(width, span) wraps the text to `width` cells in
--- rows of `span` cells, and returns the rows of every line.
function M.use_message(message)
  M.message = message
  if message then
    message.rows = BOX_ROWS
  end
end

--- Fit the Message box to its text, and everything else to that.
function M.fit()
  local win = box_win()
  if win then
    local span = math.max(1, vim.api.nvim_win_get_width(win) - BOX_SIDE)
    local lines = M.message.draw(math.max(1, span - BOX_SIDE), span)
    local total = 0
    for _, rows in ipairs(lines) do
      total = total + #rows
    end
    M.message.lines, M.message.total, M.message.span = lines, total, span
    M.message.rows = math.max(BOX_ROWS, math.min(total, BOX_MAX))
  end
  if not M.is_open() then
    return
  end
  M.split()
  M.place_pins()
  M.paint()
  M.settle_message()
end

--- Keep the text of the Message box in view and its cursor off the border below.
--- @param scrolled boolean|nil the text was scrolled: the cursor goes along with it
function M.settle_message(scrolled)
  local win = box_win()
  if not win or not M.message.lines then
    return
  end
  local lines, span = M.message.lines, M.message.span
  local room = vim.api.nvim_win_get_height(win) - 1
  room = math.max(1, valid_win(M.pins.box_foot) and room - 1 or room)
  vim.api.nvim_win_call(win, function()
    local row = vim.fn.winline() -- first, because it can scroll
    local view = vim.fn.winsaveview()
    local top = math.floor(view.skipcol / span)
    for i = 1, math.min(view.topline - 1, #lines) do
      top = top + #lines[i]
    end
    --- The line and its row at a row of the whole text, both counted from 1.
    local function at(n)
      for i, rows in ipairs(lines) do
        if n < #rows then
          return i, n + 1
        end
        n = n - #rows
      end
      return #lines, #lines[#lines]
    end
    local want = math.max(0, math.min(top, M.message.total - room))
    if row > room and scrolled then
      local lnum, r = at(want + room - 1)
      vim.api.nvim_win_set_cursor(win, { lnum, lines[lnum][r][1] })
    elseif top + row - want > room then
      want = top + row - room
    end
    if want ~= top then
      local lnum, r = at(want)
      vim.fn.winrestview({ topline = lnum, skipcol = (r - 1) * span })
    end
  end)
end

-- What is opened in the sidebar ---------------------------------------------------
-- The sections are ordinary windows, so a picker or a command can show a file in one of them. It
-- takes the first window it finds when there is no file in view, as over a dashboard. The option
-- 'winfixbuf' would only make that an error, and the file would not be opened at all. So it
-- goes to the code, as soon as whoever opened it is done, and the section gets its buffer back.

--- Show the buffer that was opened in `win` in the code.
--- @return boolean done
local function to_code(win)
  local buf, at = vim.api.nvim_win_get_buf(win), vim.api.nvim_win_get_cursor(win)
  local focused = vim.api.nvim_get_current_win() == win
  local ok, code = pcall(nav.editor_win, buf)
  if not ok then
    return false
  end
  -- In a window that has it already the cursor only moves when a line was asked for, and not to
  -- where Neovim puts it by itself.
  local default = vim.api.nvim_win_call(win == M.plan_win and M.log_win or M.plan_win, function()
    return vim.fn.getbufinfo(buf)[1].lnum
  end)
  local there = vim.api.nvim_win_get_buf(code) == buf
  if not there and not pcall(vim.api.nvim_win_set_buf, code, buf) then
    return false
  end
  if not there or (at[1] ~= 1 and at[1] ~= default) then
    pcall(vim.api.nvim_win_set_cursor, code, at)
  end
  if focused then
    vim.api.nvim_set_current_win(code)
    if vim.api.nvim_get_mode().mode:find("^[iR]") then
      vim.cmd.stopinsert() -- what was typed was a message
    end
  end
  return true
end

--- Move a window that was split off from a section next to the code.
local function move_stray(win)
  local width = M.strays[win]
  local list = vim.bo[vim.api.nvim_win_get_buf(win)].buftype == "quickfix"
  local height = vim.api.nvim_win_get_height(win)
  local by = nav.work_win()
  if by then
    local parent
    local function find(node)
      for _, n in ipairs(node[1] ~= "leaf" and node[2] or {}) do
        if n[1] == "leaf" and n[2] == win then
          parent = node[1]
        end
        find(n)
      end
    end
    find(vim.fn.winlayout(vim.api.nvim_tabpage_get_number(vim.api.nvim_win_get_tabpage(win))))
    local vertical = parent == "row"
    vim.fn.win_splitmove(win, by, { vertical = vertical, rightbelow = list or (vertical and vim.o.splitright) or (not vertical and vim.o.splitbelow) })
    -- Those were of the section.
    setlocal(win).winfixwidth = false
    setlocal(win).winfixheight = list
    if list then
      pcall(vim.api.nvim_win_set_height, win, height)
    end
  elseif to_code(win) then
    vim.api.nvim_win_close(win, true)
  end
  M.strays[win] = nil
  M.width = width or nil
end

--- What is shown in a section and does not belong there, and what was split off from one.
--- In another tab they stay until the user is there.
--- @return table[] sections, integer[] strays
local function intruders()
  local taken, strays = {}, {}
  if M.is_open() and vim.api.nvim_win_get_tabpage(M.log_win) == vim.api.nvim_get_current_tabpage() then
    for _, s in ipairs(sections()) do
      if valid_win(s[1]) and valid_buf(s[2]) and vim.api.nvim_win_get_buf(s[1]) ~= s[2] then
        taken[#taken + 1] = s
      end
    end
    for win in pairs(M.strays) do
      if not valid_win(win) then
        M.strays[win] = nil
      elseif not nav.is_sherpa_buf(vim.api.nvim_win_get_buf(win)) then
        strays[#strays + 1] = win
      end
    end
  end
  return taken, strays
end

local function put_back(taken, strays)
  local width, moved = vim.api.nvim_win_get_width(M.log_win), false
  for _, win in ipairs(strays) do
    if in_column(win) then
      move_stray(win)
      moved = true
    else
      M.strays[win] = nil -- it was moved
    end
  end
  for _, s in ipairs(taken) do
    local win, buf = s[1], vim.api.nvim_win_get_buf(s[1])
    -- First where it goes to: some buffers are wiped as soon as no window has them.
    local ok = nav.is_sherpa_buf(buf) or to_code(win)
    vim.api.nvim_win_set_buf(win, s[2])
    if not ok then
      util.notify("Agent: there is no room to show " .. vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ":t"), vim.log.levels.WARN)
    end
    style(win, win ~= M.plan_win)
    if win == M.log_win then
      if M.view and M.view.lnum < vim.api.nvim_buf_line_count(M.log_buf) then
        restore()
      else
        M.to_tail()
      end
    end
  end
  -- A new window for the code took its room from the sidebar.
  if is_bottom() then
    vim.api.nvim_win_set_height(M.plan_win, M.last_height)
  elseif moved or vim.api.nvim_win_get_width(M.log_win) ~= width then
    vim.api.nvim_win_set_width(M.log_win, (moved or width >= vim.o.columns) and sidebar_width() or width)
  end
end

--- Give every section its own buffer again, and what was opened there a window in the code.
function M.put_back()
  local taken, strays = intruders()
  if M.moving or #taken + #strays == 0 then
    return
  end
  M.moving = true
  local ok, err = xpcall(put_back, debug.traceback, taken, strays)
  M.moving = false
  if not ok then
    error(err, 0)
  end
  M.layout()
  M.fit()
  if M.last then
    M.render(M.last)
  end
end

--- See to it that what was opened in the sidebar gets to the code.
function M.look_after()
  local taken, strays = intruders()
  if not M.looking and #taken + #strays > 0 then
    M.looking = true
    vim.schedule(function()
      M.looking = false
      M.put_back()
    end)
  end
end

--- Go to the Message box, and open it when it is not there.
--- @return boolean whether there is one
function M.focus_message()
  if M.is_open() then
    vim.api.nvim_set_current_tabpage(vim.api.nvim_win_get_tabpage(M.log_win))
  end
  M.put_back()
  M.open()
  local win = box_win()
  if win then
    vim.api.nvim_set_current_win(win)
  end
  return win ~= nil
end

--- The first line with text. Above it is the empty one that the blank row covers.
local function first_line(buf)
  local covered = buf == M.log_buf or (buf == M.plan_buf and M.has_gap(M.plan_win))
  return covered and vim.api.nvim_buf_line_count(buf) > 1 and 2 or 1
end

--- Move the cursor of the current window by displayed rows.
--- @param settled boolean|nil leave the view as it is
function M.move(by, settled)
  local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
  local wrapped = vim.wo[win].wrap
  if wrapped and (buf ~= M.log_buf or vim.api.nvim_win_get_width(win) - EDGE ~= M.text_width) then
    -- A copy of the log at another width: only Neovim knows its rows.
    return vim.cmd("normal! " .. math.abs(by) .. (by > 0 and "gj" or "gk"))
  end
  motion.move(by, wrapped and log_rows or function(lnum)
    local line = vim.api.nvim_buf_get_lines(buf, lnum - 1, lnum, false)[1]
    return { { 0, #line, 0 }, width = 0, indent = 0, lead = 0, tabstop = vim.bo[buf].tabstop }
  end, first_line(buf))
  if not settled and (win == M.log_win or win == M.plan_win) then
    M.settle(win, true)
  end
end

local function scroll_row(down)
  vim.cmd("normal! " .. (down and "\5" or "\25"))
end

--- The separator between two messages that is right next to the blank row at a border of
--- Chat, so that there seem to be two blank rows. Below the text that is the row under Chat.
--- The one at the top comes first.
--- @param rows integer the height of the text, with both blank rows
--- @return integer|nil line, boolean at_top
local function doubled(view, rows)
  local row, last = -math.floor(view.skipcol / M.text_width), vim.api.nvim_buf_line_count(M.log_buf)
  for lnum = view.topline, last - 1 do
    row = row + #log_rows(lnum) -- where this line ends
    if row >= rows then
      return nil, false
    elseif row == 2 or row == rows - 1 then
      local text = vim.api.nvim_buf_get_lines(M.log_buf, lnum - 1, lnum, false)[1]
      if text == "" and not (M.drawn[lnum] or {}).rule then
        return lnum, row == 2
      end
    end
  end
  return nil, false
end

--- Bring a section in order after its cursor moved or it was scrolled: the cursor is on
--- text and not under a pinned row, and there is one blank row at a border, not two.
--- Neovim always shows a line that is taller than the window from its first row, so there
--- is no blank row over that one: it could not be read.
--- @param moved boolean scroll for the cursor. Otherwise the cursor goes along with a scroll.
function M.settle(win, moved)
  local log = win == M.log_win
  local buf = log and M.log_buf or M.plan_buf
  if not valid_win(win) or not (log or win == M.plan_win) or vim.api.nvim_win_get_buf(win) ~= buf then
    return
  end
  vim.api.nvim_win_call(win, function()
    local first = first_line(buf)
    if win == vim.api.nvim_get_current_win() and vim.fn.line(".") >= first and vim.fn.line("v") < first and selecting() then
      vim.cmd("normal! o")
      vim.api.nvim_win_set_cursor(win, { first, 0 })
      vim.cmd("normal! o")
    end
    if vim.fn.line(".") < first then
      vim.api.nvim_win_set_cursor(win, { first, 0 })
    end

    local gap = M.has_gap(win) and 1 or 0
    local rows = vim.api.nvim_win_get_height(win) - 1
    local bottom = rows - (log and 0 or M.foot)
    local function top_of()
      local v = vim.fn.winsaveview()
      return v.topline, v.skipcol, v
    end
    local function is_tall()
      local line, skip = top_of()
      return log and line > 1 and skip == 0 and #log_rows(line) >= rows
    end
    local function at_top()
      local line, skip = top_of()
      return (line == 1 and skip == 0) or is_tall()
    end
    local function push()
      local row = vim.fn.winline()
      local by = row > bottom and bottom - row or (row <= gap and not at_top()) and gap + 1 - row or 0
      if by ~= 0 then
        M.move(by, true)
      end
      -- There is no row further down at the end of the text: it has to stay in view.
      if vim.fn.winline() <= gap and not at_top() then
        scroll_row(false)
      end
    end

    local limit = bottom -- the lowest row the cursor may be on
    if moved then
      if log and vim.fn.line(".") == vim.fn.line("$") then
        -- The end of the log is in view as a whole, with the loading bar, if it fits.
        local wrapped, col, below = log_rows(vim.fn.line(".")), vim.fn.col(".") - 1, 0
        for _, r in ipairs(wrapped) do
          below = below + (r[1] > col and 1 or 0)
        end
        if below == 0 or #wrapped + (M.loading or 0) <= bottom - gap then
          limit = math.max(limit - below - (M.loading or 0), gap + 1)
        end
      end
      for _ = 1, vim.fn.winline() - limit do
        scroll_row(true)
      end
      for _ = vim.fn.winline(), gap do
        if not at_top() then
          scroll_row(false)
        end
      end
    else
      push()
    end

    local old = M.tops[win]
    local line, skip, view = top_of()
    if log and gap == 1 and not (old and old[1] == line and old[2] == skip) then
      local up = old and (line < old[1] or (line == old[1] and skip < old[2]))
      local turned = false
      for _ = 1, 6 do
        local blank, high = doubled(view, rows + 1)
        -- A cursor on the separator stays there.
        if not blank or (vim.fn.line(".") == blank and not (up and high)) then
          break
        end
        if moved and vim.fn.winline() == (up and limit or gap + 1) then
          -- The cursor that this scroll was for would go out of view.
          if turned then
            break
          end
          up, turned = not up, true
        end
        scroll_row(not up)
        line, skip, view = top_of()
      end
      if not moved then
        push()
      end
    end
    line, skip = top_of()
    M.tops[win] = { line, skip }
    if log and M.tall ~= is_tall() then
      M.tall = not M.tall
      M.place_pins()
      M.paint()
    end
    if not moved then
      M.pushed[win] = vim.api.nvim_win_get_cursor(win)
    end
  end)
  if log then
    remember()
  end
end

--- The event for a cursor that went along with a scroll only comes with the next key.
function M.cursor_moved()
  local win = vim.api.nvim_get_current_win()
  local pushed = M.pushed[win]
  M.pushed[win] = nil
  M.settle(win, not vim.deep_equal(pushed, vim.api.nvim_win_get_cursor(win)))
end

--- @return boolean changed
local function draw(buf, lines, width)
  local text = {}
  for i, l in ipairs(lines) do
    text[i] = trunc(l[1] .. (l[3] or ""), width)
  end
  if #text == 0 then
    text[1] = ""
  end
  local changed = not vim.deep_equal(text, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
  if changed then
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, text)
    vim.bo[buf].modifiable = false
  end
  vim.api.nvim_buf_clear_namespace(buf, M.ns, 0, -1)
  for i, l in ipairs(lines) do
    local mid, last = math.min(#l[1], #text[i]), #text[i]
    if l[2] then
      vim.api.nvim_buf_set_extmark(buf, M.ns, i - 1, 0, { end_col = mid, hl_group = l[2] })
    end
    if l[4] and mid < last then
      vim.api.nvim_buf_set_extmark(buf, M.ns, i - 1, mid, { end_col = last, hl_group = l[4] })
    end
  end
  return changed
end

function M.render(s)
  ensure_bufs()
  M.last = s
  M.look_after() -- also after a command that ran without events
  local typing = M.typing_mode()
  if M.typing ~= typing then
    M.typing = typing
    M.fit() -- the empty Message box says something else
  end
  M.split()
  local open = M.is_open()
  local p = config.options.panel
  local width = open and vim.api.nvim_win_get_width(M.plan_win) or (is_bottom() and p.plan_width or sidebar_width())
  local rows = open and vim.api.nvim_win_get_height(M.plan_win) - 1 or math.huge
  width = width - EDGE

  local gap = M.has_gap(M.plan_win)
  local body, foot, below = compose(s, width, gap and rows - 1 or rows)
  if is_bottom() then
    body = stack({ body, decision_lines(s, width) }, true)
  end
  if gap then
    table.insert(body, 1, { "" })
  end
  local resized = M.foot ~= #foot
  M.foot, M.status_row = #foot, #foot - below
  draw(M.foot_buf, foot, width)
  -- Not under a selection: that would change what is selected. It is drawn when that ends.
  M.held = open and vim.api.nvim_get_current_win() == M.plan_win and selecting() or nil
  local changed = not M.held and draw(M.plan_buf, body, width)
  M.place_pins()
  M.paint()
  if open and not M.held and vim.api.nvim_win_get_buf(M.plan_win) == M.plan_buf then
    if #body <= rows - #foot then
      -- It all fits: do not stay scrolled from when it did not.
      vim.api.nvim_win_call(M.plan_win, function()
        vim.fn.winrestview({ topline = 1 })
      end)
    elseif changed and vim.api.nvim_get_current_win() ~= M.plan_win then
      pcall(vim.api.nvim_win_set_cursor, M.plan_win, { math.min(gap and 2 or 1, #body), 0 })
    elseif resized then
      M.settle(M.plan_win, true) -- the cursor may be under the commands now
    end
  end

  if s.busy then
    M.start_timer(s)
  else
    M.stop_timer()
  end
end

--- Animate the loading bar and count the seconds in Status. The timer ends itself when
--- the turn is over, whatever ended it.
function M.start_timer(s)
  if M.timer then
    return
  end
  M.frame = 0
  M.show_loading()
  M.show_latest()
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
