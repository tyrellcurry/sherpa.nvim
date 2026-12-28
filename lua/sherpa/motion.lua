--- j and k by displayed row in the sidebar, in Normal and Visual mode. gj and gk cannot do
--- it: the blanks that wrap the log are virtual text that belongs to the next character, so
--- they skip a row, or stay where they are, whenever the column is past the end of a row.
local wrap = require("sherpa.wrap")

local M = {}

-- The column to keep, and where the last motion left the cursor: any other move ends it.
local want, left

--- The row `col` is in.
local function row_at(rows, col)
  for i = #rows, 2, -1 do
    if col >= rows[i][1] then
      return i
    end
  end
  return 1
end

--- @param rows_of fun(lnum): table how a line is wrapped, see wrap.rows
--- @param first integer the first line the cursor may be on
function M.move(by, rows_of, first)
  local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
  local last = vim.api.nvim_buf_line_count(buf)
  local lnum, col = unpack(vim.api.nvim_win_get_cursor(win))
  local function line(l)
    return vim.api.nvim_buf_get_lines(buf, l - 1, l, false)[1]
  end

  local rows = rows_of(lnum)
  local at = row_at(rows, col)
  local here = table.concat({ win, lnum, col }, " ")
  if left ~= here then
    want = math.huge -- after $
    if vim.fn.winsaveview().curswant < vim.v.maxcol then
      want = wrap.column(line(lnum), rows, at, col)
    end
  end

  local step = by < 0 and -1 or 1
  for _ = 1, math.abs(by) do
    if rows[at + step] then
      at = at + step
    elseif lnum + step < first or lnum + step > last then
      break
    else
      lnum = lnum + step
      rows = rows_of(lnum)
      at = step > 0 and 1 or #rows
    end
  end
  col = wrap.byte(line(lnum), rows, at, want)
  vim.api.nvim_win_set_cursor(win, { lnum, col })
  left = table.concat({ win, lnum, col }, " ")
end

return M
