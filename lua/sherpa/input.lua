--- Small floating prompts. Callbacks always run after the float is closed, so the
--- cursor is back in the window the user came from.
local M = {}

local function open_float(lines, opts)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.b[buf].sherpa = true
  vim.bo[buf].bufhidden = "wipe"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local width = math.min(math.max(50, opts.width or 76), vim.o.columns - 4)
  local height = math.min(opts.height, vim.o.lines - 6)
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = width,
    height = height,
    row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
    col = math.floor((vim.o.columns - width) / 2),
    style = "minimal",
    border = "rounded",
    title = " " .. opts.title .. " ",
    title_pos = "left",
    footer = opts.footer and (" " .. opts.footer .. " ") or nil,
    footer_pos = opts.footer and "right" or nil,
  })
  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true
  return buf, win
end

local function closer(win)
  return function()
    vim.cmd.stopinsert()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end
end

--- Free text prompt. <CR> submits, <C-j> inserts a newline, <Esc> or q in normal mode cancels.
function M.text(opts, on_submit)
  local buf, win = open_float({ "" }, {
    title = opts.title,
    height = 4,
    footer = "<CR> send  <C-j> newline  <Esc> cancel",
  })
  local close = closer(win)
  local function submit()
    local text = vim.trim(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
    close()
    if text ~= "" or opts.allow_empty then
      vim.schedule(function()
        on_submit(text)
      end)
    end
  end
  local map = function(mode, lhs, rhs)
    vim.keymap.set(mode, lhs, rhs, { buffer = buf, nowait = true })
  end
  map({ "n", "i" }, "<CR>", submit)
  map({ "n", "i" }, "<C-s>", submit)
  map("n", "<Esc>", close)
  map("n", "q", close)
  vim.cmd.startinsert()
  return buf, win
end

--- Decision prompt. Number keys or <CR> pick an option, c types a custom answer.
function M.choose(opts, on_choice)
  local lines = {}
  for _, l in ipairs(vim.split(opts.question, "\n", { plain = true })) do
    lines[#lines + 1] = l
  end
  lines[#lines + 1] = ""
  local first = #lines + 1
  local row_to_option = {}
  for i, o in ipairs(opts.options) do
    lines[#lines + 1] = string.format(
      " %d. %s%s%s",
      i,
      o.label,
      o.detail and o.detail ~= "" and (": " .. o.detail) or "",
      opts.recommended == i and "  (recommended)" or ""
    )
    row_to_option[#lines] = i
  end
  local buf, win = open_float(lines, {
    title = "Sherpa needs a decision",
    height = #lines + 1,
    footer = "1-9 or <CR> choose  c custom answer  q decide later",
  })
  vim.bo[buf].modifiable = false
  vim.api.nvim_win_set_cursor(win, { first + (opts.recommended or 1) - 1, 0 })
  local close = closer(win)
  local function pick(i)
    close()
    vim.schedule(function()
      on_choice(i)
    end)
  end
  local map = function(lhs, rhs)
    vim.keymap.set("n", lhs, rhs, { buffer = buf, nowait = true })
  end
  for i = 1, math.min(#opts.options, 9) do
    map(tostring(i), function()
      pick(i)
    end)
  end
  map("<CR>", function()
    local i = row_to_option[vim.api.nvim_win_get_cursor(win)[1]]
    if i then
      pick(i)
    end
  end)
  map("c", function()
    close()
    vim.schedule(function()
      M.text({ title = "Your answer: " .. opts.question }, on_choice)
    end)
  end)
  map("q", close)
  map("<Esc>", close)
  return buf, win
end

return M
