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

--- Prompts take prose, not code: no completion menu and no ghost text in them.
--- Only this buffer is affected; completion elsewhere is left as configured.
local function no_completion(buf)
  local b = vim.b[buf]
  b.completion = false -- blink.cmp
  b.minicompletion_disable = true
  b.copilot_enabled = false
  b.copilot_suggestion_hidden = true
  b.codeium_enabled = false
  vim.bo[buf].omnifunc = ""
  vim.bo[buf].completefunc = ""
  vim.bo[buf].complete = ""
  local function cmp_off()
    if package.loaded["cmp"] and vim.api.nvim_buf_is_valid(buf) then
      pcall(vim.api.nvim_buf_call, buf, function()
        require("cmp").setup.buffer({ enabled = false })
      end)
    end
  end
  cmp_off()
  -- nvim-cmp is often loaded by the first InsertEnter, after this ran.
  vim.api.nvim_create_autocmd("InsertEnter", { buffer = buf, once = true, callback = vim.schedule_wrap(cmp_off) })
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
  no_completion(buf)
  vim.bo[buf].filetype = "sherpa_prompt"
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
    title = "Agent needs a decision",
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

--- The group for the selected row: the selection of the colorscheme, unless that can
--- hardly be told apart from the float. Defining SherpaSelection overrides the choice.
local function selection_group()
  local function def(name)
    return vim.api.nvim_get_hl(0, { name = name, link = false, create = false })
  end
  if next(def("SherpaSelection")) then
    return "SherpaSelection"
  elseif not vim.o.termguicolors then
    return "PmenuSel"
  end
  local function brightness(c)
    return (0.3 * math.floor(c / 65536) + 0.59 * (math.floor(c / 256) % 256) + 0.11 * (c % 256)) / 255
  end
  local float = def("NormalFloat").bg or def("Normal").bg or (vim.o.background == "light" and 0xffffff or 0)
  for _, name in ipairs({ "PmenuSel", "Visual" }) do
    local d = def(name)
    local bg = d.bg
    if d.reverse then
      bg = d.fg
    end
    if bg and math.abs(brightness(bg) - brightness(float)) >= 0.15 then
      return name
    end
  end
  return "SherpaReverse"
end

--- Make every key that could move the cursor, start another mode or run a mapping of the
--- user do nothing. ":" and <C-w> still work: they can only leave the dialog.
local function ignore_keys(map)
  for c = 33, 126 do
    local key = string.char(c)
    if key ~= ":" then
      map(key == "<" and "<lt>" or key == "|" and "<Bar>" or key, "<Nop>")
    end
  end
  for key in ("abdefghjklnopqrstuvxyz"):gmatch(".") do
    map("<C-" .. key .. ">", "<Nop>")
  end
  for _, key in ipairs({
    "<Space>", "<Tab>", "<S-Tab>", "<BS>", "<Del>", "<Insert>", "<Left>", "<Right>", "<Home>", "<End>",
    "<PageUp>", "<PageDown>", "<LeftMouse>", "<2-LeftMouse>", "<LeftDrag>", "<LeftRelease>", "<RightMouse>",
    "<MiddleMouse>",
  }) do
    map(key, "<Nop>")
  end
  -- Keys typed ahead run the longest mapping that matches, so the single keys above do
  -- not hide a <leader>aa that was typed fast. The same keys mapped here do.
  for _, m in ipairs(vim.api.nvim_get_keymap("n")) do
    if not m.lhs:find("^:") and not m.lhs:lower():find("^<c%-w>") then
      pcall(map, m.lhs, "<Nop>")
    end
  end
end

--- Exit dialog: a list of three choices and nothing else to move to. Cancel is selected
--- first and is also what <Esc> does.
--- info: { busy, proposal, editing, steps, files }
function M.exit(info, on_choice)
  local n = info.steps
  local changes = n == 0 and "nothing was accepted yet"
    or string.format("%d change%s in %d file%s", n, n == 1 and "" or "s", info.files, info.files == 1 and "" or "s")
  local lines = {
    "",
    " Sessions are not saved. Exiting loses the plan progress, the",
    " conversation, and any work that is not accepted yet.",
    "",
  }
  if info.busy then
    lines[#lines + 1] = " ! The agent is running and will be stopped."
  end
  if info.editing then
    lines[#lines + 1] = " ! Your hand edits to the proposal are not accepted and will be lost."
  elseif info.proposal then
    lines[#lines + 1] = " ! The proposal under review is not applied and will be lost."
  end
  lines[#lines + 1] = " Accepted so far: " .. changes .. "."
  lines[#lines + 1] = ""
  local first, ids = #lines + 1, {}
  local function option(id, text)
    lines[#lines + 1] = text
    ids[#ids + 1] = id
  end
  option("cancel", "   Cancel   keep the session running")
  option("keep", "   Exit     end the session, accepted changes stay and are saved")
  option("nuke", "   Nuke     end the session and take the accepted changes back out")
  lines[#lines + 1] = ""
  lines[#lines + 1] = " Nuke only removes what this session applied. Your other edits stay,"
  lines[#lines + 1] = " and it refuses to run if the two cannot be separated safely."

  local buf, win = open_float(lines, {
    title = "Exit this Agent session?",
    width = 72,
    height = #lines + 1,
    footer = "j/k or Up/Down select  <CR> confirm  <Esc> cancel",
  })
  local ns = vim.api.nvim_create_namespace("sherpa_input")
  for i, l in ipairs(lines) do
    if l:sub(1, 2) == " !" then
      vim.api.nvim_buf_set_extmark(buf, ns, i - 1, 0, { line_hl_group = "WarningMsg" })
    end
  end
  vim.bo[buf].modifiable = false

  -- The selection is kept here and the cursor only follows it.
  local at, mark, group = 1, nil, selection_group()
  local function show()
    local row = first + at - 1
    mark = vim.api.nvim_buf_set_extmark(buf, ns, row - 1, 0, { id = mark, line_hl_group = group })
    vim.api.nvim_win_set_cursor(win, { row, 0 })
  end
  show()

  local close = closer(win)
  local map = function(lhs, rhs)
    vim.keymap.set("n", lhs, rhs, { buffer = buf, nowait = true })
  end
  ignore_keys(map)
  local function move(by)
    return function()
      at = math.max(1, math.min(#ids, at + by))
      show()
    end
  end
  map("j", move(1))
  map("<Down>", move(1))
  map("k", move(-1))
  map("<Up>", move(-1))
  map("<CR>", function()
    local id = ids[at]
    close()
    if id ~= "cancel" then
      vim.schedule(function()
        on_choice(id)
      end)
    end
  end)
  map("<Esc>", close)
  -- Whatever else moves the cursor, a search or the scroll wheel, does not select.
  vim.api.nvim_create_autocmd("CursorMoved", { buffer = buf, callback = show })
  -- Leaving the dialog any other way is a cancel as well.
  vim.api.nvim_create_autocmd("WinLeave", { buffer = buf, once = true, callback = vim.schedule_wrap(close) })
  return buf, win
end

return M
