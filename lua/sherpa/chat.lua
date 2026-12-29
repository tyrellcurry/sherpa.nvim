--- The Message box between Chat and the Overview. The first message of a session is its goal,
--- every later one is chat. The box is an ordinary window with an ordinary buffer: it is there
--- as long as the sidebar is, and nothing but sending it takes the text away.
local input = require("sherpa.input")
local nav = require("sherpa.nav")
local panel = require("sherpa.panel")
local wrap = require("sherpa.wrap")

local M = {}

local WRITE = "Press 'i' to write"

M.ns = vim.api.nvim_create_namespace("sherpa_chat")
M.sent = {} -- messages of this session, for <C-p> and <C-n>
M.context = nil -- what the next message is about, see init.context

local session -- the session the box belongs to
local at, draft -- the recalled message, and what was typed before it
local attached -- the lines that stay with the draft
local selection -- the lines that are selected in the code right now. They go before `attached`
local ended = false -- the selection is over, and where the user goes says what it was for
local typed_ns = vim.api.nvim_create_namespace("sherpa_typed")
local AUGROUP = "SherpaChat"

local function lines()
  if not (M.buf and vim.api.nvim_buf_is_valid(M.buf)) then
    return { "" }
  end
  return vim.api.nvim_buf_get_lines(M.buf, 0, -1, false)
end

--- What is typed and not sent, also while the sidebar is hidden.
function M.text()
  return vim.trim(table.concat(lines(), "\n"))
end

--- "Lines 3-5". From the lines that are sent, so not of a selection that was too long.
function M.where(ctx)
  if ctx.start_line == ctx.end_line then
    return "Line " .. ctx.start_line
  end
  return string.format("Lines %d-%d", ctx.start_line, ctx.end_line)
end

--- What an empty box says: what a message is for now, and in Normal mode how to write one.
--- @return string[] rows that fit in `width` cells
local function placeholder(width)
  local text = session and session:invites() or ""
  local write = panel.typing_mode() == "normal"
  local both = text .. ". " .. WRITE
  if write and vim.api.nvim_strwidth(both) <= width then
    return { both }
  end
  local rows = {}
  for word in text:gmatch("%S+") do
    local row = rows[#rows] and rows[#rows] .. " " .. word
    local fits = row and vim.api.nvim_strwidth(row) <= width
    rows[fits and #rows or #rows + 1] = fits and row or word
  end
  rows[#rows + 1] = write and WRITE or nil
  return vim.tbl_map(function(row)
    return vim.fn.strcharpart(row, 0, width)
  end, rows)
end

--- Wrap the text in front of the border at the right, which is drawn over the window. The
--- window can only wrap at its own edge, so the cells up to there are filled. That is only
--- drawn: the text has no line breaks but those that were typed.
--- @param width integer cells for the text
--- @param span integer cells in a row of the window
--- @return table the rows of every line, see wrap.rows
local function draw(width, span)
  vim.api.nvim_buf_clear_namespace(M.buf, M.ns, 0, -1)
  local all = lines()
  if #all == 1 and all[1] == "" then
    local rows = placeholder(width)
    vim.api.nvim_buf_set_extmark(M.buf, M.ns, 0, 0, {
      virt_text = { { rows[1], "SherpaHint" } },
      virt_text_pos = "overlay",
      virt_lines = vim.tbl_map(function(row)
        return { { row, "SherpaHint" } }
      end, vim.list_slice(rows, 2)),
    })
  end
  local out = {}
  for i, line in ipairs(all) do
    local rows = wrap.rows(line, width, 0, vim.bo[M.buf].tabstop, 0, span)
    for r = 1, #rows - 1 do
      vim.api.nvim_buf_set_extmark(M.buf, M.ns, i - 1, rows[r][2], {
        virt_text = { { string.rep(" ", rows[r][3] + span - width) } },
        virt_text_pos = "inline",
        right_gravity = false, -- typing there goes on in the row below
      })
    end
    out[i] = rows
  end
  return out
end

local function set_text(text)
  vim.api.nvim_buf_set_lines(M.buf, 0, -1, false, vim.split(text, "\n", { plain = true }))
  local now = lines()
  for _, win in ipairs(vim.fn.win_findbuf(M.buf)) do
    vim.api.nvim_win_set_cursor(win, { #now, #now[#now] })
  end
  panel.fit()
end

--- Send what is in the box. The cursor stays there, in Normal mode: what comes next is often
--- a key of the session and not another message.
local function submit()
  local s, text, ctx = session, M.text(), M.context
  if text == "" or not s then
    return
  elseif not s:can_send() then
    return -- it says why, and the text stays
  end
  M.sent[#M.sent + 1] = text
  at, draft = nil, nil
  M.attach(nil)
  set_text("")
  vim.cmd.stopinsert()
  s:send(text, ctx)
end

--- Bring back an earlier message, or what was typed before that.
local function recall(by)
  if #M.sent == 0 then
    return
  end
  if not at then
    at, draft = #M.sent + 1, table.concat(lines(), "\n")
  end
  at = math.max(1, math.min(#M.sent + 1, at + by))
  set_text(M.sent[at] or draft)
end

--- Open the agent settings from any window, and come back to it as it was.
function M.settings()
  local s = session
  if not s or vim.b.sherpa_dialog then
    return
  end
  local win = vim.api.nvim_get_current_win()
  local cursor = vim.api.nvim_win_get_cursor(win)
  local typing = vim.api.nvim_get_mode().mode:find("^i") ~= nil
  local function open()
    input.settings(s.agent, { running = s.state ~= "new" }, function(sel, left)
      s:use(sel)
      if left or s.closed or not vim.api.nvim_win_is_valid(win) then
        return
      end
      vim.api.nvim_set_current_win(win)
      if typing then
        vim.cmd.startinsert({ bang = cursor[2] >= #vim.api.nvim_get_current_line() })
        pcall(vim.api.nvim_win_set_cursor, win, cursor) -- leaving Insert mode moved it
      end
    end)
  end
  if not typing then
    return open()
  end
  vim.cmd.stopinsert()
  vim.schedule(open)
end

local function make_buf()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.b[buf].sherpa = true
  vim.b[buf].sherpa_chat = true
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "sherpa_prompt"
  vim.bo[buf].autoindent = false
  vim.bo[buf].textwidth = 0
  pcall(vim.api.nvim_buf_set_name, buf, "sherpa://message")
  input.no_completion(buf)
  local function map(mode, lhs, rhs, desc)
    vim.keymap.set(mode, lhs, rhs, { buffer = buf, nowait = true, desc = "Agent: " .. desc })
  end
  map({ "n", "i" }, "<CR>", submit, "send the message")
  map({ "n", "i" }, "<C-s>", submit, "send the message")
  map("i", "<C-j>", "<CR>", "new line")
  map("i", "<C-p>", function()
    recall(-1)
  end, "earlier message")
  map("i", "<C-n>", function()
    recall(1)
  end, "later message")
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "TextChangedP" }, { buffer = buf, callback = panel.fit })
  vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI" }, {
    buffer = buf,
    callback = function()
      panel.settle_message()
    end,
  })
  return buf
end

--- Have the title say what the next message is about. While lines are attached a key takes
--- them off, and otherwise it is not mapped.
local function show()
  M.context = selection or attached
  if not panel.message then
    return
  end
  local about = M.context and M.where(M.context)
  if panel.message.about == about then
    return
  end
  panel.message.about = about
  if about then
    vim.keymap.set("i", "<C-x>", function()
      M.attach(nil)
    end, { buffer = M.buf, nowait = true, desc = "Agent: write about no lines" })
  else
    pcall(vim.keymap.del, "i", "<C-x>", { buffer = M.buf })
  end
  panel.paint_message()
end

--- Say what the message is about.
--- @param ctx table|nil
--- @param selected boolean|nil whether that is a selection, which stays with the text
function M.attach(ctx, selected)
  attached, selection, ended = ctx, nil, false
  vim.on_key(nil, typed_ns)
  if ctx then
    ctx.selected = selected
  end
  show()
end

--- A selection that is over goes with the user into the sidebar. Anywhere else it was for
--- something else, and the message is about what it was about before.
local function settle()
  if not ended then
    return
  end
  if selection and panel.in_sidebar() then
    attached = selection
  end
  selection, ended = nil, false
  vim.on_key(nil, typed_ns)
  show()
end

--- Follow what is selected in the code.
local function track()
  local now = require("sherpa").selection()
  if now then
    now.selected = true
    if not selection then
      -- Going to another window ends a selection as <Esc> does. The next key tells them apart,
      -- also one that was typed ahead, when nothing scheduled runs in between.
      vim.on_key(function(_, typed)
        if typed ~= "" then
          settle()
        end
      end, typed_ns)
    end
    selection, ended = now, false
    show()
  elseif selection and not ended and vim.api.nvim_get_mode().mode ~= "c" then
    ended = true -- not by a search, which goes on with it
    vim.schedule(settle)
  end
end

--- Back in a file with nothing written: the lines were not needed after all.
local function let_go()
  local win = vim.api.nvim_get_current_win()
  if attached and M.text() == "" and nav.is_code_win(win) and vim.bo.buftype == "" then
    attached = nil
    show()
  end
end

local function watch()
  local group = vim.api.nvim_create_augroup(AUGROUP, { clear = true })
  vim.api.nvim_create_autocmd({ "ModeChanged", "CursorMoved", "TextChanged" }, { group = group, callback = track })
  vim.api.nvim_create_autocmd("WinEnter", {
    group = group,
    callback = function()
      track()
      settle()
      vim.schedule(let_go) -- not when the focus only passes by, as when a dialog is closed
    end,
  })
end

--- Give a new session its box. It is shown when the sidebar is opened.
function M.start(s)
  M.reset()
  session = s
  M.buf = make_buf()
  panel.use_message({ buf = M.buf, draw = draw })
  watch()
end

--- The session went on: the empty box says what a message is for now.
function M.refresh()
  if M.text() == "" then
    panel.fit()
  end
end

--- Go to the box to write.
--- @param ctx table|nil what the message is about
--- @param selected boolean|nil whether that is a selection
function M.open(ctx, selected)
  if not panel.focus_message() then
    return false
  end
  -- A selection that a draft is about is only replaced by another selection.
  if ctx and (selected or M.text() == "" or not (attached and attached.selected)) then
    M.attach(ctx, selected)
  end
  vim.cmd.startinsert({ bang = vim.api.nvim_win_get_cursor(0)[2] >= #vim.api.nvim_get_current_line() - 1 })
  return true
end

--- Go to the box and leave everything in it as it is: the text, the cursor and, when the cursor
--- is there already, the mode.
function M.focus()
  if panel.typing_mode() then
    return true
  end
  local typing = vim.api.nvim_get_mode().mode:find("^[iR]")
  if not panel.focus_message() then
    return false
  end
  if typing then
    local win = vim.api.nvim_get_current_win()
    local cursor = vim.api.nvim_win_get_cursor(win)
    vim.cmd.stopinsert()
    -- Leaving Insert mode moves the cursor back by one, also when it is in another window by then.
    vim.schedule(function()
      if vim.api.nvim_get_current_win() == win and vim.api.nvim_get_mode().mode == "n" then
        pcall(vim.api.nvim_win_set_cursor, win, cursor)
      end
    end)
  end
  return true
end

--- Put a text in the box that could not be sent, below a draft that is there already.
--- @param ctx table|nil the selection it is about
function M.keep(text, ctx)
  local old = M.text()
  set_text(old == "" and text or old .. "\n" .. text)
  M.open(ctx, ctx ~= nil)
end

--- Forget everything about the last session. The sidebar is closed before that.
function M.reset()
  pcall(vim.api.nvim_del_augroup_by_name, AUGROUP)
  vim.on_key(nil, typed_ns)
  session, at, draft = nil, nil, nil
  attached, selection, ended = nil, nil, false
  M.context, M.sent = nil, {}
  panel.use_message(nil)
  if M.buf and vim.api.nvim_buf_is_valid(M.buf) then
    vim.api.nvim_buf_delete(M.buf, { force = true })
  end
  M.buf = nil
end

return M
