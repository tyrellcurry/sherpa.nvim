-- <leader>sc: there only while the agent works. It stops that turn and nothing else. With real
-- keys, see tui.lua.
local tui = require("tui")
local find = tui.find

local CHILD = [[
vim.cmd("runtime plugin/sherpa.lua")
vim.o.swapfile = false
vim.g.mapleader = " "
local d = vim.fn.tempname() vim.fn.mkdir(d, "p") vim.cmd.cd(d)
vim.fn.writefile({ "local M = {}", "", "function M.add(a, b)", "  return a - b", "end", "", "return M" }, "calc.lua")
vim.cmd.edit("calc.lua")
CALLS, HANG = {}, {}
local replies = {
  plan = { type = "plan", summary = "A plan.", steps = { { title = "Fix add" } } },
  step = { type = "change", step = 1, step_complete = true, title = "Fix add", explanation = "add subtracted", file = "calc.lua",
    edits = { { search = "  return a - b\n", replace = "  return a + b\n" } } },
  review = { type = "review", verdict = "approve", feedback = "Fine." },
  final = { type = "final_review", verdict = "pass", summary = "add works.", unverified = {} },
  ask = { type = "answer", text = "Because of the sign." },
}
require("sherpa").setup({ provider = "fake", providers = { fake = { script = function(req)
  CALLS[#CALLS + 1] = req.kind
  return HANG[req.kind] and { hang = true, activity = "search" } or { delay = 30, response = replies[req.kind] }
end } } })
-- What the provider can still call when its turn was cancelled.
local provider = require("sherpa.provider")
local run = provider.run
function provider.run(req, callbacks)
  LAST = callbacks
  return run(req, callbacks)
end
function LATE(kind)
  LAST.on_activity("edit")
  LAST.on_message("Too late.")
  LAST.on_done(nil, vim.json.encode(replies[kind]))
  LAST.on_done("too late")
end
P = require("sherpa.panel")
S = function() return require("sherpa").session end
AT = function()
  local names = { [P.log_win or 0] = "chat", [P.input_win or 0] = "message", [P.plan_win or 0] = "overview" }
  return { names[vim.api.nvim_get_current_win()] or vim.fn.expand("%:t"), vim.api.nvim_get_mode().mode, vim.api.nvim_win_get_cursor(0) }
end
KEY = function() return vim.fn.maparg("<leader>sc", "n") end
]]

local HINT = "<leader>sc Cancel agent"

local function status(t, text)
  t.see(text, function(rows)
    local busy = find(rows, "●") ~= nil
    return find(rows, text) and (find(rows, HINT) ~= nil) == busy and (find(rows, "||||") ~= nil) == busy
  end)
end

--- What the cancelled turn still sends changes nothing.
local function late(t, kind)
  local NOW = "return { S().state, S().busy == nil, #CALLS, P.log_lines(), P.plan_lines(), P.foot_lines(), vim.fn.readfile('calc.lua'), P.loading == nil, P.timer == nil }"
  local before = t.lua(NOW)
  T.eq({ true, true, true }, { before[2], before[8], before[9] })
  t.lua("LATE(...)", kind)
  vim.wait(60)
  T.eq(before, t.lua(NOW), "nothing of it is used")
end

T.test("cancel: the key stops a turn from every window, and all that the user has stays", function()
  tui.with(CHILD, 120, 40, function(t)
    t.keys(" ss")
    T.eq("", t.lua("return KEY()"), "no key before the agent works")
    t.lua("HANG.plan = true")
    t.keys("Fix add<CR>")
    status(t, "● planning")
    t.keys("ia draft<C-j>of mine<Esc>b")
    local draft = t.lua("return { require('sherpa.chat').text(), vim.api.nvim_win_get_cursor(P.input_win) }")
    for _, from in ipairs({ { "", "message" }, { "<C-w>k", "chat" }, { "<C-w>j", "overview" }, { "<C-w>h", "calc.lua" } }) do
      t.keys(" ss" .. from[1])
      local at = t.lua("return AT()")
      T.eq(from[2], at[1])
      status(t, "● planning")
      T.ok(t.lua("return KEY()"):find("Sherpa cancel", 1, true))
      t.keys(" sc")
      status(t, "■ waiting for you: no plan yet")
      T.eq({ at[1], "n" }, vim.list_slice(t.lua("return AT()"), 1, 2), "the focus stays, from " .. from[2])
      T.eq(draft, t.lua("return { require('sherpa.chat').text(), vim.api.nvim_win_get_cursor(P.input_win) }"), "and so does the draft")
      late(t, "plan")
      t.keys(" sa") -- makes the plan again
    end
    t.lua("HANG.plan = nil")
    t.keys(" sc sa")
    status(t, "■ waiting for you: review the plan")
    T.ok(t.lua("return P.log_lines()") and not t.screen():find("Too late", 1, true))
    T.eq(draft[1], t.lua("return require('sherpa.chat').text()"), "the draft can still be sent")
    t.keys(" ss<CR>")
    t.see("the answer", function(rows)
      return find(rows, "Because of the sign.")
    end)
  end)
end)

T.test("cancel: what is under review stays under review, with the edits of the user", function()
  tui.with(CHILD, 120, 40, function(t)
    t.keys(" ssFix add<CR>")
    status(t, "■ waiting for you: review the plan")
    -- A revision of the plan: the plan from before it can still be accepted.
    t.lua("HANG = { plan = true, ask = true, replan = true }")
    for _, how in ipairs({ ":Sherpa revise shorter<CR>", ":Sherpa replan why not<CR>", "iwhy?<CR>", ":Sherpa revise shorter<CR>imore<CR>" }) do
      t.keys(how)
      status(t, "●")
      t.keys(" sc")
      status(t, "■ waiting for you: review the plan")
      t.see("the plan", function(rows)
        return find(rows, "○ 0. Plan, waiting for your approval") and find(rows, "<leader>sa accept the plan") and find(rows, "1. Fix add")
      end)
      late(t, "plan")
    end
    t.lua("HANG = { step = true }")
    t.keys(" sa")
    status(t, "● preparing the next change")
    t.keys(" sc")
    status(t, "■ paused: continue or replan")
    t.see("that the plan was accepted", function(rows)
      return find(rows, "<leader>sa continue") and not find(rows, "waiting for your approval")
    end)
    late(t, "step")
    t.lua("HANG = {}")
    t.keys(" sa")
    status(t, "■ waiting for you: review the change")

    -- An edit in the change, of which the review is cancelled.
    t.keys("<C-w>h")
    t.lua("vim.fn.search('a + b')")
    t.keys("Areturn_mine<Esc>")
    status(t, "■ waiting for you: your edits need a review")
    local text = t.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)")
    for _, turn in ipairs({ { " sa", "review" }, { ":Sherpa chat why?<CR>", "ask" }, { ":Sherpa revise again<CR>", "revise" } }) do
      t.lua("HANG = { [...] = true }", turn[2])
      t.keys(turn[1])
      status(t, "●")
      t.keys(" sc")
      status(t, "■ waiting for you: your edits need a review")
      T.eq({ text, true, "calc.lua" }, t.lua("return { vim.api.nvim_buf_get_lines(0, 0, -1, false), S().live ~= nil, AT()[1] }"), turn[2])
      late(t, turn[2])
    end
    -- And it goes on to the end.
    t.lua("HANG = {}")
    t.keys(" sa")
    t.see("the review", function(rows)
      return find(rows, "Fine.") and find(rows, "<leader>sa accept your version")
    end)
    t.keys(" sa")
    status(t, "■ done")
    T.eq("  return a + breturn_mine", t.lua("return vim.fn.readfile('calc.lua')[4]"))
  end)
end)

T.test("cancel: the key comes and goes with the turn, and is never taken from the user", function()
  tui.with(CHILD, 120, 40, function(t)
    local function gone()
      T.wait(function()
        return t.lua("return KEY()") == ""
      end, "the key to go")
    end
    t.keys(" ssFix add<CR>")
    status(t, "■ waiting for you: review the plan")
    -- Pressed just too late it still does nothing to the text.
    local text = t.lua("return vim.fn.readfile('calc.lua')")
    t.lua("HANG.ask = true")
    t.keys("iwhy?<CR><C-w>h")
    status(t, "● replying to you")
    t.lua("LATE('ask')") -- not late this time
    t.keys(" sc")
    T.eq({ text, "n", false }, t.lua("return { vim.api.nvim_buf_get_lines(0, 0, -1, false), AT()[2], vim.bo.modified }"), "pressed as the turn ends")
    T.eq("plan_review", t.lua("return S().state"))
    gone()

    -- Of the user, from before a turn: it works as always, and the command is shown.
    t.lua("RAN = 0 vim.keymap.set('n', '<leader>sc', function() RAN = RAN + 1 end, { desc = 'mine' })")
    local MINE = "return { vim.fn.maparg('<leader>sc', 'n', false, true).desc, RAN }"
    t.keys(" sc")
    T.eq({ "mine", 1 }, t.lua(MINE))
    t.keys(":Sherpa chat why?<CR>")
    t.see("the command", function(rows)
      return find(rows, ":Sherpa cancel Cancel agent") and not find(rows, HINT)
    end)
    t.keys(" sc")
    T.eq({ "mine", 2 }, t.lua(MINE))
    t.keys(":Sherpa cancel<CR>")
    status(t, "■ waiting for you: review the plan")
    t.keys(" sc")
    T.eq({ "mine", 3 }, t.lua(MINE))
    t.lua("vim.keymap.del('n', '<leader>sc')")

    -- And from during one.
    t.keys(":Sherpa chat why?<CR>")
    status(t, "● replying to you")
    t.lua("vim.keymap.set('n', '<leader>sc', function() RAN = RAN + 1 end, { desc = 'mine' })")
    t.keys(":Sherpa cancel<CR>")
    vim.wait(1200)
    T.eq({ "mine", 3 }, t.lua(MINE), "it stays after the turn")
    t.keys(" sq")
    t.keys("j<CR>")
    T.eq({ "mine", 3 }, t.lua(MINE), "and after the session")
  end)
end)
