-- The sidebar as a terminal shows it: a second Neovim runs in a pty and its screen is
-- read back. Headless Neovim itself does not draw the pinned rows of the Overview.
local CHILD = [[
vim.opt.rtp:prepend(%q)
vim.cmd("runtime plugin/sherpa.lua")
vim.o.swapfile, vim.o.laststatus = false, 3
vim.g.mapleader = " "
local steps = {}
for i = 1, 20 do
  steps[i] = { title = "Task title " .. i }
end
require("sherpa").setup({ provider = "fake", providers = { fake = { script = function(req)
  if req.kind == "plan" then
    return { delay = 700, activity = "read", response = { type = "plan", summary = "Many tasks.", steps = steps } }
  end
  return { hang = true, activity = "search" }
end } } })
require("sherpa").start("fix calc")
]]

local function open(columns, lines)
  local init = vim.fn.tempname() .. ".lua"
  vim.fn.writefile(vim.split(CHILD:format(T.root), "\n"), init)
  vim.o.columns, vim.o.lines = columns, lines + 3
  vim.cmd("silent tabnew | silent tabonly")
  local win = vim.api.nvim_get_current_win()
  vim.api.nvim_set_option_value("statuscolumn", "", { win = win })
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_win_set_buf(win, buf)
  local cmd = { vim.v.progpath, "-u", "NONE", "-i", "NONE", "-S", init }
  local opts = { width = columns, height = lines }
  local job
  if vim.fn.has("nvim-0.11") == 1 then
    job = vim.fn.jobstart(cmd, vim.tbl_extend("error", opts, { term = true }))
  else
    job = vim.fn.termopen(cmd, opts)
  end
  local t = {}
  function t.keys(k)
    vim.fn.chansend(job, vim.api.nvim_replace_termcodes(k, true, false, true))
  end
  --- The rows of the sidebar, without the code and the separator at its left.
  function t.rows()
    local out = {}
    for _, l in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
      out[#out + 1] = vim.trim(l:match("│(.*)$") or "")
    end
    return out
  end
  function t.close()
    vim.fn.jobstop(job)
    vim.wait(1000, function()
      return vim.fn.jobwait({ job }, 0)[1] ~= -1
    end)
  end
  --- Wait for a screen that `check` accepts.
  function t.see(what, check)
    local ok = vim.wait(4000, function()
      return check(t.rows()) and true or false
    end, 20)
    T.ok(ok, what .. ", but the screen is:\n" .. table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
  end
  return t
end

local function find(rows, text)
  for i, r in ipairs(rows) do
    if r:find(text, 1, true) then
      return i
    end
  end
end

--- The row under each title is empty, whatever is scrolled below it.
local function blank_gaps(rows)
  local at = find(rows, " Overview ")
  return rows[2]:gsub("┃", "") == "" and rows[at + 1]:gsub("┃", "") == "" and rows[3] ~= "" and rows[at + 2]:gsub("┃", "") ~= ""
end

T.test("tui: loading, a long plan, scrolling and focus on a real screen", function()
  local lines = 40
  local last = lines - 3 -- above the row below it, the status line and the command line
  local t = open(120, lines)
  local ok, err = xpcall(function()
    t.see("the loading bar with the activity", function(rows)
      return find(rows, "||||||||||||  Reading project files") and rows[last]:find("^─ Status  ● planning %(%d+s%) ──")
    end)
    t.see("the Overview title at 40 percent, without a second rule above it", function(rows)
      local at = find(rows, "─ Overview ──")
      return at and rows[at - 1] == "" and last - at + 2 == 15 and rows[1]:find("─ Comms ──", 1, true)
    end)
    t.see("the plan, with the commands and Status below it", function(rows)
      return find(rows, "○ 0. Plan, waiting for your approval")
        and find(rows, "Sherpa Commands")
        and rows[last]:find("^─ Status  ■ waiting for you: review the plan ──")
        and not find(rows, "||||")
    end)
    t.keys("<C-w>l<C-w>jG")
    t.see("the last task above the pinned rows", function(rows)
      local task, commands = find(rows, "21. Final Review"), find(rows, "Sherpa Commands")
      return task and commands == task + 2 and blank_gaps(rows) and rows[last]:find("^━ Status  ■ waiting") and rows[last + 1] == "┃" and find(rows, "━ Overview ━━")
    end)
    t.keys("gg")
    t.see("the first task again", function(rows)
      return find(rows, "Planned Tasks  21, scroll to see all") and blank_gaps(rows) and rows[last]:find("Status  ■ waiting", 1, true)
    end)
    t.keys(" aa")
    t.see("the next turn", function(rows)
      return find(rows, "||||||||||||  Searching the project") and rows[last]:find("^━ Status  ● preparing the next change")
    end)
    -- A question long enough to scroll Comms.
    t.keys(" ac<C-w>k:lua require('sherpa').session:log('agent', ('many words '):rep(300))<CR>")
    t.see("Comms at its end, with a blank row under the title", function(rows)
      return rows[1]:find("━ Comms ━━") and rows[2] == "┃" and rows[3]:find("many words") and rows[4]:find("many words")
    end)
    t.keys("gg")
    t.see("the start of Comms, with one blank row", function(rows)
      return rows[2] == "┃" and rows[3] == "┃You"
    end)
    t.see("no bar after a cancel", function(rows)
      return not find(rows, "||||") and find(rows, "Cancelled while preparing") and find(rows, "Status  ■ paused")
    end)
  end, debug.traceback)
  t.close()
  T.ok(ok, err)
end)
