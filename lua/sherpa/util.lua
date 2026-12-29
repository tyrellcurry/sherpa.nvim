local M = {}

M.diff = (vim.text and vim.text.diff) or vim.diff

--- An empty buffer is a single empty line; treat it as empty text.
function M.to_text(lines)
  if #lines == 0 or (#lines == 1 and lines[1] == "") then
    return ""
  end
  return table.concat(lines, "\n") .. "\n"
end

function M.to_lines(text)
  if text == "" then
    return { "" }
  end
  if text:sub(-1) == "\n" then
    text = text:sub(1, -2)
  end
  return vim.split(text, "\n", { plain = true })
end

function M.lines_equal(a, b)
  if #a ~= #b then
    return false
  end
  for i = 1, #a do
    if a[i] ~= b[i] then
      return false
    end
  end
  return true
end

--- Whether a value can go to a command as one argument. It must not read as another flag.
function M.is_arg(value)
  return type(value) == "string" and #value <= 200 and value:find("^%w[%w%._:/@%[%]%-]*$") ~= nil
end

function M.truncate(s, max)
  if #s <= max then
    return s
  end
  return s:sub(1, max) .. " [truncated]"
end

--- The bytes of a file, or nil when it is not there.
function M.read(path)
  local fd = io.open(path, "rb")
  if not fd then
    return nil
  end
  local text = fd:read("*a")
  fd:close()
  return text
end

function M.realpath(path)
  return vim.fs.normalize(vim.uv.fs_realpath(path) or path)
end

--- The part of a message that fits on the command line. Neovim stops at a hit-enter prompt
--- for a longer one.
function M.fit(msg)
  local room = math.max(1, (vim.o.cmdheight - 1) * vim.o.columns + vim.v.echospace)
  local line = msg:match("[^\n]*")
  local out = line == msg and line or line .. "…"
  while vim.fn.strdisplaywidth(out) > room and line ~= "" do
    line = vim.fn.strcharpart(line, 0, vim.fn.strcharlen(line) - 1)
    out = line .. "…"
  end
  return out
end

--- Tell the user something that the sidebar or the badge of the change also says. Without a
--- notification plugin it goes to the command line, so it is cut to fit there. A second one
--- right after it would stop Neovim at a hit-enter prompt, so there is one per action.
function M.notify(msg, level)
  if debug.getinfo(vim.notify, "S").source:find("vim/_", 1, true) then
    msg = M.fit(msg)
  end
  vim.notify(msg, level)
end

--- Path relative to root when inside it, otherwise unchanged.
function M.rel(root, path)
  if path:sub(1, #root + 1) == root .. "/" then
    return path:sub(#root + 2)
  end
  return path
end

--- Resolve an agent supplied path and require it to stay inside root.
--- @return string|nil abs, string|nil err
function M.resolve_in_root(root, file)
  if type(file) ~= "string" or file == "" then
    return nil, "missing file path"
  end
  local abs = file:sub(1, 1) == "/" and file or (root .. "/" .. file)
  abs = vim.fs.normalize(abs)
  -- Follow symlinks on the deepest existing ancestor so links cannot escape.
  local existing, rest = abs, {}
  while existing ~= "/" and not vim.uv.fs_lstat(existing) do
    table.insert(rest, 1, vim.fs.basename(existing))
    existing = vim.fs.dirname(existing)
  end
  local real = M.realpath(existing)
  if #rest > 0 then
    real = real .. "/" .. table.concat(rest, "/")
  end
  if real:sub(1, #root + 1) ~= root .. "/" then
    return nil, "path is outside the working directory: " .. file
  end
  return real
end

function M.unified(a_lines, b_lines)
  return M.diff(M.to_text(a_lines), M.to_text(b_lines), { result_type = "unified", ctxlen = 3 }) or ""
end

return M
