--- Backtick markup of the Comms panel. This only makes display lines: the session and
--- the agent keep the raw text.
local M = {}

--- Code spans of one line, by the CommonMark rules: a run of backticks is closed by the
--- next run of the same length. Runs without a partner and escaped ones stay as typed.
--- @return string text, table spans list of { first, last } byte offsets, end exclusive
local function inline(line)
  local out, spans, len, at = {}, {}, 0, 1
  local function put(s)
    out[#out + 1] = s
    len = len + #s
  end
  while at <= #line do
    local s, e = line:find("`+", at)
    if not s then
      break
    end
    local slashes = #line:sub(at, s - 1):match("\\*$")
    if slashes % 2 == 1 then
      put(line:sub(at, s)) -- the escaped backtick; more of them may follow
      at = s + 1
    else
      local run, from = e - s + 1, e + 1
      local cs, ce
      repeat
        cs, ce = line:find("`+", from)
        from = (ce or 0) + 1
      until not cs or ce - cs + 1 == run
      put(line:sub(at, s - 1))
      if cs then
        local code = line:sub(e + 1, cs - 1)
        -- One space on both sides only separates the code from the delimiters.
        if code:find("^ .* $") and code:find("%S") then
          code = code:sub(2, -2)
        end
        spans[#spans + 1] = { len, len + #code }
        put(code)
        at = ce + 1
      else
        put(line:sub(s, e))
        at = e + 1
      end
    end
  end
  put(line:sub(at))
  return table.concat(out), spans
end

--- The row of the fence that closes the one opened at `row`, if there is one.
local function closing(lines, row, ticks)
  for i = row + 1, #lines do
    local run = lines[i]:match("^%s*(```+)%s*$")
    if run and #run >= ticks then
      return i
    end
  end
end

--- @return table list of { text, spans = {...} } and, for fenced code, { text, block = true }
function M.lines(text)
  local lines, out, i = vim.split(text, "\n", { plain = true }), {}, 1
  while i <= #lines do
    local indent, run = lines[i]:match("^(%s*)(```+)[^`]*$")
    local last = run and closing(lines, i, #run)
    if last then
      for j = i + 1, last - 1 do
        local code = lines[j]
        -- A fence inside a list item is indented as a whole.
        if indent ~= "" and code:sub(1, #indent) == indent then
          code = code:sub(#indent + 1)
        end
        out[#out + 1] = { code, block = true }
      end
      i = last + 1
    else
      local shown, spans = inline(lines[i])
      out[#out + 1] = { shown, spans = spans }
      i = i + 1
    end
  end
  return out
end

return M
