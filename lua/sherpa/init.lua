local config = require("sherpa.config")

local M = {}

M.session = nil
M.version = "1.x.x" -- a placeholder while this is a prototype

local function notify(msg, level)
  vim.notify("Agent: " .. msg, level or vim.log.levels.WARN)
end

local function active()
  local s = M.session
  if s and s.state ~= "stopped" then
    return s
  end
end

local function need_session()
  local s = active()
  if not s then
    notify("no active session. Start one with :Sherpa start")
  end
  return s
end

local function prompt(title, text, fn, opts)
  opts = opts or {}
  if text and (text ~= "" or opts.allow_empty) then
    return fn(text)
  end
  require("sherpa.input").text(vim.tbl_extend("error", { title = title }, opts), fn)
end

local function rgb(n)
  return { math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256 }
end

local function hl(name)
  return vim.api.nvim_get_hl(0, { name = name, link = false })
end

--- Mix a little of `fg` into the editor background, so fills follow the colorscheme.
local function blend(fg, alpha)
  local normal = hl("Normal")
  local bg = normal.bg or (vim.o.background == "light" and 0xffffff or 0x1d2021)
  local f, b = rgb(fg), rgb(bg)
  local out = 0
  for i = 1, 3 do
    out = out * 256 + math.floor(b[i] + (f[i] - b[i]) * alpha + 0.5)
  end
  return out
end

function M.setup_highlights()
  local links = {
    SherpaAdd = "DiffAdd",
    SherpaDelete = "DiffDelete",
    SherpaAddSign = "Added",
    SherpaDeleteSign = "Removed",
    SherpaHint = "Comment",
    SherpaTitle = "Title",
    SherpaStep = "Title",
    SherpaDivider = "WinSeparator",
    SherpaLoading = "Title",
    SherpaLoadingMuted = "NonText",
    SherpaUser = "Identifier",
    SherpaAgent = "Normal",
    SherpaAgentName = "Special",
    SherpaOk = "DiagnosticOk",
    SherpaBusy = "DiagnosticInfo",
    SherpaWaiting = "DiagnosticWarn",
  }
  for name, target in pairs(links) do
    vim.api.nvim_set_hl(0, name, { link = target, default = true })
  end
  -- Edit mode is orange. The fills are that orange mixed into the theme background.
  local orange = vim.o.background == "light" and 0xaf3a03 or 0xfe8019
  local dark = vim.o.background == "light" and 0xffffff or 0x1d2021
  local set = function(name, val)
    val.default = true
    vim.api.nvim_set_hl(0, name, val)
  end
  -- Code in Comms: the accent of the theme on a faint fill of its text color.
  local normal, special, menu = hl("Normal"), hl("Special"), hl("Pmenu")
  local fill = blend(normal.fg or (vim.o.background == "light" and 0x000000 or 0xffffff), 0.12)
  set("SherpaCode", { fg = special.fg, bg = fill, ctermfg = special.ctermfg, ctermbg = menu.ctermbg })
  set("SherpaReverse", { reverse = true, cterm = { reverse = true } })
  set("SherpaCodeBlock", { bg = fill, ctermbg = menu.ctermbg })
  -- The border of a dialog, with the colors of the theme but always on the background of the
  -- dialog itself.
  for name, from in pairs({ SherpaFloatBorder = "FloatBorder", SherpaFloatTitle = "FloatTitle", SherpaFloatKey = "FloatFooter" }) do
    local d = hl(from)
    set(name, {
      fg = d.reverse and d.bg or d.fg,
      ctermfg = d.ctermfg,
      bold = d.bold,
      italic = d.italic,
    })
  end
  -- The cterm colors are for terminals without 'termguicolors', which stock Neovim leaves off
  -- when it cannot tell that the terminal has them.
  local light = vim.o.background == "light"
  local cterm, faint = light and 130 or 208, light and 223 or 58
  set("SherpaEditSign", { fg = orange, bold = true, ctermfg = cterm })
  set("SherpaUserEdit", { bg = blend(orange, 0.16), ctermbg = faint })
  set("SherpaEditBadge", { fg = dark, bg = orange, bold = true, ctermfg = light and 231 or 234, ctermbg = cterm })
  set("SherpaEditHint", { fg = orange, bg = blend(orange, 0.16), ctermfg = cterm, ctermbg = faint })
end

M.default_keys = {
  { "s", "n", "start", "start a session" },
  { "a", "n", "accept", "accept, continue, or answer the decision" },
  { "q", "n", "ask", "ask about this line, or ask for a revision" },
  { "q", "x", "ask", "ask about the selection, or ask for a revision" },
  { "e", "n", "edit", "edit the proposal in place, again to finish" },
  { "n", "n", "next_chunk", "next chunk of the change" },
  { "p", "n", "prev_chunk", "previous chunk of the change" },
  { "d", "n", "discard", "discard the proposal" },
  { "c", "n", "cancel", "cancel the running agent" },
  { "x", "n", "exit", "exit the session" },
}

M.skipped_mappings = {}

local function setup_mappings()
  local m = config.options.mappings
  M.skipped_mappings = {}
  if not m or not m.prefix then
    return
  end
  for _, k in ipairs(M.default_keys) do
    local lhs, mode, sub = m.prefix .. k[1], k[2], k[3]
    local existing = vim.fn.maparg(lhs, mode)
    if existing:find("Sherpa " .. sub, 1, true) then
      -- Already ours, from an earlier setup() call.
    elseif existing ~= "" then
      table.insert(M.skipped_mappings, mode .. " " .. lhs)
    elseif mode == "x" then
      -- Typed from visual mode so the command receives the '<,'> range.
      vim.keymap.set("x", lhs, ":Sherpa " .. sub .. "<CR>", { silent = true, desc = "Agent: " .. k[4] })
    else
      vim.keymap.set("n", lhs, "<Cmd>Sherpa " .. sub .. "<CR>", { desc = "Agent: " .. k[4] })
    end
  end
end

function M.setup(opts)
  config.setup(opts)
  M.setup_highlights()
  setup_mappings()
end

-- Actions ----------------------------------------------------------------------

function M.start(goal)
  if active() and M.session.state ~= "done" then
    return notify("a session is already running. Use :Sherpa stop first")
  end
  prompt("Agent: what do you want to build or change?", goal, function(text)
    M.setup_highlights()
    M.session = require("sherpa.session").new(text)
    M.session:start()
  end, { heading = "Sherpa V" .. M.version })
end

--- The one key that moves a session forward: accept what is under review,
--- answer the pending decision, or continue after a pause.
function M.accept()
  local s = need_session()
  if not s then
    return
  end
  if s.busy then
    return s:accept()
  elseif s.state == "decision" then
    return M.decide()
  elseif s.state == "held" then
    return s:next()
  end
  return s:accept()
end

--- Capture the current line or the given line range as question context.
function M.context(line1, line2)
  local buf = vim.api.nvim_get_current_buf()
  if vim.b[buf].sherpa or vim.bo[buf].buftype ~= "" then
    return nil
  end
  line1 = line1 or vim.api.nvim_win_get_cursor(0)[1]
  line2 = line2 or line1
  local max = config.options.context.max_selection_lines
  local lines = vim.api.nvim_buf_get_lines(buf, line1 - 1, math.min(line2, line1 + max - 1), false)
  local name = vim.api.nvim_buf_get_name(buf)
  local root = require("sherpa.util").realpath(vim.fn.getcwd())
  return {
    file = name ~= "" and require("sherpa.util").rel(root, require("sherpa.util").realpath(name)) or nil,
    start_line = line1,
    end_line = line1 + #lines - 1,
    lines = lines,
  }
end

--- Ask a question, or ask for a different plan or change while one is under review.
--- ctx is captured before any prompt opens.
function M.ask(question, ctx)
  local s = need_session()
  if not s then
    return
  end
  if ctx == nil then
    ctx = M.context()
  end
  local revises = s:revisable()
  local title = revises and ("Ask Agent or revise the " .. revises) or "Ask Agent"
  if ctx then
    local where = (ctx.file or "buffer") .. ":" .. ctx.start_line
    if ctx.end_line ~= ctx.start_line then
      where = where .. "-" .. ctx.end_line
    end
    title = title .. (revises and (" (" .. vim.fs.basename(where) .. ")") or (" about " .. where))
  end
  prompt(title, question, function(text)
    s:ask(text, ctx or nil)
  end)
end

function M.revise(feedback)
  local s = need_session()
  if not s then
    return
  end
  if s.state ~= "plan_review" and s.state ~= "change_review" then
    return notify("there is nothing to revise right now")
  end
  prompt("Agent: what should change?", feedback, function(text)
    s:revise(text)
  end)
end

--- Toggle edit mode for the change under review.
function M.edit()
  local s = need_session()
  return s and s:edit()
end

function M.activity()
  require("sherpa.panel").focus()
end

--- End the session. Without a choice this asks first, and cancelling does nothing.
function M.exit(choice)
  local s = need_session()
  if not s then
    return
  end
  if choice == "keep" or choice == "nuke" then
    return s:exit(choice)
  elseif choice and choice ~= "" then
    return notify("use :Sherpa exit, :Sherpa exit keep or :Sherpa exit nuke")
  end
  local steps, files = require("sherpa.rollback").counts(s)
  require("sherpa.input").exit({
    busy = s.busy ~= nil,
    proposal = s.proposal ~= nil,
    editing = s.editing ~= nil,
    steps = steps,
    files = files,
  }, function(id)
    if active() == s then
      s:exit(id)
    end
  end)
end

function M.discard()
  local s = need_session()
  return s and s:discard()
end

function M.replan(reason)
  local s = need_session()
  if not s then
    return
  end
  prompt("Agent: why replan? (may be empty)", reason, function(text)
    s:replan(text)
  end, { allow_empty = true })
end

function M.next()
  local s = need_session()
  return s and s:next()
end

function M.decide(answer)
  local s = need_session()
  if not s then
    return
  end
  local d = s.pending_decision
  if not d then
    return notify("there is no pending decision")
  end
  if answer and answer ~= "" then
    return s:decide(tonumber(answer) or answer)
  end
  require("sherpa.input").choose(d, function(choice)
    s:decide(choice)
  end)
end

function M.cancel()
  local s = need_session()
  return s and s:cancel()
end

function M.stop()
  local s = need_session()
  if s then
    s:stop()
  end
end

--- Show the change under review and move there.
function M.goto_change()
  local s = need_session()
  if not s then
    return
  end
  local p = s.proposal
  if not p then
    return notify("there is no proposal to show")
  end
  require("sherpa.nav").show(p.bufnr, require("sherpa.proposal").first_line(p), true)
end

--- Go to another chunk of the change under review, also while it is edited in place.
--- @param by integer 1 is the next one, -1 the one before
function M.jump(by)
  local s = need_session()
  if not s then
    return
  end
  local p = s.proposal
  if not p then
    return notify("there is no change under review to go through")
  elseif p.stale then
    return notify("the change is stale: undo your edits or use :Sherpa next")
  end
  local chunks = require("sherpa.proposal").chunks(p, s.editing and vim.api.nvim_buf_get_lines(p.bufnr, 0, -1, false))
  if #chunks == 0 then
    return notify("nothing differs from the file any more")
  end
  local at = require("sherpa.nav").jump(p.bufnr, chunks, by)
  vim.api.nvim_echo({ { require("sherpa.util").fit(string.format("Agent: chunk %d of %d in %s", at, #chunks, p.rel)) } }, false, {})
end

function M.back()
  if not require("sherpa.nav").back() then
    notify("nothing to jump back to", vim.log.levels.INFO)
  end
end

function M.follow(value)
  local s = need_session()
  if not s then
    return
  end
  if value == "on" or value == "off" then
    s.follow = value == "on"
  else
    s.follow = not s.follow
  end
  notify("follow mode " .. (s.follow and "on" or "off (explore)"), vim.log.levels.INFO)
  s:refresh()
end

function M.panel()
  require("sherpa.panel").toggle()
  if M.session and require("sherpa.panel").is_open() then
    M.session:refresh()
  end
end

function M.status()
  local s = M.session
  if not s then
    return notify("no session", vim.log.levels.INFO)
  end
  notify(
    string.format(
      "state=%s%s provider=%s accepted=%d decisions=%d",
      s.state,
      s.busy and (" (" .. s.busy.kind .. ")") or "",
      config.options.provider,
      #s.accepted,
      #s.decisions
    ),
    vim.log.levels.INFO
  )
end

-- :Sherpa ------------------------------------------------------------------------

M.subcommands = {
  start = function(a)
    M.start(a.text)
  end,
  accept = M.accept,
  ask = function(a)
    local ctx
    if a.range > 0 then
      ctx = M.context(a.line1, a.line2)
    end
    M.ask(a.text, ctx)
  end,
  revise = function(a)
    M.revise(a.text)
  end,
  edit = M.edit,
  discard = M.discard,
  replan = function(a)
    M.replan(a.text)
  end,
  next = M.next,
  decide = function(a)
    M.decide(a.text)
  end,
  cancel = M.cancel,
  stop = M.stop,
  ["goto"] = M.goto_change,
  next_chunk = function()
    M.jump(vim.v.count1)
  end,
  prev_chunk = function()
    M.jump(-vim.v.count1)
  end,
  back = M.back,
  follow = function(a)
    M.follow(a.text)
  end,
  panel = M.panel,
  activity = M.activity,
  exit = function(a)
    M.exit(a.text)
  end,
  status = M.status,
}

function M.command(opts)
  local sub, rest = opts.args:match("^%s*(%S*)%s*(.-)%s*$")
  if sub == "" then
    sub = active() and "panel" or "start"
  end
  local fn = M.subcommands[sub]
  if not fn then
    return notify("unknown subcommand: " .. sub)
  end
  fn({ text = rest ~= "" and rest or nil, range = opts.range, line1 = opts.line1, line2 = opts.line2 })
end

function M.complete(arglead, cmdline)
  if cmdline:match("^%s*%S*Sherpa%s+%S*$") or cmdline:match("Sherpa%s+%S*$") then
    local names = vim.tbl_keys(M.subcommands)
    table.sort(names)
    return vim.tbl_filter(function(n)
      return n:sub(1, #arglead) == arglead
    end, names)
  end
  return {}
end

return M
