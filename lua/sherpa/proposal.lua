local util = require("sherpa.util")
local config = require("sherpa.config")

local M = {}

local function count_plain(text, needle)
  local n, from = 0, 1
  while true do
    local s, e = text:find(needle, from, true)
    if not s then
      return n
    end
    n = n + 1
    from = e + 1
  end
end

--- Apply search/replace edits to text. Every search must match exactly once.
--- @return string|nil text, string|nil err
function M.apply_edits(text, edits)
  for i, e in ipairs(edits) do
    local n = count_plain(text, e.search)
    if n == 0 then
      return nil, string.format("edit %d: search text was not found in the current file", i)
    elseif n > 1 then
      return nil, string.format("edit %d: search text matches %d places, it must match exactly once", i, n)
    end
    local s, en = text:find(e.search, 1, true)
    text = text:sub(1, s - 1) .. e.replace .. text:sub(en + 1)
  end
  return text
end

--- Turn a validated change response into a proposal. Reads the buffer, never modifies it.
--- @return table|nil proposal, string|nil err
function M.build(session, obj)
  local abs, err = util.resolve_in_root(session.root, obj.file)
  if not abs then
    return nil, err
  end
  local stat = vim.uv.fs_stat(abs)
  if stat and stat.type ~= "file" then
    return nil, "not a regular file: " .. obj.file
  end

  local bufnr = vim.fn.bufadd(abs)
  if not vim.api.nvim_buf_is_loaded(bufnr) then
    local ok, lerr = pcall(vim.fn.bufload, bufnr)
    if not ok then
      return nil, "could not load " .. obj.file .. ": " .. tostring(lerr)
    end
  end
  vim.bo[bufnr].buflisted = true
  if not vim.bo[bufnr].modified then
    pcall(vim.cmd, "silent! checktime " .. bufnr) -- the agent read the file on disk
  end
  local base = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local base_text = util.to_text(base)

  local new_text
  if obj.create then
    if stat or base_text ~= "" then
      return nil, "cannot create " .. obj.file .. ": it already exists, use edits instead"
    end
    new_text = obj.content
  else
    if not stat and base_text == "" then
      return nil, "file does not exist: " .. obj.file .. ' (use "create" for new files)'
    end
    new_text, err = M.apply_edits(base_text, obj.edits)
    if not new_text then
      return nil, err
    end
  end
  if new_text ~= "" and new_text:sub(-1) ~= "\n" then
    new_text = new_text .. "\n"
  end
  if new_text == base_text then
    return nil, "the proposed change does not modify the file"
  end

  local step = tonumber(obj.step)
  local steps = session.plan and session.plan.steps or {}
  if not step or not steps[step] or steps[step].review or steps[step].status == "done" then
    step = nil
    for i, st in ipairs(steps) do
      if st.status ~= "done" then
        step = i
        break
      end
    end
  end

  return {
    file = abs,
    rel = util.rel(session.root, abs),
    bufnr = bufnr,
    -- What the buffer and the file had, and whether the buffer had unsaved text in it.
    base_lines = base,
    disk = util.read(abs),
    modified = vim.bo[bufnr].modified,
    -- The current version, with what the user changed in it, and the one of the agent.
    new_lines = util.to_lines(new_text),
    agent_lines = util.to_lines(new_text),
    reviewed = nil, -- the last version that the agent reviewed after an edit
    is_new = not stat,
    step = step or #steps,
    step_complete = obj.step_complete ~= false,
    title = obj.title,
    explanation = type(obj.explanation) == "string" and obj.explanation or "",
    seen = false, -- whether the user had it in a window
    changed_on_disk = false,
    user_edited = false,
  }
end

function M.hunks(p)
  return util.diff(util.to_text(p.base_lines), util.to_text(p.new_lines), { result_type = "indices" }) or {}
end

--- The changed chunks as places in the buffer that has the change in it, from the top: the line
--- to be on, how many rows of the chunk there are from that line on, and how many removed lines
--- are drawn above it.
function M.chunks(p)
  local out = {}
  for _, h in ipairs(M.hunks(p)) do
    local _, ca, sb, cb = unpack(h)
    local above = cb > 0 or sb == 0
    out[#out + 1] = {
      line = math.min(math.max(sb, 1), #p.new_lines),
      rows = math.max(cb, 1) + (above and 0 or ca),
      above = above and ca or 0,
    }
  end
  return out
end

--- First changed line (1-based) in the buffer that has the change in it.
function M.first_line(p)
  local first = M.chunks(p)[1]
  return first and first.line or 1
end

--- True while the buffer has the text that the change was made for.
function M.fits(p)
  return vim.api.nvim_buf_is_loaded(p.bufnr) and util.lines_equal(vim.api.nvim_buf_get_lines(p.bufnr, 0, -1, false), p.base_lines)
end

--- Line `l` of the old text, as a line of the new text.
local function map_line(hunks, l)
  local delta = 0
  for _, h in ipairs(hunks) do
    local sa, ca, sb, cb = unpack(h)
    if ca == 0 then
      if sa < l then
        delta = delta + cb
      end
    elseif sa + ca - 1 < l then
      delta = delta + cb - ca
    elseif sa <= l then
      return math.max(1, cb == 0 and sb or (sb + math.min(l - sa, cb - 1)))
    end
  end
  return l + delta
end

--- Turn the buffer text `from` into `to`, touching only the lines that differ.
--- Every window showing the buffer keeps its cursor and its viewport.
function M.replace(bufnr, from, to)
  local a, b = util.to_text(from), util.to_text(to)
  if a == b then
    return
  end
  local hunks = util.diff(a, b, { result_type = "indices" }) or {}
  local views = {}
  for _, w in ipairs(vim.fn.win_findbuf(bufnr)) do
    views[w] = vim.api.nvim_win_call(w, vim.fn.winsaveview)
  end
  if a == "" or b == "" then
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, b == "" and {} or to)
  else
    for i = #hunks, 1, -1 do
      local sa, ca, sb, cb = unpack(hunks[i])
      local repl = cb > 0 and vim.list_slice(to, sb, sb + cb - 1) or {}
      if ca == 0 then
        vim.api.nvim_buf_set_lines(bufnr, sa, sa, false, repl)
      else
        vim.api.nvim_buf_set_lines(bufnr, sa - 1, sa - 1 + ca, false, repl)
      end
    end
  end
  for w, view in pairs(views) do
    if vim.api.nvim_win_is_valid(w) then
      view.lnum = map_line(hunks, view.lnum)
      view.topline = map_line(hunks, view.topline)
      vim.api.nvim_win_call(w, function()
        vim.fn.winrestview(view)
      end)
    end
  end
end

--- Apply an accepted proposal to its buffer. Together with a session rollback this
--- is the only place Sherpa changes a file for good.
--- @return boolean ok, string|nil note, boolean|nil written
function M.apply(p)
  if not vim.api.nvim_buf_is_valid(p.bufnr) or not vim.api.nvim_buf_is_loaded(p.bufnr) then
    return false, "the target buffer is gone"
  end
  pcall(vim.cmd.checktime, p.bufnr)
  if not M.fits(p) then
    return false, p.rel .. " changed since the change was made"
  end
  if not vim.bo[p.bufnr].modifiable or vim.bo[p.bufnr].readonly then
    return false, "the target buffer is not modifiable"
  end

  local had_unsaved = vim.bo[p.bufnr].modified
  M.replace(p.bufnr, p.base_lines, p.new_lines)

  if config.options.write_on_accept and not had_unsaved then
    local ok, werr = pcall(function()
      vim.fn.mkdir(vim.fs.dirname(p.file), "p")
      vim.api.nvim_buf_call(p.bufnr, function()
        vim.cmd("silent write")
      end)
    end)
    if not ok then
      return true, "Writing failed: " .. tostring(werr), false
    end
    return true, nil, true
  end
  return true, had_unsaved and "The buffer already had unsaved changes." or nil, false
end

return M
