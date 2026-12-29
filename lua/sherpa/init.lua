local config = require("sherpa.config")
local keys = require("sherpa.keys")
local util = require("sherpa.util")

local M = {}

M.session = nil

local function notify(msg, level)
  util.notify("Agent: " .. msg, level or vim.log.levels.WARN)
end

local NO_ROOM = "there is no room for the Message box"

local function active()
  local s = M.session
  if s and s.state ~= "stopped" then
    return s
  end
end

local function need_session()
  local s = active()
  if not s then
    notify("no session. Start one with " .. keys.label("start"))
  end
  return s
end

local VISUAL = "^[vV\22]"

--- Leave Visual mode as <Esc> does, so that nothing that follows is done to the selection.
local function end_selection()
  if vim.api.nvim_get_mode().mode:find(VISUAL) then
    vim.cmd("normal! \27")
  end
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

--- The first of the groups that can be told apart from all of `others`, or else the first one.
local function distinct(groups, others)
  for _, name in ipairs(groups) do
    local d = hl(name)
    local same = vim.iter(others):any(function(other)
      local o = hl(other)
      return (d.fg and d.fg == o.fg) or (d.ctermfg and d.ctermfg == o.ctermfg)
    end)
    if not same and (d.fg or d.ctermfg) then
      return name
    end
  end
  return groups[1]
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
    SherpaBadge = "DiffAdd",
    SherpaBadgeHint = "Pmenu",
    -- How a proposed plan begins. The first choice is that of the Overview for what waits.
    SherpaPlanProposed = distinct({ "DiagnosticWarn", "String", "Function", "Type", "Title" }, { "Normal", "Special", "Identifier" }),
  }
  for name, target in pairs(links) do
    vim.api.nvim_set_hl(0, name, { link = target, default = true })
  end
  -- What the user changes in a proposal is orange. The fills are that orange mixed into the theme background.
  local orange = vim.o.background == "light" and 0xaf3a03 or 0xfe8019
  local dark = vim.o.background == "light" and 0xffffff or 0x1d2021
  local set = function(name, val)
    val.default = true
    vim.api.nvim_set_hl(0, name, val)
  end
  -- Code in Chat: the accent of the theme on a faint fill of its text color.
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

function M.setup(opts)
  config.setup(opts)
  M.setup_highlights()
  keys.setup()
end

-- Actions ----------------------------------------------------------------------

--- Start a session. The first message is the goal. In a session that is open this goes to the
--- Message box, from any window, and changes nothing else. With a selection in the code the
--- message is about that.
--- @param goal string|nil sent at once. Without it the user writes it, and nothing runs yet.
--- @param ctx table|nil the lines it is about, by default the selection
function M.start(goal, ctx)
  local s = active()
  ctx = ctx or M.selection()
  end_selection()
  if s and not (goal and (s.state == "new" or s.state == "done")) then
    if not goal then
      local chat = require("sherpa.chat")
      return (ctx and chat.open(ctx, true) or not ctx and chat.focus()) or notify(NO_ROOM)
    end
    require("sherpa.panel").open()
    return notify("a session is already running. Use :Sherpa exit first")
  end
  local chat = require("sherpa.chat")
  if not s or s.state == "done" then
    M.setup_highlights()
    if s then
      s:close()
    end
    s = require("sherpa.session").new()
    M.session = s
    s:open(goal ~= nil)
  end
  if not goal then
    return chat.open(ctx, ctx ~= nil)
  elseif s:can_send() then
    return s:send(goal, ctx)
  end
  chat.keep(goal, ctx)
end

--- The one key that moves a session forward. The Overview says what it does right now.
function M.accept()
  local s = need_session()
  if not s then
    return
  end
  local act = s:action()
  if s.state == "new" then
    return require("sherpa.chat").open()
  elseif act and act.id == "decide" then
    return M.decide()
  elseif act and act.id == "next" then
    return s:next()
  elseif act and act.id == "confirm" then
    if s.confirm == "replan" then
      return M.replace_plan()
    end
    return M.discard()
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
  local s = active()
  return {
    proposed = s and s.live and s.live.buf == buf or nil,
    file = name ~= "" and require("sherpa.util").rel(root, require("sherpa.util").realpath(name)) or nil,
    start_line = line1,
    end_line = line1 + #lines - 1,
    lines = lines,
  }
end

--- The lines that are selected in the code right now, in any Visual mode and in both directions.
function M.selection()
  if not vim.api.nvim_get_mode().mode:find(VISUAL) then
    return nil
  end
  local from, to = vim.fn.line("v"), vim.fn.line(".")
  from, to = math.min(from, to), math.max(from, to)
  -- A closed fold is selected as a whole, as it is for a command.
  local top, bottom = vim.fn.foldclosed(from), vim.fn.foldclosedend(to)
  return M.context(top > 0 and top or from, bottom > 0 and bottom or to)
end

--- Send a message, or go to the Message box.
--- @param ctx table|nil what it is about, by default the selection or the line with the cursor
--- @param selected boolean|nil whether that is a selection
function M.chat(text, ctx, selected)
  local s = need_session()
  if not s then
    return
  end
  if ctx == nil then
    ctx = M.selection()
    selected = ctx ~= nil
    end_selection()
  end
  if ctx == nil and s.state ~= "new" then
    ctx = M.context()
  end
  local chat = require("sherpa.chat")
  if not text then
    return chat.open(ctx or nil, selected) or notify(NO_ROOM)
  elseif s:can_send() then
    return s:send(text, ctx or nil)
  end
end

M.ask = M.chat

--- Take the lines off the next message.
function M.detach()
  if need_session() then
    require("sherpa.chat").attach(nil)
  end
end

--- Choose the provider, the model and the effort for what the agent does next.
function M.settings()
  if need_session() then
    require("sherpa.chat").settings()
  end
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

function M.activity()
  local panel = require("sherpa.panel")
  if panel.is_open() and vim.api.nvim_get_current_win() == panel.log_win then
    return panel.leave()
  end
  panel.focus()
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
    edited = s.proposal and s.proposal.user_edited,
    draft = require("sherpa.chat").text() ~= "",
    steps = steps,
    files = files,
  }, function(id)
    if active() == s then
      s:exit(id)
    end
  end)
end

--- Ask before something is thrown away.
--- @param no function|nil
local function confirm(s, title, lines, yes, fn, no)
  local function live(f)
    return f and function()
      if active() == s then
        f()
      end
    end
  end
  require("sherpa.input").confirm({ title = title, lines = lines, yes = yes }, live(fn), live(no))
end

local YOUR_EDITS = "! Your edits to the change are not accepted and will be lost."

--- Ask whether the plan that the agent offers replaces the accepted one, and say what that costs.
function M.replace_plan()
  local s = need_session()
  if not s then
    return
  elseif not s.offer or s.busy then
    return s:replace_plan() -- it says why not
  end
  require("sherpa.live").sync(s)
  local offer = s.offer
  local lines = { offer.reason, "" }
  vim.list_extend(lines, s:offer_costs())
  if s.proposal and s.proposal.user_edited then
    lines[#lines + 1] = YOUR_EDITS
  end
  lines[#lines + 1] = "Finished tasks and accepted changes stay. You review the new plan before it is used."
  confirm(s, "Replace the plan?", lines, "Replace plan", function()
    if s.offer == offer then
      s:replace_plan()
    end
  end, function()
    if s.offer == offer then
      s:keep_plan()
    end
  end)
end

--- @param sure boolean|nil the user has confirmed it. Without it only edits of theirs are asked about.
function M.discard(sure)
  local s = need_session()
  if not s then
    return
  end
  require("sherpa.live").sync(s)
  local p = s.state == "change_review" and s.proposal
  local edited = p and p.user_edited and not util.lines_equal(p.new_lines, p.base_lines)
  if sure or s.confirm == "replan" or not (s.confirm or edited) or s.busy then
    return s:discard()
  end
  local lines = { p and ("Discard the change \"" .. p.title .. "\"? The file stays as it was before it.") or "Discard the plan? Nothing was applied from it." }
  if edited then
    lines[2] = YOUR_EDITS
  end
  confirm(s, p and "Discard the change?" or "Discard the plan?", lines, "Discard", function()
    s:discard()
  end)
end

function M.replan(reason)
  local s = need_session()
  if not s then
    return
  end
  prompt("Agent: why replan? (may be empty)", reason, function(text)
    require("sherpa.live").sync(s)
    if s.proposal and not s.busy then
      local lines = { string.format("The open change \"%s\" stays until you accept the new plan, and is dropped then.", s.proposal.title) }
      lines[2] = s.proposal.user_edited and YOUR_EDITS or nil
      return confirm(s, "Plan again?", lines, "Plan again", function()
        s:replan(text)
      end)
    end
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
  require("sherpa.live").show(s, true)
  s:refresh()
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
  elseif not s.live then
    return notify("the change is not in the file right now. " .. keys.label("accept") .. " puts it back")
  end
  require("sherpa.live").sync(s)
  local chunks = require("sherpa.proposal").chunks(p)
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
      "state=%s%s agent=%s accepted=%d decisions=%d",
      s.state,
      s.busy and (" (" .. s.busy.kind .. ")") or "",
      require("sherpa.settings").describe(s.agent),
      #s.accepted,
      #s.decisions
    ),
    vim.log.levels.INFO
  )
end

-- :Sherpa ------------------------------------------------------------------------

M.subcommands = {
  start = function(a)
    M.start(a.text, a.range > 0 and M.context(a.line1, a.line2) or nil)
  end,
  accept = M.accept,
  chat = function(a)
    local ctx
    if a.range > 0 then
      ctx = M.context(a.line1, a.line2)
    end
    M.chat(a.text, ctx, ctx ~= nil)
  end,
  detach = M.detach,
  revise = function(a)
    M.revise(a.text)
  end,
  edit = M.goto_change, -- the change can be edited wherever it is shown
  discard = function()
    M.discard()
  end,
  replan = function(a)
    M.replan(a.text)
  end,
  next = M.next,
  decide = function(a)
    M.decide(a.text)
  end,
  cancel = M.cancel,
  settings = M.settings,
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

M.subcommands.ask = M.subcommands.chat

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
