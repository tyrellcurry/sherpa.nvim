--- Tracks what the session applied, so that exactly that can be taken back out.
--- Every accept records the buffer text before and after. Reverting replays those
--- snapshots in reverse as three way merges: text the session did not write is
--- never part of what gets removed, and anything that cannot be separated
--- cleanly makes the whole rollback refuse before a single byte is changed.
local merge = require("sherpa.merge")
local proposal = require("sherpa.proposal")
local util = require("sherpa.util")

local M = {}

local function loaded(buf)
  return buf and vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_is_loaded(buf)
end

local function empty(lines)
  return #lines == 0 or (#lines == 1 and lines[1] == "")
end

--- Lines of the file on disk as a buffer would hold them, or nil when it is missing.
local function disk_lines(rec)
  if not vim.uv.fs_stat(rec.file) then
    return nil
  end
  local ok, lines = pcall(vim.fn.readfile, rec.file)
  if not ok then
    return nil
  end
  if loaded(rec.bufnr) and vim.bo[rec.bufnr].fileformat == "dos" then
    for i, l in ipairs(lines) do
      lines[i] = l:gsub("\r$", "")
    end
  end
  return #lines == 0 and { "" } or lines
end

--- Call before a proposal is applied.
function M.before(s, p)
  local rec = s.changes[p.file]
  if rec then
    rec.bufnr = p.bufnr
    return rec
  end
  local existed = vim.uv.fs_stat(p.file) ~= nil
  rec = {
    file = p.file,
    rel = p.rel,
    bufnr = p.bufnr,
    existed = existed,
    pre_unsaved = vim.bo[p.bufnr].modified,
    steps = {},
    new_dirs = {},
  }
  rec.orig_disk = existed and (rec.pre_unsaved and disk_lines(rec) or vim.list_slice(p.base_lines)) or nil
  if not existed then
    local dir = vim.fs.dirname(p.file)
    while #dir > #s.root and not vim.uv.fs_stat(dir) do
      table.insert(rec.new_dirs, dir)
      dir = vim.fs.dirname(dir)
    end
  end
  return rec
end

--- Call after a proposal was applied to its buffer.
function M.after(s, p, rec, written)
  if not s.changes[p.file] then
    s.changes[p.file] = rec
    table.insert(s.change_order, p.file)
  end
  table.insert(rec.steps, {
    title = p.title,
    before = vim.list_slice(p.base_lines),
    after = vim.api.nvim_buf_get_lines(p.bufnr, 0, -1, false),
    written = written,
  })
end

function M.counts(s)
  local steps = 0
  for _, f in ipairs(s.change_order) do
    steps = steps + #s.changes[f].steps
  end
  return steps, #s.change_order
end

--- Everything the session applied, as one diff per accepted change.
function M.diff(s)
  local out = {}
  for _, f in ipairs(s.change_order) do
    local rec = s.changes[f]
    for _, st in ipairs(rec.steps) do
      out[#out + 1] = string.format("### %s: %s\n%s", rec.rel, st.title, util.unified(st.before, st.after))
    end
  end
  return table.concat(out, "\n")
end

--- Write buffers whose only unsaved text is accepted session changes.
--- @return string[] saved, string[] left unsaved because they hold other unsaved work
function M.save(s)
  local saved, left = {}, {}
  for _, f in ipairs(s.change_order) do
    local rec = s.changes[f]
    local buf = rec.bufnr
    if loaded(buf) and vim.bo[buf].modified then
      local last = rec.steps[#rec.steps]
      local mine = not rec.pre_unsaved and util.lines_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), last.after)
      local ok = mine
        and pcall(function()
          vim.fn.mkdir(vim.fs.dirname(rec.file), "p")
          vim.api.nvim_buf_call(buf, function()
            vim.cmd("silent write")
          end)
        end)
      table.insert(ok and saved or left, rec.rel)
    end
  end
  return saved, left
end

local function conflict(rec, why, at)
  return string.format("%s%s: %s", rec.rel, at and (":" .. at) or "", why)
end

--- Work out the whole rollback without changing anything.
--- @return table[] actions, string[] conflicts
function M.preflight(s)
  local actions, conflicts = {}, {}
  for _, f in ipairs(s.change_order) do
    local rec = s.changes[f]
    local on_disk = vim.uv.fs_stat(rec.file) ~= nil
    local act = { rec = rec }
    local why, at

    if not loaded(rec.bufnr) then
      if on_disk then
        rec.bufnr = vim.fn.bufadd(rec.file)
        if not pcall(vim.fn.bufload, rec.bufnr) then
          why = "the file could not be loaded"
        end
      elseif rec.existed then
        why = "the file is gone from disk"
      else
        act.skip = true -- a file the session created and that no longer exists
      end
    elseif rec.existed and not on_disk then
      why = "the file is gone from disk"
    end

    if not why and not act.skip then
      local buf = rec.bufnr
      pcall(vim.cmd.checktime, buf)
      local cur = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      local modified = vim.bo[buf].modified
      local disk = on_disk and disk_lines(rec) or nil
      act.cur = cur
      act.buf_lines, at = merge.revert(cur, rec.steps)
      if not act.buf_lines then
        why = rec.existed and "later edits overlap a session change, so it cannot be separated safely"
          or "this new file has content that did not come from the session"
      elseif not vim.bo[buf].modifiable or vim.bo[buf].readonly then
        why = "the buffer is not modifiable"
      elseif on_disk and not disk then
        why = "the file on disk could not be read"
      elseif not modified and on_disk and not util.lines_equal(disk, cur) then
        why = "the file changed on disk outside Neovim"
      elseif not rec.existed then
        -- A file the session created is only removed when nothing else is in it.
        local d = disk and merge.revert(disk, rec.steps)
        if not empty(act.buf_lines) or (disk and not (d and empty(d))) then
          why = "this new file has content that did not come from the session"
        else
          act.delete = true
        end
      elseif modified then
        -- Unsaved work is in the buffer: the buffer and the disk are reverted separately.
        if rec.orig_disk and util.lines_equal(disk, rec.orig_disk) then
          act.disk_lines = nil -- the session never reached the disk
        else
          local d, dat = merge.revert(disk, rec.steps)
          if not d then
            why, at = "the saved file has edits that overlap a session change", dat
          elseif not util.lines_equal(d, disk) then
            act.disk_lines = d
          end
        end
      else
        act.write = not util.lines_equal(act.buf_lines, cur)
      end
    end

    if why then
      conflicts[#conflicts + 1] = conflict(rec, why, at)
    else
      actions[#actions + 1] = act
    end
  end
  return actions, conflicts
end

local function write(buf)
  -- No autocommands: format on save must not rewrite what is being restored.
  vim.api.nvim_buf_call(buf, function()
    vim.cmd("silent noautocmd write!")
  end)
end

--- Remove the buffer of a file that is gone, or Neovim reports the file as lost. Windows
--- that show it go back to what they had before.
local function drop_buffer(buf)
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    vim.api.nvim_win_call(win, function()
      local before = vim.fn.bufnr("#")
      if before < 1 or before == buf or not vim.bo[before].buflisted then
        before = vim.api.nvim_create_buf(true, false)
      end
      vim.api.nvim_win_set_buf(win, before)
    end)
  end
  vim.api.nvim_buf_delete(buf, { force = true })
end

--- Apply a preflighted rollback. Returns a list of problems (normally empty).
function M.apply(actions)
  local problems = {}
  for _, act in ipairs(actions) do
    local rec, buf = act.rec, act.rec.bufnr
    local ok, err = pcall(function()
      if act.skip then
        return
      end
      if act.delete then
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, {})
        vim.bo[buf].modified = false
        if vim.uv.fs_stat(rec.file) then
          assert(vim.fn.delete(rec.file) == 0, "could not delete the file")
        end
        drop_buffer(buf)
        for _, dir in ipairs(rec.new_dirs) do
          vim.uv.fs_rmdir(dir) -- only succeeds when empty
        end
        return
      end
      if act.disk_lines then
        proposal.replace(buf, act.cur, act.disk_lines)
        write(buf)
        proposal.replace(buf, act.disk_lines, act.buf_lines)
        vim.bo[buf].modified = not util.lines_equal(act.disk_lines, act.buf_lines)
      else
        proposal.replace(buf, act.cur, act.buf_lines)
        if act.write then
          write(buf)
        end
      end
    end)
    if not ok then
      problems[#problems + 1] = rec.rel .. ": " .. tostring(err)
    end
  end
  return problems
end

return M
