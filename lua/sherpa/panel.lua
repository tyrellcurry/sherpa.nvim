--- Sherpa sidebar: a compact plan summary with a progress bar on top and the
--- activity log below it. By default it is a full height split on the right, so the
--- code keeps the left side. It is opened and updated without taking focus, and it
--- is made of ordinary windows: move into it, scroll it and resize it like any other.
local config = require("sherpa.config")
local nav = require("sherpa.nav")

local M = {}

M.ns = vim.api.nvim_create_namespace("sherpa_panel")
M.meta = {} -- log line number -> { file = ... }
M.unseen = false

local ICON = { done = "✓", active = "▶", pending = "○" }
local LOG_HL = {
  activity = "SherpaActivity",
  user = "SherpaAgent",
  agent = "SherpaAgent",
  system = "SherpaHint",
  ok = "SherpaOk",
  warn = "WarningMsg",
  error = "ErrorMsg",
  step = "SherpaStep",
}
-- Speakers get their name on its own line with the text indented under it, so long
-- replies wrap in a clean column. The other kinds are single marked lines.
local LOG_LABEL = { user = { "You", "SherpaUser" }, agent = { "Sherpa", "SherpaAgentName" } }
local LOG_PREFIX = { activity = "  · ", user = "  ", agent = "  ", system = "  ", ok = "✓ ", warn = "! ", error = "x " }
-- These start a new block: they get a blank line above them.
local SPACED = { user = true, agent = true, ok = true, warn = true, error = true, step = true }
local RULE = string.rep("─", 400)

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
  end, { buffer = buf, nowait = true, desc = "Sherpa: back to the code" })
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

local function style(win, wrap)
  local wo = vim.wo[win]
  wo.number = false
  wo.relativenumber = false
  wo.signcolumn = "no"
  wo.statuscolumn = ""
  wo.foldcolumn = "0"
  wo.cursorline = false
  wo.list = false
  wo.spell = false
  wo.wrap = wrap
  wo.linebreak = true
  -- Long replies wrap under their own text, without a wrap marker.
  wo.breakindent = true
  wo.breakindentopt = "list:-1" -- marked lines wrap under their text, see formatlistpat
  wo.showbreak = "NONE"
  wo.scrolloff = 0
  wo.sidescrolloff = 0
  wo.fillchars = "eob: "
end

local function set_winbars()
  if valid_win(M.plan_win) then
    vim.wo[M.plan_win].winbar = "%#SherpaTitle# Sherpa %*"
  end
  if valid_win(M.log_win) then
    vim.wo[M.log_win].winbar = "%#SherpaTitle# Activity %*"
      .. (M.unseen and "%#SherpaWaiting# ↓ new below (G) %*" or "")
  end
end

function M.is_open()
  return (valid_win(M.log_win) and valid_win(M.plan_win)) or false
end

local function sidebar_width()
  local want = M.width or config.options.panel.width
  return math.max(24, math.min(want, math.floor(vim.o.columns * 0.5)))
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
    vim.wo[M.plan_win].winfixwidth = true
    vim.wo[M.log_win].winfixheight = true
  else
    M.log_win = vim.api.nvim_open_win(M.log_buf, false, { split = "right", win = -1, width = sidebar_width() })
    M.plan_win = vim.api.nvim_open_win(M.plan_buf, false, { split = "above", win = M.log_win, height = 5 })
    -- Fixed so other splits do not squeeze it. Resize it like any window.
    vim.wo[M.log_win].winfixwidth = true
    vim.wo[M.plan_win].winfixwidth = true
  end
  vim.wo[M.plan_win].winfixheight = true
  style(M.log_win, true)
  style(M.plan_win, is_bottom())
  set_winbars()

  local group = vim.api.nvim_create_augroup("SherpaPanel", { clear = true })
  vim.api.nvim_create_autocmd("WinResized", {
    group = group,
    callback = function()
      if M.is_open() and not M.rendering then
        if not is_bottom() then
          M.width = vim.api.nvim_win_get_width(M.log_win)
        end
        if M.last then
          M.render(M.last)
        end
      end
    end,
  })
  -- Reaching the end of the log again turns live following back on.
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = group,
    buffer = M.log_buf,
    callback = function()
      if M.unseen and M.at_tail() then
        M.unseen = false
        set_winbars()
      end
    end,
  })
  if M.last then
    M.render(M.last)
  end
  M.to_tail()
end

function M.close()
  if valid_win(M.log_win) and not is_bottom() then
    M.width = vim.api.nvim_win_get_width(M.log_win)
  end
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

--- Move into the activity log, or back to the code when already there.
function M.focus()
  if M.is_open() and vim.api.nvim_get_current_win() == M.log_win then
    return M.leave()
  end
  M.open()
  local cur = vim.api.nvim_get_current_win()
  if cur ~= M.plan_win then
    M.prev_win = cur
  end
  vim.api.nvim_set_current_win(M.log_win)
end

--- Return from the sidebar to the window the user came from.
function M.leave()
  local cur = vim.api.nvim_get_current_win()
  if cur ~= M.log_win and cur ~= M.plan_win then
    return
  end
  local target = M.prev_win
  if not valid_win(target) or nav.is_sherpa_buf(vim.api.nvim_win_get_buf(target)) then
    target = nav.editor_win()
  end
  vim.api.nvim_set_current_win(target)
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
  M.meta = {}
  M.unseen = false
  M.last = nil
  set_winbars()
end

--- True while the log window sits on the last line, which is what follows new output.
function M.at_tail()
  if not valid_win(M.log_win) then
    return true
  end
  return vim.api.nvim_win_get_cursor(M.log_win)[1] >= vim.api.nvim_buf_line_count(M.log_buf)
end

function M.to_tail()
  if valid_win(M.log_win) then
    pcall(vim.api.nvim_win_set_cursor, M.log_win, { vim.api.nvim_buf_line_count(M.log_buf), 0 })
  end
  if M.unseen then
    M.unseen = false
    set_winbars()
  end
end

--- Append an entry to the activity log. The view only moves when it was already at
--- the end: a reader who scrolled back keeps their place.
function M.log(kind, text, meta)
  ensure_bufs()
  local buf = M.log_buf
  local lines = vim.split(text, "\n", { plain = true })
  local prefix = LOG_PREFIX[kind] or ""
  local pad = string.rep(" ", vim.fn.strdisplaywidth(prefix))
  for i, l in ipairs(lines) do
    lines[i] = l == "" and "" or ((i == 1 and prefix or pad) .. l)
  end
  local label = LOG_LABEL[kind]
  if label then
    table.insert(lines, 1, label[1])
  end
  local count = vim.api.nvim_buf_line_count(buf)
  local last = vim.api.nvim_buf_get_lines(buf, count - 1, count, false)[1]
  local empty = count == 1 and last == ""
  local start = empty and 0 or count
  local follow = M.at_tail()
  local gap = SPACED[kind] and not empty and last ~= ""
  if gap then
    table.insert(lines, 1, "")
  end
  if kind == "step" then
    lines[#lines + 1] = ""
  end
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, start, -1, false, lines)
  vim.bo[buf].modifiable = false
  for i = gap and 1 or 0, #lines - 1 do
    local row = start + i
    if kind == "step" and i == #lines - 1 then
      -- A thin rule under the header, as wide as the window whatever its size.
      vim.api.nvim_buf_set_extmark(buf, M.ns, row, 0, { virt_text = { { RULE, "SherpaDivider" } }, virt_text_pos = "overlay" })
    elseif label and i == (gap and 1 or 0) then
      vim.api.nvim_buf_set_extmark(buf, M.ns, row, 0, { line_hl_group = label[2] })
    else
      vim.api.nvim_buf_set_extmark(buf, M.ns, row, 0, { line_hl_group = LOG_HL[kind] })
      if meta then
        M.meta[row + 1] = meta
      end
    end
  end
  if follow then
    M.to_tail()
  elseif not M.unseen then
    M.unseen = true
    set_winbars()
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

-- Plan summary -----------------------------------------------------------------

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
    out = { k("a", "accept", "continue") }
  end
  out[#out + 1] = k("x", "exit", "exit")
  return out
end

local function trunc(text, width)
  if vim.fn.strdisplaywidth(text) <= width then
    return text
  end
  return vim.fn.strcharpart(text, 0, math.max(1, width - 1)) .. "…"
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

--- Build the summary. `compact` drops everything but the essentials, for when the
--- sidebar is too short to give the summary all the rows it would like.
local function build(s, width, bottom, compact)
  local inner = math.max(4, width - 2)
  local lines, hl, marks = {}, {}, {}
  local function add(text, group)
    lines[#lines + 1] = bottom and text or trunc(text, width)
    if group then
      hl[#lines] = group
    end
  end
  local function gap()
    if not compact then
      add("")
    end
  end

  if s.editing then
    add(" ✎ EDIT MODE: editing the proposal in place", "SherpaEditHint")
  elseif s.busy then
    local secs = math.floor((vim.uv.now() - s.busy.started) / 1000)
    add(string.format(" ● %s (%ds)", BUSY_TEXT[s.busy.kind] or s.busy.kind, secs), "SherpaBusy")
  else
    add(" ■ " .. (STATE_TEXT[s.state] or s.state), s.state == "done" and "SherpaOk" or "SherpaWaiting")
  end
  if not compact then
    add(" " .. s.goal:gsub("\n", " "), "SherpaHint")
  end
  gap()

  -- Progress: one thin tick per column, lit in step with completed plan steps.
  local done, total = M.progress(s)
  local label
  if total == 0 then
    label = " Plan ~ not established yet"
  else
    label = string.format(" Plan ~ %d / %d steps", done, total)
    if s.state == "done" then
      label = label .. "  done"
    elseif not s.plan.accepted then
      label = label .. "  (not accepted yet)"
    end
  end
  add(label, "SherpaTitle")
  local filled = total > 0 and math.floor(inner * done / total) or 0
  if total > 0 and done > 0 then
    filled = math.max(filled, 1)
  end
  if total > 0 and done < total then
    filled = math.min(filled, inner - 1)
  end
  lines[#lines + 1] = " " .. string.rep("|", inner)
  marks[#marks + 1] = { #lines - 1, 1, 1 + filled, "SherpaProgress" }
  marks[#marks + 1] = { #lines - 1, 1 + filled, 1 + inner, "SherpaProgressMuted" }

  if total > 0 then
    local steps = s.plan.steps
    local cur = total
    for i, st in ipairs(steps) do
      if st.status ~= "done" then
        cur = i
        break
      end
    end
    -- Short plans are listed whole; long ones show the steps around the current one.
    local from, to = 1, total
    if compact then
      from, to = cur, cur
    elseif total > 6 and not bottom then
      from = math.max(1, math.min(cur - 1, total - 3))
      to = math.min(total, from + 3)
    end
    if from > 1 and not compact then
      add(string.format("   … %d earlier", from - 1), "SherpaHint")
    end
    for i = from, to do
      local st = steps[i]
      add(
        string.format(" %s %d. %s", ICON[st.status] or "○", i, st.title),
        st.status == "done" and "SherpaOk" or (st.status == "active" and "SherpaBusy" or nil)
      )
    end
    if to < total and not compact then
      add(string.format("   … %d more", total - to), "SherpaHint")
    end
  end
  if s.proposal then
    gap()
    if not compact then
      add(" Change under review", "SherpaTitle")
      add(" " .. s.proposal.title)
    end
    add(" " .. s.proposal.rel .. (s.proposal.stale and "  STALE" or ""), s.proposal.stale and "WarningMsg" or "SherpaHint")
  end
  if bottom and #s.decisions > 0 then
    add("")
    add(" Decisions", "SherpaTitle")
    for _, d in ipairs(s.decisions) do
      add(" • " .. d.question:gsub("\n", " "))
      add("   → " .. d.answer:gsub("\n", " "), "SherpaOk")
    end
  end
  if not s.follow then
    add(" Follow: off (explore)", "SherpaHint")
  end

  -- Hints flow to the width, so a narrow sidebar gets more, shorter lines.
  local hs = hints(s)
  if #hs > 0 then
    gap()
    local line = ""
    for _, h in ipairs(hs) do
      if line ~= "" and vim.fn.strdisplaywidth(line .. "  " .. h) > inner then
        add(" " .. line, "SherpaHint")
        line = h
      else
        line = line == "" and h or (line .. "  " .. h)
      end
    end
    add(" " .. line, "SherpaHint")
  end
  return lines, hl, marks
end

function M.render(s)
  ensure_bufs()
  M.last = s
  local bottom = is_bottom()
  local open = M.is_open()
  local width = valid_win(M.plan_win) and vim.api.nvim_win_get_width(M.plan_win)
    or (bottom and config.options.panel.plan_width or sidebar_width())
  local lines, hl, marks = build(s, width, bottom, false)
  -- The summary takes the rows it needs, up to half the sidebar, and leaves the rest
  -- to the activity log.
  local room = open and (vim.api.nvim_win_get_height(M.plan_win) + vim.api.nvim_win_get_height(M.log_win)) or 0
  local cap = math.max(3, math.floor(room / 2))
  if open and not bottom and #lines + 1 > cap then
    lines, hl, marks = build(s, width, bottom, true)
    cap = math.max(cap, room - 3) -- the essentials may take more than half
  end

  local buf = M.plan_buf
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(buf, M.ns, 0, -1)
  for row, group in pairs(hl) do
    vim.api.nvim_buf_set_extmark(buf, M.ns, row - 1, 0, { line_hl_group = group })
  end
  for _, m in ipairs(marks) do
    if m[3] > m[2] then
      vim.api.nvim_buf_set_extmark(buf, M.ns, m[1], m[2], { end_col = m[3], hl_group = m[4] })
    end
  end

  if open and not bottom then
    local want = math.max(2, math.min(#lines + 1, cap)) -- one row is the winbar
    if vim.api.nvim_win_get_height(M.plan_win) ~= want then
      M.rendering = true
      local follow = M.at_tail()
      pcall(vim.api.nvim_win_set_height, M.plan_win, want)
      pcall(vim.api.nvim_win_set_cursor, M.plan_win, { 1, 0 })
      if follow then
        M.to_tail()
      end
      M.rendering = false
    end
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
