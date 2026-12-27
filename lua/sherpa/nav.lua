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

local function is_candidate(win)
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
  if prefer_buf then
    for _, w in ipairs(wins) do
      if is_candidate(w) and vim.api.nvim_win_get_buf(w) == prefer_buf then
        return w
      end
    end
  end
  local cur = vim.api.nvim_get_current_win()
  if is_candidate(cur) then
    return cur
  end
  local prev = vim.fn.win_getid(vim.fn.winnr("#"))
  if prev ~= 0 and is_candidate(prev) then
    return prev
  end
  local any
  for _, w in ipairs(wins) do
    if is_candidate(w) then
      if vim.bo[vim.api.nvim_win_get_buf(w)].buftype == "" then
        return w
      end
      any = any or w
    end
  end
  if any then
    return any
  end
  return vim.api.nvim_open_win(vim.api.nvim_create_buf(true, false), false, { split = "above", win = -1 })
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
