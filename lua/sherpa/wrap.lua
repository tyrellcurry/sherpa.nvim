--- Row breaks for the Comms log. The window could wrap by itself ('linebreak' and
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
--- @return table rows list of { from, to, pad }: byte offsets, end exclusive, and the
--- cells left blank after the text
function M.rows(line, width, indent, tabstop)
  if not line:find("\t", 1, true) and vim.fn.strdisplaywidth(line) <= width then
    return { { 0, #line, 0 } }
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

  local rows = {}
  local first, i, col = 1, 1, 0
  local word, strong, weak, seen -- break candidates in this row, as { index, col }
  while chars[i].text do
    local c = chars[i]
    -- Tab stops count from the start of the line, over all the rows before this one.
    local w = cells(i, #rows * width + col)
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

return M
