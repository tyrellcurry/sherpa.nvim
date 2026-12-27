--- Bottom panel: plan progress on the left, live activity and conversation on the right.
--- It is opened and updated without ever taking focus.
local config = require("sherpa.config")
local nav = require("sherpa.nav")

local M = {}

M.ns = vim.api.nvim_create_namespace("sherpa_panel")
M.meta = {} -- log line number -> { file = ... }

local ICON = { done = "✓", active = "▶", pending = "○" }
local LOG_HL = {
  activity = "SherpaActivity",
  user = "SherpaUser",
  agent = "SherpaAgent",
  system = "SherpaHint",
  ok = "SherpaOk",
  warn = "WarningMsg",
  error = "ErrorMsg",
}
local LOG_PREFIX = { activity = "  · ", user = "You: ", agent = "Sherpa: ", system = "-- ", ok = "✓ ", warn = "! ", error = "x " }

local function valid_buf(b)
  return b and vim.api.nvim_buf_is_valid(b)
end

local function valid_win(w)
  return w and vim.api.nvim_win_is_valid(w)
end

local function make_buf(name)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.b[buf].sherpa = true
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "sherpa"
  vim.bo[buf].modifiable = false
  pcall(vim.api.nvim_buf_set_name, buf, name)
  vim.keymap.set("n", "q", M.close, { buffer = buf, nowait = true, desc = "Sherpa: hide panel" })
  return buf
end

local function ensure_bufs()
  if not valid_buf(M.plan_buf) then
    M.plan_buf = make_buf("sherpa://plan")
  end
  if not valid_buf(M.log_buf) then
    M.log_buf = make_buf("sherpa://activity")
    M.meta = {}
    vim.keymap.set("n", "<CR>", function()
      local m = M.meta[vim.api.nvim_win_get_cursor(0)[1]]
      if m and m.file and vim.uv.fs_stat(m.file) then
        nav.open_file(m.file, m.line)
      end
    end, { buffer = M.log_buf, nowait = true, desc = "Sherpa: explore the file on this line" })
  end
end

local function style(win, title)
  local wo = vim.wo[win]
  wo.number = false
  wo.relativenumber = false
  wo.signcolumn = "no"
  wo.statuscolumn = ""
  wo.foldcolumn = "0"
  wo.cursorline = false
  wo.list = false
  wo.wrap = true
  wo.linebreak = true
  wo.winfixheight = true
  wo.scrolloff = 0
  wo.fillchars = "eob: "
  wo.winbar = "%#SherpaTitle# " .. title .. " %*"
end

function M.is_open()
  return (valid_win(M.log_win) and valid_win(M.plan_win)) or false
end

function M.open()
  ensure_bufs()
  if M.is_open() then
    return
  end
  M.close()
  local p = config.options.panel
  M.log_win = vim.api.nvim_open_win(M.log_buf, false, { split = "below", win = -1, height = p.height })
  M.plan_win = vim.api.nvim_open_win(M.plan_buf, false, { split = "left", win = M.log_win, width = p.plan_width })
  vim.wo[M.plan_win].winfixwidth = true
  style(M.log_win, "Sherpa activity")
  style(M.plan_win, "Sherpa plan")
  M.scroll_log()
end

function M.close()
  for _, w in ipairs({ M.plan_win, M.log_win }) do
    if valid_win(w) then
      pcall(vim.api.nvim_win_close, w, true)
    end
  end
  M.plan_win, M.log_win = nil, nil
end

function M.toggle()
  if M.is_open() then
    M.close()
  else
    M.open()
  end
end

--- Forget the previous session's log.
function M.reset()
  M.stop_timer()
  for _, b in ipairs({ M.plan_buf, M.log_buf }) do
    if valid_buf(b) then
      vim.bo[b].modifiable = true
      vim.api.nvim_buf_set_lines(b, 0, -1, false, {})
      vim.bo[b].modifiable = false
    end
  end
  M.meta = {}
end

function M.scroll_log()
  if valid_win(M.log_win) and vim.api.nvim_get_current_win() ~= M.log_win then
    local n = vim.api.nvim_buf_line_count(M.log_buf)
    pcall(vim.api.nvim_win_set_cursor, M.log_win, { n, 0 })
  end
end

--- Append an entry to the activity log.
function M.log(kind, text, meta)
  ensure_bufs()
  local buf = M.log_buf
  local lines = vim.split(text, "\n", { plain = true })
  local prefix = LOG_PREFIX[kind] or ""
  local pad = string.rep(" ", vim.fn.strdisplaywidth(prefix))
  for i, l in ipairs(lines) do
    lines[i] = (i == 1 and prefix or pad) .. l
  end
  local count = vim.api.nvim_buf_line_count(buf)
  local empty = count == 1 and vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == ""
  local start = empty and 0 or count
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, start, -1, false, lines)
  vim.bo[buf].modifiable = false
  for i = 0, #lines - 1 do
    vim.api.nvim_buf_set_extmark(buf, M.ns, start + i, 0, { line_hl_group = LOG_HL[kind] })
    if meta then
      M.meta[start + i + 1] = meta
    end
  end
  M.scroll_log()
end

function M.log_lines()
  ensure_bufs()
  return vim.api.nvim_buf_get_lines(M.log_buf, 0, -1, false)
end

function M.plan_lines()
  ensure_bufs()
  return vim.api.nvim_buf_get_lines(M.plan_buf, 0, -1, false)
end

local STATE_TEXT = {
  working = "working",
  plan_review = "waiting for you: review the plan",
  change_review = "waiting for you: review the change",
  decision = "waiting for you: decision needed",
  held = "paused",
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
}

local function hints(s)
  local pre = config.options.mappings and config.options.mappings.prefix or nil
  local function k(key, cmd)
    return pre and (pre .. key) or (":Sherpa " .. cmd)
  end
  if s.busy then
    return { k("x", "cancel") .. " cancel the agent" }
  elseif s.state == "plan_review" then
    return { k("a", "accept") .. " accept plan", k("r", "revise") .. " revise", k("q", "ask") .. " ask" }
  elseif s.state == "change_review" then
    return {
      k("a", "accept") .. " accept   " .. k("q", "ask") .. " ask",
      k("r", "revise") .. " revise   " .. k("e", "edit") .. " edit",
      k("d", "discard") .. " discard  " .. k("p", "replan") .. " replan",
      k("f", "goto") .. " show     " .. k("b", "back") .. " back",
    }
  elseif s.state == "decision" then
    return { k("c", "decide") .. " choose an option" }
  elseif s.state == "held" then
    return { k("n", "next") .. " continue", k("p", "replan") .. " replan", ":Sherpa stop" }
  end
  return {}
end

function M.render(s)
  ensure_bufs()
  local lines, hl = {}, {}
  local function add(text, group)
    lines[#lines + 1] = text
    if group then
      hl[#lines] = group
    end
  end

  if s.busy then
    local secs = math.floor((vim.uv.now() - s.busy.started) / 1000)
    add(string.format("● %s (%ds)", BUSY_TEXT[s.busy.kind] or s.busy.kind, secs), "SherpaBusy")
  else
    add("■ " .. (STATE_TEXT[s.state] or s.state), s.state == "done" and "SherpaOk" or "SherpaWaiting")
  end
  for _, l in ipairs(hints(s)) do
    add("  " .. l, "SherpaHint")
  end
  add("")
  add("Goal: " .. s.goal:gsub("\n", " "))
  if s.plan then
    local done = 0
    for _, st in ipairs(s.plan.steps) do
      if st.status == "done" then
        done = done + 1
      end
    end
    add(string.format("Plan %d/%d%s", done, #s.plan.steps, s.plan.accepted and "" or " (not accepted yet)"), "SherpaTitle")
    for i, st in ipairs(s.plan.steps) do
      add(
        string.format(" %s %d. %s", ICON[st.status] or "○", i, st.title),
        st.status == "done" and "SherpaOk" or (st.status == "active" and "SherpaBusy" or nil)
      )
    end
  else
    add("Plan: not established yet", "SherpaHint")
  end
  if s.proposal then
    add("")
    add("Change under review", "SherpaTitle")
    add(" " .. s.proposal.title)
    add(" " .. s.proposal.rel .. (s.proposal.stale and "  STALE" or ""), s.proposal.stale and "WarningMsg" or "SherpaHint")
  end
  if #s.decisions > 0 then
    add("")
    add("Decisions", "SherpaTitle")
    for _, d in ipairs(s.decisions) do
      add(" • " .. d.question:gsub("\n", " "))
      add("   → " .. d.answer:gsub("\n", " "), "SherpaOk")
    end
  end
  add("")
  add("Follow: " .. (s.follow and "on" or "off (explore)"), "SherpaHint")

  local buf = M.plan_buf
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(buf, M.ns, 0, -1)
  for row, group in pairs(hl) do
    vim.api.nvim_buf_set_extmark(buf, M.ns, row - 1, 0, { line_hl_group = group })
  end

  if s.busy then
    M.start_timer(s)
  else
    M.stop_timer()
  end
end

function M.start_timer(s)
  if M.timer then
    return
  end
  M.timer = vim.uv.new_timer()
  M.timer:start(1000, 1000, function()
    vim.schedule(function()
      if M.timer and s.busy then
        M.render(s)
      else
        M.stop_timer()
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
end

return M
