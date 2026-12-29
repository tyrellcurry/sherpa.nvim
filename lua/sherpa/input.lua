--- Small floating prompts. Callbacks always run after the float is closed, so the
--- cursor is back in the window the user came from.
local settings = require("sherpa.settings")
local util = require("sherpa.util")

local M = {}

local ns = vim.api.nvim_create_namespace("sherpa_input")

-- A dialog is two windows on top of each other. The one below draws the border as text,
-- with the title and the keys in its line, and has room on both sides of it. That cannot be
-- done with the border of a window: it has no padding, and the colors of a title come from
-- groups that often have a background of their own. The one above has the text.

--- The keys of a dialog as { text, group } pieces, as many as there is room for.
--- @param keys table list of { key, what it does }
local function footer_pieces(keys, room)
  local out, used = {}, 0
  for _, k in ipairs(keys) do
    local gap = #out > 0 and "   " or " "
    local width = vim.api.nvim_strwidth(gap .. k[1] .. " " .. k[2])
    if used + width + 1 > room then
      break
    end
    out[#out + 1] = { gap }
    out[#out + 1] = { k[1], "SherpaFloatKey" }
    out[#out + 1] = { " " .. k[2] }
    used = used + width
  end
  if #out > 0 then
    out[#out + 1] = { " " }
    used = used + 1
  end
  return out, used
end

--- `text` in at most `width` cells.
local function fit(text, width)
  local cut = text
  while vim.api.nvim_strwidth(text) > width and cut ~= "" do
    cut = vim.fn.strcharpart(cut, 0, vim.fn.strcharlen(cut) - 1, true)
    text = cut .. "…"
  end
  return text
end

--- Draw the border of a dialog into `buf`.
--- @param size table { width, height } of the window, and { x, y }: the room outside the
--- border.
local function draw_frame(buf, size, opts)
  local line = size.width - 2 * size.x - 2 -- between the corners
  local lines, marks = {}, {}
  --- A row of the border made of pieces, in the color of the border where they have none.
  local function row(pieces)
    local text = string.rep(" ", size.x)
    for _, p in ipairs(pieces) do
      marks[#marks + 1] = { #lines, #text, #text + #p[1], p[2] }
      text = text .. p[1]
    end
    lines[#lines + 1] = text
  end
  local B = "SherpaFloatBorder"
  for _ = 1, size.y do
    lines[#lines + 1] = ""
  end
  local title = fit(opts.title, line - 4)
  row({ { "╭─", B }, { " " .. title .. " ", "SherpaFloatTitle" }, { string.rep("─", line - 3 - vim.api.nvim_strwidth(title)) .. "╮", B } })
  for _ = 1, size.height - 2 * size.y - 2 do
    row({ { "│", B }, { string.rep(" ", line) }, { "│", B } })
  end
  local pieces, used = footer_pieces(opts.footer, line - 2)
  table.insert(pieces, 1, { "╰" .. string.rep("─", line - 1 - used), B })
  pieces[#pieces + 1] = { "─╯", B }
  row(pieces)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, m in ipairs(marks) do
    if m[4] then
      vim.api.nvim_buf_set_extmark(buf, ns, m[1], m[2], { end_col = m[3], hl_group = m[4] })
    end
  end
end

local function scratch(name)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.b[buf].sherpa = true
  vim.b[buf][name] = true
  vim.bo[buf].bufhidden = "wipe"
  return buf
end

--- @param opts table { title, footer, height, hang }. Without a height it is as high as its text.
local function open_float(lines, opts)
  local buf, frame_buf = scratch("sherpa_dialog"), scratch("sherpa_frame")
  if opts.hang then
    vim.bo[buf].formatlistpat = opts.hang
  end
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local win, frame

  --- Both windows for `rows` rows of text. The padding gives way on a small screen.
  local function layout(rows)
    local columns, screen = vim.o.columns, vim.o.lines - vim.o.cmdheight
    local x = columns >= 70 and 2 or 1
    local y = screen >= rows + 8 and 1 or 0
    local width = math.max(1, math.min(76, columns - 4 * x - 4))
    local height = math.max(1, math.min(rows, screen - 4 * y - 2))
    local size = { width = width + 4 * x + 2, height = height + 4 * y + 2, x = x, y = y }
    local row = math.max(0, math.floor((screen - size.height) / 2))
    local col = math.max(0, math.floor((columns - size.width) / 2))
    local function at(w, h, r, c, z)
      return { relative = "editor", width = w, height = h, row = r, col = c, zindex = z }
    end
    return size, at(size.width, size.height, row, col, 60), at(width, height, row + 2 * y + 1, col + 2 * x + 1, 61)
  end
  local function place()
    local _, _, cfg = layout(opts.height or #lines)
    vim.api.nvim_win_set_config(win, cfg)
    local size, back, front = layout(opts.height or vim.api.nvim_win_text_height(win, {}).all)
    draw_frame(frame_buf, size, opts)
    vim.api.nvim_win_set_config(frame, back)
    vim.api.nvim_win_set_config(win, front)
  end

  local _, back, front = layout(opts.height or #lines)
  local shared = { style = "minimal", border = "none" }
  frame = vim.api.nvim_open_win(frame_buf, false, vim.tbl_extend("error", back, shared, { focusable = false }))
  win = vim.api.nvim_open_win(buf, false, vim.tbl_extend("error", front, shared))
  -- Not entered while it is opened: until then Neovim 0.10 has the title bar of the window
  -- before it in there, and reports that a dialog of one row has no room for that.
  vim.api.nvim_set_current_win(win)
  vim.wo[frame].wrap = false
  local wo = vim.wo[win]
  wo.wrap, wo.linebreak = true, true
  wo.showbreak = "NONE" -- wrapped text is the same text, it needs no marker
  wo.breakindent, wo.breakindentopt = true, "list:-1"
  place()

  local group = vim.api.nvim_create_augroup("SherpaDialog" .. win, { clear = true })
  vim.api.nvim_create_autocmd("VimResized", {
    group = group,
    callback = function()
      if vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_is_valid(frame) then
        place()
      end
    end,
  })
  -- However the dialog is closed, its frame goes with it.
  vim.api.nvim_create_autocmd("WinClosed", {
    group = group,
    pattern = tostring(win),
    callback = function()
      vim.api.nvim_del_augroup_by_id(group)
      if vim.api.nvim_win_is_valid(frame) then
        vim.api.nvim_win_close(frame, true)
      end
    end,
  })
  return buf, win
end

--- Prompts take prose, not code: no completion menu and no ghost text in them.
--- Only this buffer is affected; completion elsewhere is left as configured.
function M.no_completion(buf)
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
--- @param opts table { title, allow_empty, height, footer, on_cancel }. With on_cancel(left) the
--- prompt also closes when the user goes to another window, and `left` is true then. An empty
--- text cancels it too, and what comes next is opened at once, see menu().
function M.text(opts, on_submit)
  local buf, win = open_float({ "" }, {
    title = opts.title,
    height = opts.height or 4,
    footer = opts.footer or { { "<CR>", "send" }, { "<C-j>", "newline" }, { "<Esc>", "cancel" } },
  })
  M.no_completion(buf)
  vim.bo[buf].filetype = "sherpa_prompt"
  local close = closer(win)
  local over = false
  local function cancel(left)
    if over then
      return
    end
    over = true
    close()
    if opts.on_cancel then
      opts.on_cancel(left)
    end
  end
  local function submit()
    local text = vim.trim(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
    if text == "" and opts.on_cancel then
      return cancel()
    end
    over = true
    close()
    if opts.on_cancel then
      on_submit(text)
    elseif text ~= "" or opts.allow_empty then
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
  map("n", "<Esc>", cancel)
  map("n", "q", cancel)
  if opts.on_cancel then
    vim.api.nvim_create_autocmd("WinLeave", {
      buffer = buf,
      once = true,
      callback = vim.schedule_wrap(function()
        cancel(true)
      end),
    })
  end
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
      "%d. %s%s%s",
      i,
      o.label,
      o.detail and o.detail ~= "" and (": " .. o.detail) or "",
      opts.recommended == i and "  (recommended)" or ""
    )
    row_to_option[#lines] = i
  end
  local buf, win = open_float(lines, {
    title = "Agent needs a decision",
    footer = { { "1-9 or <CR>", "choose" }, { "c", "custom answer" }, { "q", "decide later" } },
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

--- A dialog in which only some rows can be selected, and nothing else can be moved to.
--- @param lines string[] a line that starts with "!" is a warning
--- @param opts table { title, footer, hang, first = the first of those rows, count, at, at_once }.
--- With at_once a key that was typed ahead is for the dialog that comes next, and not for the
--- window below: in the Message box a <CR> would send the draft.
--- @param on_pick fun(at: integer) runs after the dialog is closed
--- @param on_close fun(left: boolean|nil)|nil runs after it was closed in any other way. `left`
--- is true when the user went to another window.
local function menu(lines, opts, on_pick, on_close)
  local buf, win = open_float(lines, opts)
  for i, l in ipairs(lines) do
    if l:sub(1, 1) == "!" then
      vim.api.nvim_buf_set_extmark(buf, ns, i - 1, 0, { line_hl_group = "WarningMsg" })
    end
  end
  vim.bo[buf].modifiable = false

  -- The selection is kept here and the cursor only follows it.
  local at, mark, group = opts.at or 1, nil, selection_group()
  local function show()
    local row = opts.first + at - 1
    mark = vim.api.nvim_buf_set_extmark(buf, ns, row - 1, 0, { id = mark, line_hl_group = group })
    vim.api.nvim_win_set_cursor(win, { row, 0 })
  end
  show()

  local close = closer(win)
  local over = false
  local function finish(fn, ...)
    if not over then
      over = true
      close()
      if fn and opts.at_once then
        fn(...)
      elseif fn then
        local args = { ... }
        vim.schedule(function()
          fn(unpack(args))
        end)
      end
    end
  end
  local map = function(lhs, rhs)
    vim.keymap.set("n", lhs, rhs, { buffer = buf, nowait = true })
  end
  ignore_keys(map)
  local function move(by)
    return function()
      at = math.max(1, math.min(opts.count, at + by))
      show()
    end
  end
  map("j", move(1))
  map("<Down>", move(1))
  map("k", move(-1))
  map("<Up>", move(-1))
  map("<CR>", function()
    finish(on_pick, at)
  end)
  map("<Esc>", function()
    finish(on_close)
  end)
  -- Whatever else moves the cursor, a search or the scroll wheel, does not select.
  vim.api.nvim_create_autocmd("CursorMoved", { buffer = buf, callback = show })
  -- Leaving the dialog any other way closes it as well.
  vim.api.nvim_create_autocmd("WinLeave", {
    buffer = buf,
    once = true,
    callback = vim.schedule_wrap(function()
      finish(on_close, true)
    end),
  })
  return buf, win
end

--- Exit dialog. Cancel is selected first and is also what <Esc> does.
--- info: { busy, proposal, edited, draft, steps, files }
function M.exit(info, on_choice)
  local n = info.steps
  local lines = {
    "Sessions are not saved. Exiting loses the plan progress, the conversation, and any work that is not accepted yet.",
    "",
  }
  if info.busy then
    lines[#lines + 1] = "! The agent is running and will be stopped."
  end
  if info.edited then
    lines[#lines + 1] = "! Your hand edits to the proposal are not accepted and will be lost."
  elseif info.proposal then
    lines[#lines + 1] = "! The proposal under review is not applied and will be lost."
  end
  if info.draft then
    lines[#lines + 1] = "! The message that you have not sent will be lost."
  end
  if lines[#lines] ~= "" then
    lines[#lines + 1] = ""
  end
  lines[#lines + 1] = "Accepted changes: " .. (n == 0 and "none yet" or string.format("%d in %d file%s", n, info.files, info.files == 1 and "" or "s"))
  lines[#lines + 1] = ""
  local first, ids = #lines + 1, { "cancel", "keep", "nuke" }
  vim.list_extend(lines, {
    " Cancel        Keep the session running.",
    " Save & Exit   End the session. Accepted changes are saved.",
    " Nuke          End the session. All changes it made are discarded.",
    "",
    "Nuke takes every accepted change of this session back out of your files. Your own edits stay. If one overlaps a session change, nothing is discarded and the session goes on.",
  })
  return menu(lines, {
    title = "Exit this Agent session?",
    footer = { { "j/k or Up/Down", "select" }, { "<CR>", "confirm" }, { "<Esc>", "cancel" } },
    hang = [[^ \S.\{-}\s\{3,}]], -- what an option does wraps under itself
    first = first,
    count = #ids,
  }, function(at)
    if ids[at] ~= "cancel" then
      on_choice(ids[at])
    end
  end)
end

--- Ask before something is thrown away. "Keep it" is selected first and is also what <Esc> does.
--- @param opts table { title, lines, yes }
--- @param on_no function|nil only when they said so, not when they went to another window
function M.confirm(opts, on_yes, on_no)
  local lines = vim.list_slice(opts.lines)
  vim.list_extend(lines, { "", " Keep it", " " .. opts.yes })
  return menu(lines, {
    title = opts.title,
    footer = { { "j/k", "select" }, { "<CR>", "confirm" }, { "<Esc>", "keep it" } },
    first = #lines - 1,
    count = 2,
  }, function(at)
    if at == 2 then
      on_yes()
    elseif on_no then
      on_no()
    end
  end, function(left)
    if on_no and not left then
      on_no()
    end
  end)
end

-- Agent settings -----------------------------------------------------------------

local OTHER = "Other model ID"

--- Choose one of `items`, or go back with <Esc>.
local function pick(title, items, current, on_pick, on_back)
  local lines, at, width = {}, 1, 0
  for _, item in ipairs(items) do
    width = item.note and math.max(width, vim.fn.strdisplaywidth(item.label)) or width
  end
  for i, item in ipairs(items) do
    local here = item.id == current and not item.other
    at = here and i or at
    local pad = (" "):rep(width - vim.fn.strdisplaywidth(item.label) + 3)
    lines[i] = string.format(" %s %s%s", here and "●" or " ", item.label, item.note and (pad .. item.note) or "")
  end
  menu(lines, {
    title = title,
    footer = { { "j/k", "select" }, { "<CR>", "choose" }, { "<Esc>", "back" } },
    first = 1,
    count = #items,
    at = at,
    at_once = true,
  }, function(i)
    on_pick(items[i])
  end, on_back)
end

--- Pick the provider, the model and the effort. The choice counts when the dialog is closed, so
--- that a turn that starts by itself meanwhile does not run with half of it.
--- @param sel table the selection, see settings.lua. It is not changed.
--- @param opts table { running = whether the session has its goal already }
--- @param on_close fun(sel: table, left: boolean|nil) `left` is true when the user went to
--- another window instead of closing the dialog
function M.settings(sel, opts, on_close)
  local main
  local function done(left)
    on_close(sel, left)
  end
  local function change(at, by)
    sel = settings.with(sel, by)
    main(at)
  end
  local function back(at)
    return function(left)
      if left then
        return done(left)
      end
      main(at)
    end
  end

  local function pick_provider(at)
    pick("Provider", vim.tbl_map(function(name)
      local missing = settings.missing(name)
      return { id = name, label = settings.name(name), note = missing and (missing .. " is not on your PATH") }
    end, settings.providers(sel)), sel.provider, function(item)
      change(at, { provider = item.id })
    end, back(at))
  end

  local function type_model(at)
    M.text({
      title = "Model ID for " .. settings.name(sel.provider),
      height = 1,
      footer = { { "<CR>", "use it" }, { "<Esc>", "back" } },
      on_cancel = back(at),
    }, function(id)
      if not settings.valid(id) then
        util.notify("Agent: that is not a model ID: " .. id, vim.log.levels.WARN)
        return main(at)
      end
      change(at, { model = id })
    end)
  end

  local function pick_value(at, what, title, values)
    local items = { { label = settings.default(sel.provider, what) } }
    local listed = false
    for _, v in ipairs(values) do
      items[#items + 1] = { id = v.id, label = v.id, note = v.note }
      listed = listed or v.id == sel[what]
    end
    if what == "model" then
      if sel.model and not listed then
        items[#items + 1] = { id = sel.model, label = sel.model }
      end
      items[#items + 1] = { other = true, label = OTHER .. "…" }
    end
    pick(title, items, sel[what], function(item)
      if item.other then
        return type_model(at)
      end
      change(at, item.id and { [what] = item.id } or { default = what })
    end, back(at))
  end

  function main(at)
    local rows = {
      { " Provider   " .. settings.name(sel.provider), pick_provider },
    }
    if settings.selectable(sel.provider, "model") then
      local note
      for _, m in ipairs(sel.model and settings.model_items(sel.provider) or {}) do
        note = m.id == sel.model and m.note or note
      end
      local model = sel.model or settings.default(sel.provider, "model")
      rows[#rows + 1] = { " Model      " .. model .. (note and "   " .. note or ""), function(i)
        pick_value(i, "model", "Model for " .. settings.name(sel.provider), settings.model_items(sel.provider))
      end }
    end
    if settings.selectable(sel.provider, "effort") then
      rows[#rows + 1] = { " Effort     " .. (sel.effort or settings.default(sel.provider, "effort")), function(i)
        pick_value(i, "effort", "Effort", settings.effort_items(sel.provider, sel.model))
      end }
    end
    local saved = settings.same(sel, settings.saved())
    rows[#rows + 1] = { saved and " [x] Set as default" or " [ ] Set as default", function(i)
      local ok, err = settings.save(not saved and sel or nil)
      if not ok then
        util.notify("Agent: the default was not saved: " .. err, vim.log.levels.ERROR)
      end
      main(i)
    end }

    local lines = vim.tbl_map(function(r)
      return r[1]
    end, rows)
    lines[#lines + 1] = ""
    local missing = settings.missing(sel.provider)
    if missing then
      lines[#lines + 1] = string.format("! %s is not on your PATH. Install it and log in, or choose another provider.", missing)
      lines[#lines + 1] = ""
    end
    if opts.running then
      lines[#lines + 1] = "The next turn uses this. Nothing is sent now, and work that is running goes on as it is."
    end
    lines[#lines + 1] = saved and "New sessions in every project start with this."
      or "This is for this session only. Set it as default to start every session in every project with it."
    menu(lines, {
      title = "Agent settings",
      footer = { { "j/k", "select" }, { "<CR>", "change" }, { "<Esc>", "save and exit" } },
      first = 1,
      count = #rows,
      at = math.min(at, #rows),
      at_once = true,
    }, function(i)
      rows[i][2](i)
    end, done)
  end
  main(1)
end

return M
