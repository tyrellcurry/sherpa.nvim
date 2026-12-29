-- The sidebar as a terminal shows it, see tui.lua.
local tui = require("tui")
local find = tui.find

local CHILD = [[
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

--- The row under each title is empty, whatever is scrolled below it.
local function blank_gaps(rows)
  local at = find(rows, " Overview ")
  return rows[2]:gsub("┃", "") == "" and rows[at + 1]:gsub("┃", "") == "" and rows[3] ~= "" and rows[at + 2]:gsub("┃", "") ~= ""
end

T.test("tui: loading, a long plan, scrolling and focus on a real screen", function()
  local lines = 40
  local last = lines - 3 -- above the row below it, the status line and the command line
  tui.with(CHILD, 120, lines, function(t)
    t.see("the loading bar with the activity", function(rows)
      return find(rows, "||||||||||||  Reading project files") and rows[last]:find("^─ Status  ● planning %(%d+s%) ──")
    end)
    t.see("the Overview title at 40 percent, without a second rule above it", function(rows)
      local at = find(rows, "─ Overview ─ Demo ──")
      return at and rows[at - 1] == "" and rows[at - 2]:find("^╰──.*──╯$") and last - at + 2 == 14 and rows[1]:find("─ Chat ──", 1, true)
    end)
    t.see("the plan, with the commands and Status below it", function(rows)
      return find(rows, "○ 0. Plan, waiting for your approval")
        and rows[last - 4] == "<leader>" and rows[last - 3] == "sa Accept plan      | ss Focus chat" and rows[last - 2] == "sh Hide/Show Sherpa | sc Configure | sq Exit" and rows[last - 1] == ""
        and not find(rows, "Commands")
        and rows[last]:find("^─ Status  ■ waiting for you: review the plan ──")
        and not find(rows, "||||")
    end)
    t.keys("<C-w>l<C-w>2jG")
    t.see("the last task above the pinned rows", function(rows)
      local task, commands = find(rows, "21. Final Review"), find(rows, "<leader>")
      return task and commands == task + 2 and blank_gaps(rows) and rows[last]:find("^━ Status  ■ waiting") and rows[last + 1] == "┃" and find(rows, "━ Overview ━ Demo ━━")
    end)
    t.keys("gg")
    t.see("the first task again", function(rows)
      return find(rows, "Planned Tasks  21, scroll to see all") and blank_gaps(rows) and rows[last]:find("Status  ■ waiting", 1, true)
    end)
    t.keys(" sa")
    t.see("the next turn", function(rows)
      return find(rows, "||||||||||||  Searching the project") and rows[last]:find("^━ Status  ● preparing the next change")
    end)
    -- An entry long enough to scroll Chat.
    t.keys(":Sherpa cancel<CR>")
    t.see("what was cancelled, and by whom", function(rows)
      local you = find(rows, "Cancelled the agent.")
      return you and find(rows, "Cancelled while preparing") == you + 3
    end)
    t.keys("<C-w>2k:lua require('sherpa').session:log('agent', ('many words '):rep(300))<CR>")
    t.see("Chat at its end, with a blank row under the title", function(rows)
      return rows[1]:find("━ Chat ━━") and rows[2] == "┃" and rows[3]:find("many words") and rows[4]:find("many words")
    end)
    t.keys("gg")
    t.see("the start of Chat, with one blank row", function(rows)
      return rows[2] == "┃" and rows[3] == "┃You"
    end)
    t.see("no bar after a cancel", function(rows)
      return not find(rows, "||||") and find(rows, "Accepted the plan.") and find(rows, "Status  ■ paused")
    end)
  end)
end)
