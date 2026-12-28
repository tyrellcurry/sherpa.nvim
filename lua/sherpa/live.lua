--- The change under review, in the real buffer: what it adds is text that can be edited with
--- everything the buffer normally has (syntax, LSP, your mappings), and what it removes is
--- drawn above that as virtual lines.
---
--- The text of the file, its unsaved state and its undo history are kept and put back when
--- the change is taken out again, and writes are refused while it is in. So neither the file
--- nor the undo history can end up with text that was never accepted.
local keys = require("sherpa.keys")
local nav = require("sherpa.nav")
local proposal = require("sherpa.proposal")
local util = require("sherpa.util")

local M = {}

M.ns = vim.api.nvim_create_namespace("sherpa_change")
local GUTTER_NS = vim.api.nvim_create_namespace("sherpa_gutter")
local AUGROUP = "SherpaChange"
local FILL = 300 -- cells, so that the fill of a removed line reaches the edge of any window

local function hunks(a, b)
  return util.diff(util.to_text(a), util.to_text(b), { result_type = "indices" }) or {}
end

local function wins(buf)
  return vim.tbl_filter(function(w)
    return vim.api.nvim_win_get_config(w).relative == ""
  end, vim.fn.win_findbuf(buf))
end

--- The window of the current tab that shows the buffer, the current one first.
local function shown_in(buf)
  local cur = vim.api.nvim_get_current_win()
  local here = vim.tbl_filter(function(w)
    return vim.api.nvim_win_get_tabpage(w) == vim.api.nvim_get_current_tabpage()
  end, wins(buf))
  return vim.tbl_contains(here, cur) and cur or here[1]
end

-- Drawing ----------------------------------------------------------------------

--- The width of the columns at the left of the text.
local function gutter(buf)
  local win = shown_in(buf) or wins(buf)[1]
  return win and vim.fn.getwininfo(win)[1].textoff or 0
end

--- Added lines are green and have a "+", removed ones are virtual, red and have a "-". What
--- the user changed in the proposal is orange instead.
function M.render(e)
  local buf = e.buf
  if not vim.api.nvim_buf_is_loaded(buf) then
    return
  end
  vim.api.nvim_buf_clear_namespace(buf, M.ns, 0, -1)
  local cur = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local last = #cur - 1
  e.gutter = gutter(buf)
  local tab = string.rep(" ", vim.bo[buf].tabstop)

  -- Rows that the agent did not write, and rows of the file that it did not remove.
  local mine, removed, gone = {}, {}, {}
  for _, h in ipairs(hunks(e.p.agent_lines, cur)) do
    for row = h[3] - 1, h[3] + h[4] - 2 do
      mine[row] = true
    end
    if h[4] == 0 then
      gone[#gone + 1] = math.max(h[3] - 1, 0)
    end
  end
  for _, h in ipairs(hunks(e.base_lines, e.p.agent_lines)) do
    for l = h[1], h[1] + h[2] - 1 do
      removed[l] = true
    end
  end

  local marked = {}
  local function mark(row, opts)
    opts.priority = 200
    vim.api.nvim_buf_set_extmark(buf, M.ns, row, 0, opts)
  end
  for _, h in ipairs(hunks(e.base_lines, cur)) do
    local sa, ca, sb, cb = unpack(h)
    for row = sb - 1, sb + cb - 2 do
      marked[row] = true
      mark(row, {
        sign_text = "+",
        sign_hl_group = mine[row] and "SherpaEditSign" or "SherpaAddSign",
        line_hl_group = mine[row] and "SherpaUserEdit" or "SherpaAdd",
      })
    end
    local virt = {}
    for l = sa, sa + ca - 1 do
      local text = e.base_lines[l]:gsub("\t", tab)
      local fill = removed[l] and "SherpaDelete" or "SherpaUserEdit"
      virt[#virt + 1] = {
        { "-" .. string.rep(" ", math.max(e.gutter - 1, 1)), removed[l] and "SherpaDeleteSign" or "SherpaEditSign" },
        { text .. string.rep(" ", math.max(1, FILL - #text)), fill },
      }
    end
    if #virt > 0 then
      -- Above what replaces them, or below the line that they came after.
      local above = cb > 0 or sb == 0
      mark(math.min(math.max(sb - 1, 0), last), { virt_lines = virt, virt_lines_above = above, virt_lines_leftcol = true })
    end
  end
  for row in pairs(mine) do
    if not marked[row] and row <= last then
      marked[row] = true
      mark(row, { line_hl_group = "SherpaUserEdit" }) -- put back to what the file has
    end
  end
  for _, row in ipairs(gone) do
    if not marked[row] and row <= last then
      mark(row, { sign_text = "-", sign_hl_group = "SherpaEditSign" }) -- a proposed line that was taken out
    end
  end
end

-- Badge ----------------------------------------------------------------------

local function close_badge(e)
  if e.badge_win and vim.api.nvim_win_is_valid(e.badge_win) then
    pcall(vim.api.nvim_win_close, e.badge_win, true)
  end
  e.badge_win = nil
end

--- What the badge says: what this text is, and what the accept key does with it now.
local function badge_text(s, p)
  local act = s:action()
  local name = p.user_edited and " YOUR EDIT " or " CHANGE "
  local hint = act and (keys.label("accept") .. " " .. act.label) or s.busy and "the agent is working" or "not applied yet"
  return name, " " .. hint .. " "
end

--- Where a badge of this width hides no text: the top right corner, or else the bottom right
--- one. With text in both only its name is shown, and with no room for that nothing is.
--- @return string|nil anchor, integer|nil width
local function free_corner(win, e, width, short)
  local room, height = vim.api.nvim_win_get_width(win), vim.api.nvim_win_get_height(win)
  local top, bottom, view = unpack(vim.api.nvim_win_call(win, function()
    return { vim.fn.line("w0"), vim.fn.line("w$"), vim.fn.winsaveview() }
  end))
  local function used(line)
    local text = vim.api.nvim_buf_get_lines(e.buf, line - 1, line, false)[1] or ""
    return e.gutter + vim.fn.strdisplaywidth(text) - view.leftcol
  end
  local top_used = view.topfill > 0 and room or used(top)
  -- Below the end of the text there is nothing to hide.
  local filled = vim.api.nvim_win_text_height(win, { start_row = top - 1, end_row = bottom - 1 }).all >= height
  local bottom_used = filled and used(bottom) or bottom > top and 0 or height > 1 and 0 or room
  for _, w in ipairs({ width, short }) do
    if top_used < room - w then
      return "NE", w
    elseif bottom_used < room - w then
      return "SE", w
    end
  end
end

--- Keep a small badge in a corner of the window that shows the buffer.
local function sync_badge(s, e)
  local target = shown_in(e.buf)
  if not target then
    return close_badge(e)
  end
  if not (e.badge_buf and vim.api.nvim_buf_is_valid(e.badge_buf)) then
    e.badge_buf = vim.api.nvim_create_buf(false, true)
    vim.b[e.badge_buf].sherpa = true
    vim.bo[e.badge_buf].bufhidden = "hide"
  end
  local name, hint = badge_text(s, e.p)
  if e.badge ~= name .. hint then
    e.badge = name .. hint
    vim.api.nvim_buf_set_lines(e.badge_buf, 0, -1, false, { e.badge })
    local edited = e.p.user_edited
    vim.api.nvim_buf_set_extmark(e.badge_buf, M.ns, 0, 0, { end_col = #name, hl_group = edited and "SherpaEditBadge" or "SherpaBadge" })
    vim.api.nvim_buf_set_extmark(e.badge_buf, M.ns, 0, #name, { end_col = #e.badge, hl_group = edited and "SherpaEditHint" or "SherpaBadgeHint" })
  end
  local room = vim.api.nvim_win_get_width(target)
  local anchor, width = free_corner(target, e, vim.api.nvim_strwidth(e.badge), #name)
  if not anchor then
    return close_badge(e)
  end
  local cfg = {
    relative = "win",
    win = target,
    anchor = anchor,
    row = anchor == "NE" and 0 or vim.api.nvim_win_get_height(target),
    col = room,
    width = width,
    height = 1,
    focusable = false,
    style = "minimal",
    zindex = 45,
  }
  if e.badge_win and vim.api.nvim_win_is_valid(e.badge_win) then
    pcall(vim.api.nvim_win_set_config, e.badge_win, cfg)
  else
    cfg.noautocmd = true
    local ok, win = pcall(vim.api.nvim_open_win, e.badge_buf, false, cfg)
    e.badge_win = ok and win or nil
    if ok then
      vim.wo[win].wrap = false
    end
  end
end

-- What the user does with it -----------------------------------------------------

--- Take over what is in the buffer now. Everything that decides on the change calls this
--- first, so it never works with an older version.
function M.sync(s)
  local e = s.live
  if e and vim.api.nvim_buf_is_loaded(e.buf) then
    local p = e.p
    p.new_lines = vim.api.nvim_buf_get_lines(e.buf, 0, -1, false)
    p.user_edited = not util.lines_equal(p.new_lines, p.agent_lines)
    p.seen = p.seen or shown_in(e.buf) ~= nil
  end
end

--- Draw what depends on the state of the session.
function M.refresh(s)
  if s.live then
    sync_badge(s, s.live)
  end
end

--- The buffer changed: its text, or how much room there is at the left of it.
local function update(s, e)
  if s.live ~= e then
    return
  end
  local was = s:action()
  M.sync(s)
  M.render(e)
  local now = s:action()
  if (was and was.label) ~= (now and now.label) then
    s:refresh()
  else
    sync_badge(s, e)
  end
end

--- True when the file is not what it was when the change was made. Unsaved text of the user
--- is not compared with it: accepting does not write such a buffer.
function M.outdated(p)
  return not p.modified and util.read(p.file) ~= p.disk
end

local function refuse_write(s, e)
  local now = vim.uv.now()
  if e.refused and now - e.refused < 2000 then
    return -- an autosave would say it over and over
  end
  e.refused = now
  local act = s:action()
  local how = act and (keys.label("accept") .. ": " .. act.label) or "the agent is working"
  util.notify("Agent: not written, the change is not accepted. " .. how, vim.log.levels.WARN)
end

local function watch(s, e)
  local buf = e.buf
  local group = vim.api.nvim_create_augroup(AUGROUP, { clear = true })
  local pending = false
  vim.api.nvim_buf_attach(buf, false, {
    on_lines = function()
      if s.live ~= e then
        return true
      elseif not pending then
        pending = true
        vim.schedule(function()
          pending = false
          update(s, e)
        end)
      end
    end,
  })
  -- Every way to write the buffer, all of it or a part, by hand or by an autosave.
  vim.api.nvim_create_autocmd({ "BufWriteCmd", "FileWriteCmd", "FileAppendCmd" }, {
    group = group,
    buffer = buf,
    callback = function()
      refuse_write(s, e)
    end,
  })
  -- The file was changed by something else. Neovim would offer to load it over the change.
  vim.api.nvim_create_autocmd("FileChangedShell", {
    group = group,
    buffer = buf,
    callback = function()
      vim.v.fcs_choice = ""
      vim.schedule(function()
        if s.live == e then
          s:file_changed()
        end
      end)
    end,
  })
  -- With :edit! or :bdelete!. The text is still there at this point.
  vim.api.nvim_create_autocmd({ "BufUnload", "BufWipeout" }, {
    group = group,
    buffer = buf,
    callback = function()
      if s.live == e then
        M.sync(s)
        M.forget(s)
        vim.schedule(function()
          s:change_lost()
        end)
      end
    end,
  })
  vim.api.nvim_create_autocmd({ "WinEnter", "BufWinEnter", "WinResized", "WinClosed", "TabEnter" }, {
    group = group,
    callback = function()
      vim.schedule(function()
        update(s, e)
      end)
    end,
  })
  vim.api.nvim_create_autocmd("WinScrolled", {
    group = group,
    callback = vim.schedule_wrap(function()
      if s.live == e then
        sync_badge(s, e)
      end
    end),
  })
  -- Quitting must not trip over text that the user never touched, but it does over theirs.
  vim.api.nvim_create_autocmd("ExitPre", {
    group = group,
    callback = function()
      M.sync(s)
      if s.live ~= e then
        return
      elseif e.p.user_edited then
        vim.schedule(function()
          s:quit_refused()
        end)
        return
      end
      M.leave(s)
      -- Only runs when something else kept Neovim from quitting.
      vim.schedule(function()
        if not s.closed and not s.live and s.proposal == e.p and vim.v.exiting == vim.NIL then
          s:place()
        end
      end)
    end,
  })
  -- The "-" of a removed line is in the columns at the left, which can change at any time.
  vim.api.nvim_set_decoration_provider(GUTTER_NS, {
    on_win = function(_, win, b)
      if b == buf and s.live == e and win == shown_in(buf) and gutter(buf) ~= e.gutter then
        vim.schedule(function()
          update(s, e)
        end)
      end
      return false
    end,
  })
end

-- In and out ---------------------------------------------------------------------

--- Run `fn` in the buffer without undo, which also drops the undo history it has.
local function without_undo(buf, fn)
  local levels = vim.bo[buf].undolevels
  vim.bo[buf].undolevels = -1
  local ok, err = pcall(fn)
  vim.bo[buf].undolevels = levels
  assert(ok, err)
end

--- Put the change into its buffer.
--- @return boolean ok, string|nil err
function M.enter(s)
  local p = s.proposal
  local buf = p.bufnr
  if not vim.api.nvim_buf_is_valid(buf) then
    buf = vim.fn.bufadd(p.file)
    p.bufnr = buf
  end
  if not vim.api.nvim_buf_is_loaded(buf) and not pcall(vim.fn.bufload, buf) then
    return false, p.rel .. " could not be loaded"
  elseif not vim.bo[buf].modifiable or vim.bo[buf].readonly then
    return false, p.rel .. " is not modifiable"
  end
  local cur = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local same = util.lines_equal(cur, p.base_lines)
  if not same and (vim.bo[buf].modified or util.read(p.file) ~= p.disk) then
    return false, p.rel .. " changed since the change was made"
  end

  local e = { p = p, buf = buf, base_lines = p.base_lines, undofile = vim.fn.tempname() }
  if same then
    vim.api.nvim_buf_call(buf, function()
      pcall(vim.cmd, "silent wundo! " .. vim.fn.fnameescape(e.undofile))
    end)
  end
  -- Undo stops at the change as it was proposed.
  without_undo(buf, function()
    proposal.replace(buf, cur, p.new_lines)
  end)
  vim.bo[buf].modified = true
  s.live = e
  M.sync(s)
  M.render(e)
  watch(s, e)
  sync_badge(s, e)
  return true
end

--- Stop looking after the buffer and leave its text alone.
function M.forget(s)
  local e = s.live
  if not e then
    return
  end
  s.live = nil
  pcall(vim.api.nvim_del_augroup_by_name, AUGROUP)
  vim.api.nvim_set_decoration_provider(GUTTER_NS, {})
  close_badge(e)
  if e.badge_buf and vim.api.nvim_buf_is_valid(e.badge_buf) then
    pcall(vim.api.nvim_buf_delete, e.badge_buf, { force = true })
  end
  if vim.api.nvim_buf_is_valid(e.buf) then
    vim.api.nvim_buf_clear_namespace(e.buf, M.ns, 0, -1)
  end
  return e
end

--- Take the change out of the buffer: the text of the file, its undo history and its unsaved
--- state are back. The proposal keeps the version that the user left.
function M.leave(s)
  M.sync(s)
  local e = M.forget(s)
  if not e then
    return
  end
  local buf, p = e.buf, e.p
  if vim.api.nvim_buf_is_loaded(buf) then
    without_undo(buf, function()
      proposal.replace(buf, p.new_lines, e.base_lines)
      -- Also when there is nothing to replace, or undo would bring the change back.
      local first = vim.api.nvim_buf_get_lines(buf, 0, 1, false)
      vim.api.nvim_buf_set_lines(buf, 0, 1, false, first)
    end)
    if vim.uv.fs_stat(e.undofile) then
      vim.api.nvim_buf_call(buf, function()
        pcall(vim.cmd, "silent rundo " .. vim.fn.fnameescape(e.undofile))
      end)
    end
    vim.bo[buf].modified = p.modified
    if p.changed_on_disk and not p.modified and vim.uv.fs_stat(p.file) then
      M.reload(buf)
    end
  end
  vim.fn.delete(e.undofile)
end

--- Load the file again. Only for a buffer without unsaved text.
function M.reload(buf)
  vim.api.nvim_buf_call(buf, function()
    vim.cmd("silent edit!")
  end)
end

--- The buffer is where the user types right now, so its text must not change under them.
function M.typing_in(root, file)
  local buf = vim.api.nvim_get_current_buf()
  if vim.api.nvim_get_mode().mode == "n" or vim.bo[buf].buftype ~= "" then
    return false
  end
  local name = vim.api.nvim_buf_get_name(buf)
  return name ~= "" and util.realpath(name) == util.resolve_in_root(root, file)
end

--- Show the change and go to its first line.
--- @param focus boolean move the cursor there
function M.show(s, focus)
  local chunk = proposal.chunks(s.proposal)[1] or { line = 1, above = 0 }
  s.proposal.seen = true
  return nav.show(s.proposal.bufnr, chunk.line, focus, chunk.above)
end

return M
