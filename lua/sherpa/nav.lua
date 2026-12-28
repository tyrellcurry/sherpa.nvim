--- Follow and explore navigation. Nothing here moves the cursor unless the user asked
--- for it or follow mode applies and the user has stayed where they were.
local M = {}

M.stack = {}
M.last_win = nil -- the code window that was left last, kept by the sidebar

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

--- True for a window with a file, or with a new one. Not a dashboard, a terminal or a list.
local function has_file(win)
  return M.is_code_win(win) and vim.bo[vim.api.nvim_win_get_buf(win)].buftype == ""
end

--- The window the user works in, also while the cursor is in the sidebar or in a dialog.
--- @return integer|nil win
local function work_win()
  local wins = vim.api.nvim_tabpage_list_wins(0)
  local first = { vim.api.nvim_get_current_win() }
  if M.last_win and vim.tbl_contains(wins, M.last_win) then
    first[2] = M.last_win
  end
  first[#first + 1] = vim.fn.win_getid(vim.fn.winnr("#"))
  for _, list in ipairs({ first, wins }) do
    for _, w in ipairs(list) do
      if M.is_code_win(w) then
        return w
      end
    end
  end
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
  local win = work_win()
  if win and not has_file(win) then
    -- Leave a terminal or a list alone when there is a window with a file.
    win = vim.iter(wins):find(has_file) or win
  end
  if win then
    return win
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

--- Where the user is in their code right now, to detect whether they moved while the agent
--- worked. The sidebar does not count: reading Comms is not going somewhere else, and its
--- cursor also moves by itself, with every new message.
function M.snapshot()
  local win = work_win()
  return win and { win = win, buf = vim.api.nvim_win_get_buf(win), cursor = vim.api.nvim_win_get_cursor(win) } or {}
end

function M.moved_since(origin)
  return origin ~= nil and not vim.deep_equal(origin, M.snapshot())
end

--- True when there is nothing in a window to be taken away from: a dashboard, or an empty
--- buffer without a name.
local function is_blank(win)
  local buf = vim.api.nvim_win_get_buf(win)
  if vim.bo[buf].buftype ~= "" then
    return vim.bo[buf].buftype == "nofile"
  end
  return vim.api.nvim_buf_get_name(buf) == "" and not vim.bo[buf].modified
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
--- @param above integer|nil how many virtual lines there are above the line. Those above the
--- first line of a file are only in view when they are asked for.
function M.show(buf, line, focus, above)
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
  if line == 1 and above and above > 0 then
    vim.api.nvim_win_call(win, function()
      vim.fn.winrestview({ topline = 1, topfill = math.min(above, vim.api.nvim_win_get_height(win) - 1) })
    end)
  end
  if focus then
    vim.api.nvim_set_current_win(win)
  end
  return win
end

--- Go to one of `chunks` in buf, counted from the cursor there and around the ends.
--- @param by integer how many chunks to go down, or up when it is negative
--- @return integer index of the chunk
function M.jump(buf, chunks, by)
  local win = M.editor_win(buf)
  local from = vim.api.nvim_win_get_buf(win) == buf and vim.api.nvim_win_get_cursor(win)[1] or 0
  if from == 0 and by < 0 then
    from = math.huge
  end
  local at = by > 0 and 0 or #chunks + 1
  for i, e in ipairs(chunks) do
    if by > 0 and e.line <= from then
      at = i
    elseif by < 0 and e.line >= from then
      at = i
      break
    end
  end
  at = (at + by - 1) % #chunks + 1
  local chunk = chunks[at]
  win = M.show(buf, chunk.line, true, chunk.above)
  -- All of the chunk is in view if it fits, with the lines that are only drawn.
  local height = vim.api.nvim_win_get_height(win)
  vim.cmd("normal! zv")
  if vim.fn.winline() + chunk.rows - 1 > height or vim.fn.winline() <= chunk.above then
    vim.cmd("normal! " .. (chunk.rows + chunk.above < height / 2 and "zz" or "zt"))
  end
  if chunk.above > 0 and chunk.line == 1 then
    vim.fn.winrestview({ topline = 1, topfill = math.min(chunk.above, height - 1) })
  end
  return at
end

--- Automatic follow for a fresh proposal. Returns false when it declined to move anything.
--- The focus stays where it is, so from the sidebar only the code window changes.
--- @param moved boolean whether the user went somewhere else since they asked for it
function M.follow(enabled, moved, buf, line, above)
  local win = work_win()
  if not enabled or (win and not is_blank(win) and moved) then
    return false
  elseif win == vim.api.nvim_get_current_win() and vim.api.nvim_get_mode().mode ~= "n" then
    return false
  end
  M.show(buf, line, false, above)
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
