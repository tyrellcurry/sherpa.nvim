--- Line based three way merge, used to take session changes back out of a file
--- without touching anything else that changed in it.
local util = require("sherpa.util")

local M = {}

local function norm(lines)
  if #lines == 1 and lines[1] == "" then
    return {}
  end
  return lines
end

--- Changes from a to b as { s, e, repl }: replace a[s+1 .. e] with repl (s is 0-based).
local function changes(a, b)
  local out = {}
  for _, h in ipairs(util.diff(util.to_text(a), util.to_text(b), { result_type = "indices" }) or {}) do
    local sa, ca, sb, cb = unpack(h)
    local s = ca == 0 and sa or sa - 1
    out[#out + 1] = { s = s, e = s + ca, repl = cb > 0 and vim.list_slice(b, sb, sb + cb - 1) or {} }
  end
  return out
end

local function same(a, b)
  return a.s == b.s and a.e == b.e and util.lines_equal(a.repl, b.repl)
end

--- Merge the changes base->ours and base->theirs. Changes that overlap or touch are a
--- conflict unless both sides made the identical change.
--- @return string[]|nil lines, integer|nil conflict line in ours
function M.merge3(base, ours, theirs)
  base, ours, theirs = norm(base), norm(ours), norm(theirs)
  local A, B = changes(base, ours), changes(base, theirs)
  local edits, i, j = {}, 1, 1
  local shift = 0 -- base line -> ours line, for reporting
  while A[i] or B[j] do
    local a, b = A[i], B[j]
    if a and b and same(a, b) then
      edits[#edits + 1] = a
      i, j = i + 1, j + 1
    elseif a and b and a.s <= b.e and b.s <= a.e then
      return nil, math.max(1, math.min(a.s, b.s) + shift + 1)
    elseif a and (not b or a.s < b.s) then
      edits[#edits + 1] = a
      shift = shift + #a.repl - (a.e - a.s)
      i = i + 1
    else
      edits[#edits + 1] = b
      j = j + 1
    end
  end
  local out = vim.list_slice(base)
  for k = #edits, 1, -1 do
    local e = edits[k]
    for _ = e.s + 1, e.e do
      table.remove(out, e.s + 1)
    end
    for n = #e.repl, 1, -1 do
      table.insert(out, e.s + 1, e.repl[n])
    end
  end
  return out
end

--- Undo every step ({ before, after } line snapshots, oldest first) in lines.
--- @return string[]|nil lines, integer|nil conflict line
function M.revert(lines, steps)
  local cur = lines
  for k = #steps, 1, -1 do
    local res, at = M.merge3(steps[k].after, cur, steps[k].before)
    if not res then
      return nil, at
    end
    cur = res
  end
  return norm(cur)
end

return M
