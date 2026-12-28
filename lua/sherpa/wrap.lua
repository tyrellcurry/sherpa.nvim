--- Row breaks for the Chat log and the Message box. The window could wrap by itself ('linebreak' and
--- 'breakindent'), but then the cells it leaves blank take the color of the code next to
--- them. Here the breaks are known, so the caller can fill those cells itself.
local M = {}

local STRONG = { ["/"] = true, ["\\"] = true }
local WEAK = {}
for c in ("._-,:;=?&|"):gmatch(".") do
  WEAK[c] = true
end

--- Break `line` into rows of `width` cells. Words stay whole when they fit in a row.
--- Longer ones break after a slash, else after other punctuation, else anywhere.
--- @param indent integer cells left blank at the start of every row but the first
--- @param lead integer|nil cells left blank at the start of the first row
--- @param span integer|nil cells from one row to the next, when they are more than the width
--- @return table rows list of { from, to, pad }: byte offsets, end exclusive, and the
--- cells left blank after the text. It also has the values it was made for.
function M.rows(line, width, indent, tabstop, lead, span)
  lead = lead or 0
  local rows = { width = width, indent = indent, tabstop = tabstop, lead = lead }
  if not line:find("\t", 1, true) and lead + vim.fn.strdisplaywidth(line) <= width then
    rows[1] = { 0, #line, 0 }
    return rows
  end
  local chars, byte = {}, 0
  for _, c in ipairs(vim.fn.split(line, "\\zs")) do
    chars[#chars + 1] = { text = c, from = byte, space = c == " " or c == "\t" }
    byte = byte + #c
  end
  chars[#chars + 1] = { from = byte }

  local function cells(i, col)
    if chars[i].text == "\t" then
      return tabstop - col % tabstop
    end
    return vim.fn.strdisplaywidth(chars[i].text)
  end
  --- Whether the word at `i` fits in a row of its own.
  local function fits(i)
    local n = indent
    while chars[i].text and not chars[i].space do
      n = n + cells(i, n)
      if n > width then
        return false
      end
      i = i + 1
    end
    return true
  end

  local first, i, col = 1, 1, lead
  local word, strong, weak, seen -- break candidates in this row, as { index, col }
  while chars[i].text do
    local c = chars[i]
    -- Tab stops count from the start of the line, over all the rows before this one.
    local w = cells(i, #rows * (span or width) + col)
    if col + w > width and i > first then
      local at = strong or weak or { i, col }
      if word and (fits(word[1]) or not (strong or weak)) then
        at = word
      end
      rows[#rows + 1] = { chars[first].from, chars[at[1]].from, width - at[2] }
      first, i, col = at[1], at[1], indent
      word, strong, weak, seen = nil, nil, nil, false
    else
      col, i = col + w, i + 1
      if c.space then
        strong, weak = nil, nil
        word = seen and { i, col } or nil
      else
        seen = true
        strong = STRONG[c.text] and { i, col } or strong
        weak = WEAK[c.text] and { i, col } or weak
      end
    end
  end
  rows[#rows + 1] = { chars[first].from, byte, 0 }
  return rows
end

--- The characters of row `i` as { byte offset, first cell, cell after the last }.
local function cells_of(line, rows, i)
  local out, byte, col = {}, rows[i][1], i > 1 and rows.indent or rows.lead
  local before = (i - 1) * rows.width -- tab stops count from the start of the line
  for _, c in ipairs(vim.fn.split(line:sub(rows[i][1] + 1, rows[i][2]), "\\zs")) do
    local w = c == "\t" and rows.tabstop - (before + col) % rows.tabstop or vim.fn.strdisplaywidth(c)
    out[#out + 1] = { byte, col, col + w }
    byte, col = byte + #c, col + w
  end
  return out
end

--- The cell in row `i` at which the character at `byte` starts.
function M.column(line, rows, i, byte)
  local found = 0
  for _, c in ipairs(cells_of(line, rows, i)) do
    if c[1] <= byte then
      found = c[2]
    end
  end
  return found
end

--- The blanks at the end of row `i`: the byte offset of the first one and their cells.
function M.trailing(line, rows, i)
  local from, n = rows[i][2], 0
  for _, c in ipairs(cells_of(line, rows, i)) do
    if line:sub(c[1] + 1, c[1] + 1):find("%s") then
      from, n = n == 0 and c[1] or from, n + c[3] - c[2]
    else
      from, n = rows[i][2], 0
    end
  end
  return from, n
end

--- The byte offset of the character at `cell` in row `i`, or of the one closest to it.
function M.byte(line, rows, i, cell)
  local found = rows[i][1]
  for _, c in ipairs(cells_of(line, rows, i)) do
    if c[2] <= cell then
      found = c[1]
    end
  end
  return found
end

return M
