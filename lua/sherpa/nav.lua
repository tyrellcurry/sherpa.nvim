--- Follow and explore navigation. Nothing here moves the cursor unless the user asked
--- for it or follow mode applies and the user has stayed where they were.
local M = {}

M.stack = {}

function M.reset()
  M.stack = {}
end

function M.is_sherpa_buf(buf)
  return vim.b[buf].sherpa == true
end

--- True for a window that shows the user's own work, not a float or a Sherpa window.
function M.is_code_win(win)
  if not vim.api.nvim_win_is_valid(win) then
    return false
  end
  if vim.api.nvim_win_get_config(win).relative ~= "" then
    return false
  end
  return not M.is_sherpa_buf(vim.api.nvim_win_get_buf(win))
end

--- Pick the window used to show code: never a float, the panel or a Sherpa scratch window.
function M.editor_win(prefer_buf)
  local wins = vim.api.nvim_tabpage_list_wins(0)
  local here = vim.api.nvim_get_current_win()
  if prefer_buf then
    if M.is_code_win(here) and vim.api.nvim_win_get_buf(here) == prefer_buf then
      return here
    end
    for _, w in ipairs(wins) do
      if M.is_code_win(w) and vim.api.nvim_win_get_buf(w) == prefer_buf then
        return w
      end
    end
  end
  local cur = vim.api.nvim_get_current_win()
  if M.is_code_win(cur) then
    return cur
  end
  local prev = vim.fn.win_getid(vim.fn.winnr("#"))
  if prev ~= 0 and M.is_code_win(prev) then
    return prev
  end
  local any
  for _, w in ipairs(wins) do
    if M.is_code_win(w) then
      if vim.bo[vim.api.nvim_win_get_buf(w)].buftype == "" then
        return w
      end
      any = any or w
    end
  end
  if any then
    return any
  end
  -- Only Sherpa is left in this tab: bring back the file that was used last.
  local files = vim.tbl_filter(function(b)
    return b.name ~= "" and vim.bo[b.bufnr].buftype == ""
  end, vim.fn.getbufinfo({ buflisted = 1 }))
  table.sort(files, function(a, b)
    if a.lastused ~= b.lastused then
      return a.lastused > b.lastused
    end
    return a.bufnr > b.bufnr
  end)
  local buf = files[1] and files[1].bufnr or vim.api.nvim_create_buf(true, false)
  return vim.api.nvim_open_win(buf, false, { split = "above", win = -1 })
end

--- Where the user is right now, to detect whether they moved while the agent worked.
function M.snapshot()
  local win = vim.api.nvim_get_current_win()
  return { win = win, buf = vim.api.nvim_win_get_buf(win), cursor = vim.api.nvim_win_get_cursor(win) }
end

function M.moved_since(origin)
  if not origin then
    return false
  end
  local now = M.snapshot()
  return now.win ~= origin.win
    or now.buf ~= origin.buf
    or now.cursor[1] ~= origin.cursor[1]
    or now.cursor[2] ~= origin.cursor[2]
end

local function push(win)
  local view = vim.api.nvim_win_call(win, vim.fn.winsaveview)
  table.insert(M.stack, { win = win, buf = vim.api.nvim_win_get_buf(win), view = view })
  if #M.stack > 50 then
    table.remove(M.stack, 1)
  end
end

--- Show buf at line in the editor window, remembering where that window was.
--- @param focus boolean move the cursor into that window (explicit user request only)
function M.show(buf, line, focus)
  local win = M.editor_win(buf)
  push(win)
  if focus then
    vim.api.nvim_win_call(win, function()
      vim.cmd("normal! m'") -- <C-o> goes back as well
    end)
  end
  if vim.api.nvim_win_get_buf(win) ~= buf then
    vim.api.nvim_win_set_buf(win, buf)
  end
  line = math.min(math.max(line or 1, 1), vim.api.nvim_buf_line_count(buf))
  vim.api.nvim_win_set_cursor(win, { line, 0 })
  if focus then
    vim.api.nvim_set_current_win(win)
  end
  return win
end

--- Go to one of `edits` in buf, counted from the cursor there and around the ends.
--- @param by integer how many edits to go down, or up when it is negative
--- @return integer index of the edit
function M.jump(buf, edits, by)
  local win = M.editor_win(buf)
  local from = vim.api.nvim_win_get_buf(win) == buf and vim.api.nvim_win_get_cursor(win)[1] or 0
  if from == 0 and by < 0 then
    from = math.huge
  end
  local at = by > 0 and 0 or #edits + 1
  for i, e in ipairs(edits) do
    if by > 0 and e.line <= from then
      at = i
    elseif by < 0 and e.line >= from then
      at = i
      break
    end
  end
  at = (at + by - 1) % #edits + 1
  local edit = edits[at]
  win = M.show(buf, edit.line, true)
  -- All of the edit is in view if it fits, with the lines that are only drawn.
  local height = vim.api.nvim_win_get_height(win)
  vim.cmd("normal! zv")
  if vim.fn.winline() + edit.rows - 1 > height or vim.fn.winline() <= edit.above then
    vim.cmd("normal! " .. (edit.rows < height / 2 and "zz" or "zt"))
  end
  if edit.above > 0 then
    vim.fn.winrestview({ topline = 1, topfill = math.min(edit.above, height - 1) })
  end
  return at
end

--- Automatic follow for a fresh proposal. Returns false when it declined to move anything.
function M.follow(enabled, origin, buf, line)
  if not enabled or M.moved_since(origin) or vim.api.nvim_get_mode().mode ~= "n" then
    return false
  end
  M.show(buf, line, false)
  return true
end

function M.open_file(path, line)
  local buf = vim.fn.bufadd(path)
  vim.fn.bufload(buf)
  vim.bo[buf].buflisted = true
  return M.show(buf, line, true)
end

--- Return to the position before the last follow or explore jump.
function M.back()
  while #M.stack > 0 do
    local e = table.remove(M.stack)
    if vim.api.nvim_win_is_valid(e.win) and vim.api.nvim_buf_is_valid(e.buf) then
      vim.api.nvim_win_set_buf(e.win, e.buf)
      vim.api.nvim_win_call(e.win, function()
        vim.fn.winrestview(e.view)
      end)
      vim.api.nvim_set_current_win(e.win)
      return true
    end
  end
  return false
end

return M
