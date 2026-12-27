--- Edit mode: the proposal is put into the real buffer so it can be edited in place
--- with everything the buffer normally has (syntax, LSP, your mappings).
---
--- The original buffer text, its unsaved state and its undo history are kept and put
--- back when edit mode ends, and writes are refused while it lasts, so neither the
--- buffer nor the file on disk can end up with text that was never accepted.
local config = require("sherpa.config")
local nav = require("sherpa.nav")
local proposal = require("sherpa.proposal")
local util = require("sherpa.util")

local M = {}

M.ns = vim.api.nvim_create_namespace("sherpa_edit")
local AUGROUP = "SherpaEdit"

local function key()
  local m = config.options.mappings
  return m and m.prefix and (m.prefix .. "e") or ":Sherpa edit"
end

local function hunks(a, b)
  return util.diff(util.to_text(a), util.to_text(b), { result_type = "indices" }) or {}
end

--- Orange `+` in the gutter for every line that differs from the file as it was,
--- and a subtle fill on the lines the user changed relative to the agent's proposal.
function M.render(e)
  local buf = e.buf
  if not vim.api.nvim_buf_is_loaded(buf) then
    return
  end
  vim.api.nvim_buf_clear_namespace(buf, M.ns, 0, -1)
  local cur = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local last = #cur - 1
  local mine = {}
  for _, h in ipairs(hunks(e.p.agent_lines, cur)) do
    for row = h[3] - 1, h[3] + h[4] - 2 do
      mine[row] = true
    end
  end
  local signed = {}
  local function sign(row, text)
    row = math.min(math.max(row, 0), last)
    if not signed[row] then
      signed[row] = true
      vim.api.nvim_buf_set_extmark(buf, M.ns, row, 0, {
        sign_text = text,
        sign_hl_group = "SherpaEditSign",
        line_hl_group = mine[row] and "SherpaUserEdit" or nil,
        priority = 200,
      })
    end
  end
  for _, h in ipairs(hunks(e.base_lines, cur)) do
    local sb, cb = h[3], h[4]
    if cb == 0 then
      sign(sb - 1, "-")
    end
    for row = sb - 1, sb + cb - 2 do
      sign(row, "+")
    end
  end
  for row in pairs(mine) do
    -- A user change that puts a line back to the original still gets the fill.
    if not signed[row] and row <= last then
      vim.api.nvim_buf_set_extmark(buf, M.ns, row, 0, { line_hl_group = "SherpaUserEdit", priority = 200 })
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

--- Keep a small EDIT badge in the top right corner of the window showing the buffer.
function M.sync_badge(e)
  local target
  local cur = vim.api.nvim_get_current_win()
  if vim.api.nvim_win_get_buf(cur) == e.buf and vim.api.nvim_win_get_config(cur).relative == "" then
    target = cur
  else
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.api.nvim_win_get_buf(w) == e.buf and vim.api.nvim_win_get_config(w).relative == "" then
        target = w
        break
      end
    end
  end
  if not target then
    return close_badge(e)
  end
  if not (e.badge_buf and vim.api.nvim_buf_is_valid(e.badge_buf)) then
    local label, hint = " EDIT ", " " .. key() .. " finish and review "
    e.badge_buf = vim.api.nvim_create_buf(false, true)
    vim.b[e.badge_buf].sherpa = true
    vim.bo[e.badge_buf].bufhidden = "wipe"
    vim.api.nvim_buf_set_lines(e.badge_buf, 0, -1, false, { label .. hint })
    vim.api.nvim_buf_set_extmark(e.badge_buf, M.ns, 0, 0, { end_col = #label, hl_group = "SherpaEditBadge" })
    vim.api.nvim_buf_set_extmark(e.badge_buf, M.ns, 0, #label, { end_col = #label + #hint, hl_group = "SherpaEditHint" })
    e.badge_width = #label + #hint
  end
  local width = math.min(e.badge_width, math.max(1, vim.api.nvim_win_get_width(target)))
  local cfg = {
    relative = "win",
    win = target,
    anchor = "NE",
    row = 0,
    col = vim.api.nvim_win_get_width(target),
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
      vim.wo[win].winhighlight = "Normal:SherpaEditHint"
    end
  end
end

-- Enter and leave ------------------------------------------------------------

function M.active(s)
  return s.editing ~= nil
end

--- @return boolean ok, string|nil err
function M.enter(s)
  local p = s.proposal
  local buf = p.bufnr
  if not vim.api.nvim_buf_is_loaded(buf) then
    return false, "the target buffer is gone"
  end
  if not vim.bo[buf].modifiable or vim.bo[buf].readonly then
    return false, "the target buffer is not modifiable"
  end

  -- Use the window that already shows the file, exactly where it is.
  local win = vim.api.nvim_get_current_win()
  if vim.api.nvim_win_get_buf(win) ~= buf or vim.api.nvim_win_get_config(win).relative ~= "" then
    win = nav.editor_win(buf)
    if vim.api.nvim_win_get_buf(win) ~= buf then
      nav.show(buf, proposal.first_line(p), true)
    else
      vim.api.nvim_set_current_win(win)
    end
  end

  local e = {
    p = p,
    buf = buf,
    base_lines = p.base_lines,
    modified = vim.bo[buf].modified,
    undofile = vim.fn.tempname(),
  }
  vim.api.nvim_buf_call(buf, function()
    pcall(vim.cmd, "silent wundo! " .. vim.fn.fnameescape(e.undofile))
  end)
  s.editing = e
  proposal.replace(buf, e.base_lines, p.new_lines)
  M.render(e)
  M.sync_badge(e)

  local group = vim.api.nvim_create_augroup(AUGROUP, { clear = true })
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "TextChangedP" }, {
    group = group,
    buffer = buf,
    callback = function()
      M.render(e)
    end,
  })
  vim.api.nvim_create_autocmd("BufWriteCmd", {
    group = group,
    buffer = buf,
    callback = function()
      vim.notify(
        "Sherpa: nothing was written. This buffer holds a proposal that is not accepted yet; finish with "
          .. key()
          .. " first.",
        vim.log.levels.WARN
      )
    end,
  })
  vim.api.nvim_create_autocmd({ "BufUnload", "BufWipeout" }, {
    group = group,
    buffer = buf,
    callback = function()
      M.abandon(s)
    end,
  })
  vim.api.nvim_create_autocmd({ "WinEnter", "BufWinEnter", "WinResized", "WinClosed", "TabEnter" }, {
    group = group,
    callback = function()
      vim.schedule(function()
        if s.editing == e then
          M.sync_badge(e)
        end
      end)
    end,
  })
  -- Quitting must not trip over text that was never accepted.
  vim.api.nvim_create_autocmd("ExitPre", {
    group = group,
    callback = function()
      if s.editing == e then
        s:finish_edit({ review = false })
      end
    end,
  })
  return true
end

local function teardown(e)
  pcall(vim.api.nvim_del_augroup_by_name, AUGROUP)
  close_badge(e)
  if vim.api.nvim_buf_is_valid(e.buf) then
    vim.api.nvim_buf_clear_namespace(e.buf, M.ns, 0, -1)
  end
end

--- The buffer went away under edit mode. Nothing was written, nothing is restored.
function M.abandon(s)
  local e = s.editing
  if e then
    s.editing = nil
    teardown(e)
    vim.fn.delete(e.undofile)
  end
end

--- Leave edit mode: put the original text, undo history and unsaved state back.
--- @return string[]|nil lines the text the user left in the buffer
function M.leave(s)
  local e = s.editing
  if not e then
    return nil
  end
  s.editing = nil
  teardown(e)
  local buf = e.buf
  if not vim.api.nvim_buf_is_loaded(buf) then
    vim.fn.delete(e.undofile)
    return nil
  end
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  proposal.replace(buf, lines, e.base_lines)
  vim.api.nvim_buf_call(buf, function()
    if vim.uv.fs_stat(e.undofile) then
      pcall(vim.cmd, "silent rundo " .. vim.fn.fnameescape(e.undofile))
    else
      -- There was no undo history before edit mode: leave none behind.
      local ul = vim.bo.undolevels
      vim.bo.undolevels = -1
      local first = vim.api.nvim_buf_get_lines(buf, 0, 1, false)
      vim.api.nvim_buf_set_lines(buf, 0, 1, false, first)
      vim.bo.undolevels = ul
    end
  end)
  vim.fn.delete(e.undofile)
  vim.bo[buf].modified = e.modified
  return lines
end

return M
