--- The message box at the bottom of Comms. The first message of a session is its goal, every
--- later one is chat. The box grows with its text up to a limit, and it goes away when the
--- message is sent. Closing it in any other way keeps the text for the next time.
local input = require("sherpa.input")
local panel = require("sherpa.panel")

local M = {}

M.ns = vim.api.nvim_create_namespace("sherpa_chat")
M.sent = {} -- messages of this session, for <C-p> and <C-n>
M.context = nil -- what the message is about, see init.context
M.MAX_ROWS = 8

local session -- the session the box belongs to
local from -- the window it was opened from
local at, draft -- the recalled message, and what was typed before it

local function valid(win)
  return win ~= nil and vim.api.nvim_win_is_valid(win)
end

local function lines()
  if not (M.buf and vim.api.nvim_buf_is_valid(M.buf)) then
    return { "" }
  end
  return vim.api.nvim_buf_get_lines(M.buf, 0, -1, false)
end

--- What is typed and not sent, also while the box is closed.
function M.text()
  return vim.trim(table.concat(lines(), "\n"))
end

function M.is_open()
  return valid(panel.pins.input)
end

function M.is_focused()
  return M.is_open() and vim.api.nvim_get_current_win() == panel.pins.input
end

--- "calc.lua:3-5"
function M.where(ctx)
  local where = (ctx.file and vim.fs.basename(ctx.file) or "buffer") .. ":" .. ctx.start_line
  return ctx.end_line ~= ctx.start_line and (where .. "-" .. ctx.end_line) or where
end

--- Fit the box to its text.
local function resize()
  if not M.is_open() then
    return
  end
  local win = panel.pins.input
  local rows = math.min(vim.api.nvim_win_text_height(win, {}).all, M.MAX_ROWS)
  panel.dock(M.buf, rows, M.context and M.where(M.context))
  -- All of it is in view as long as it fits.
  if vim.api.nvim_win_text_height(win, {}).all < vim.api.nvim_win_get_height(win) then
    vim.api.nvim_win_call(win, function()
      vim.fn.winrestview({ topline = 1, skipcol = 0 })
    end)
  end
end

local function placeholder()
  vim.api.nvim_buf_clear_namespace(M.buf, M.ns, 0, -1)
  local now = lines()
  if #now == 1 and now[1] == "" then
    local text = session and session.state == "new" and "Your goal. <Tab> for the agent settings" or "Ask, or say what to change"
    vim.api.nvim_buf_set_extmark(M.buf, M.ns, 0, 0, { virt_text = { { text, "SherpaHint" } }, virt_text_pos = "overlay" })
  end
end

local function set_text(text)
  vim.api.nvim_buf_set_lines(M.buf, 0, -1, false, vim.split(text, "\n", { plain = true }))
  placeholder()
  resize()
  if M.is_open() then
    local now = lines()
    vim.api.nvim_win_set_cursor(panel.pins.input, { #now, #now[#now] })
  end
end

--- Close the box and keep what is in it.
--- @param to integer|nil the window to go to when the cursor is in the box
function M.close(to)
  if not M.is_open() then
    return
  end
  local focused = M.is_focused()
  if focused then
    vim.cmd.stopinsert()
  end
  local code = panel.code_win()
  to = valid(to) and to or valid(from) and from or code
  local cursor = focused and vim.api.nvim_win_get_cursor(to)
  if focused then
    vim.api.nvim_set_current_win(to)
  end
  panel.undock()
  if focused then
    -- Leaving Insert mode moves the cursor back by one, also when it is in another window by then.
    vim.schedule(function()
      if valid(to) and vim.api.nvim_get_current_win() == to and vim.api.nvim_get_mode().mode == "n" then
        pcall(vim.api.nvim_win_set_cursor, to, cursor)
      end
    end)
  end
end

local function submit()
  local s, text, ctx = session, M.text(), M.context
  if text == "" or not s then
    return
  elseif not s:can_send() then
    return -- it says why, and the text stays
  end
  M.sent[#M.sent + 1] = text
  at, draft, M.context = nil, nil, nil
  set_text("")
  M.close(panel.code_win())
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

local function open_settings()
  local s = session
  if not s or s.state ~= "new" then
    return
  end
  local win = panel.pins.input
  local cursor = vim.api.nvim_win_get_cursor(win)
  local mode = vim.api.nvim_get_mode().mode
  vim.cmd.stopinsert()
  vim.schedule(function()
    input.settings(s.agent, function(sel)
      s:use(sel)
    end, function()
      if s.closed or not M.is_open() then
        return
      end
      vim.api.nvim_set_current_win(win)
      if mode:find("^i") then
        vim.cmd.startinsert({ bang = cursor[2] >= #vim.api.nvim_get_current_line() })
      end
      pcall(vim.api.nvim_win_set_cursor, win, cursor)
    end)
  end)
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
  map({ "n", "i" }, "<Esc>", function()
    M.close()
  end, "close the message box and keep its text")
  map("i", "<C-p>", function()
    recall(-1)
  end, "earlier message")
  map("i", "<C-n>", function()
    recall(1)
  end, "later message")
  map({ "n", "i" }, "<Tab>", function()
    if session and session.state == "new" then
      open_settings()
    elseif vim.api.nvim_get_mode().mode:find("^i") then
      vim.api.nvim_feedkeys("\t", "ni", false) -- before what is typed already
    end
  end, "agent settings, before the first message")
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "TextChangedP" }, {
    buffer = buf,
    callback = function()
      placeholder()
      resize()
    end,
  })
  return buf
end

--- Open the box, or go to it, in Insert mode.
--- @param ctx table|nil what the message is about
--- @param selected boolean|nil whether that is a selection, which stays with the text
function M.open(s, ctx, selected)
  if not (M.buf and vim.api.nvim_buf_is_valid(M.buf)) then
    M.buf = make_buf()
  end
  session = s
  if not M.is_focused() then
    from = vim.api.nvim_get_current_win()
    -- A selection that a draft is about is only replaced by another selection.
    if ctx and (selected or M.text() == "" or not (M.context and M.context.selected)) then
      M.context = ctx
      M.context.selected = selected
    elseif not ctx and M.text() == "" then
      M.context = nil
    end
  end
  panel.open()
  local win = panel.dock(M.buf, 1, M.context and M.where(M.context))
  if not win then
    -- Something else is in the window of Comms.
    panel.close()
    panel.open()
    win = panel.dock(M.buf, 1, M.context and M.where(M.context))
  end
  vim.api.nvim_set_current_win(win)
  placeholder()
  resize()
  local now = lines()
  vim.api.nvim_win_set_cursor(win, { #now, #now[#now] })
  vim.cmd.startinsert({ bang = true })
end

--- Put a text in the box that could not be sent.
function M.keep(s, text)
  M.open(s)
  set_text(text)
end

--- Forget everything about the last session.
function M.reset()
  M.close()
  session, from, at, draft = nil, nil, nil, nil
  M.context, M.sent = nil, {}
  if M.buf and vim.api.nvim_buf_is_valid(M.buf) then
    vim.api.nvim_buf_delete(M.buf, { force = true })
  end
  M.buf = nil
end

return M
