-- <leader>sc: the provider, the model and the effort at any time in a session. With real keys,
-- see tui.lua, and two scripts in the place of the CLIs. They write down how they were started
-- and answer when the test says so. No other home, and no agent, is ever used.
local tui = require("tui")
local find = tui.find

local CHILD = [[
vim.o.swapfile = false
vim.g.mapleader = " "
DIR = vim.fn.tempname() .. "/project"
vim.fn.mkdir(DIR, "p")
DIR = vim.uv.fs_realpath(DIR)
vim.env.HOME = vim.fs.dirname(DIR)
vim.env.CODEX_HOME = vim.env.HOME .. "/.codex"
for _, name in ipairs({ "CONFIG", "DATA", "STATE", "CACHE" }) do
  vim.env["XDG_" .. name .. "_HOME"] = vim.env.HOME .. "/" .. name
end
vim.cmd.cd(DIR)
vim.fn.writefile({ "local M = {}", "", "function M.add(a, b)", "  return a - b", "end", "", "return M" }, "calc.lua")
local OUT = vim.env.HOME
for name, line in pairs({
  claude = [=[printf '{"type":"result","is_error":false,"result":%s}\n' "$(cat "$OUT/mine.$$")"]=],
  codex = [=[printf '{"type":"item.completed","item":{"type":"agent_message","text":%s}}\n' "$(cat "$OUT/mine.$$")"]=],
}) do
  vim.fn.writefile({
    "#!/bin/sh",
    "OUT=" .. OUT,
    "cat > \"$OUT/prompt\"",
    "echo \"" .. name .. " $*\" >> \"$OUT/started\"",
    -- Not without its Neovim: a test may end while the agent works.
    "until mv \"$OUT/reply\" \"$OUT/mine.$$\" 2> /dev/null; do kill -0 $PPID 2> /dev/null || exit; sleep 0.05; done",
    line,
    "echo " .. name .. " >> \"$OUT/ended\"",
  }, OUT .. "/" .. name)
  vim.uv.fs_chmod(OUT .. "/" .. name, 493)
end
vim.cmd.edit("calc.lua")
if BEFORE then BEFORE() end
vim.cmd("runtime plugin/sherpa.lua")
require("sherpa").setup({ providers = { claude = { cmd = { OUT .. "/claude", "-p" } }, codex = { cmd = { OUT .. "/codex", "exec", "-" } } } })
P = require("sherpa.panel")
C = require("sherpa.chat")
S = function() return require("sherpa").session end
local function read(name)
  return vim.uv.fs_stat(OUT .. "/" .. name) and vim.fn.readfile(OUT .. "/" .. name) or {}
end
STARTED = function() return read("started") end
ENDED = function() return read("ended") end
PROMPT = function() return table.concat(read("prompt"), "\n") end
DEFAULT = function() return vim.uv.fs_stat(require("sherpa.settings").path()) ~= nil end
local replies = {
  plan = { type = "plan", summary = "A plan.", steps = { { title = "Fix add" } } },
  change = { type = "change", step = 1, step_complete = true, title = "Fix add", explanation = "add subtracted", file = "calc.lua",
    edits = { { search = "  return a - b\n", replace = "  return a + b\n" } } },
  review = { type = "review", verdict = "approve", feedback = "Fine." },
  final = { type = "final_review", verdict = "pass", summary = "add works.", unverified = {} },
  answer = { type = "answer", text = "Because of the sign." },
}
REPLY = function(kind)
  vim.fn.writefile({ vim.json.encode(vim.json.encode(replies[kind])) }, OUT .. "/reply.new")
  assert(vim.uv.fs_rename(OUT .. "/reply.new", OUT .. "/reply"))
end
PANE = function()
  local names = { [P.log_win or 0] = "chat", [P.input_win or 0] = "message", [P.plan_win or 0] = "overview" }
  return names[vim.api.nvim_get_current_win()] or vim.fn.expand("%:t")
end
--- Everything that opening and closing the settings must leave alone.
KEPT = function()
  local s = S()
  return {
    PANE(), vim.api.nvim_get_mode().mode, vim.fn.winsaveview(), #vim.api.nvim_list_wins(),
    s.state, s.busy and { s.busy.kind, s.busy.id, s.busy.handle.pid } or false, s.goal or "", s.plan or false, s.agent,
    vim.api.nvim_buf_get_lines(C.buf, 0, -1, false), P.input_win and vim.api.nvim_win_get_cursor(P.input_win),
    vim.api.nvim_buf_get_lines(vim.fn.bufnr("calc.lua"), 0, -1, false), vim.fn.readfile("calc.lua"),
    s.proposal and { s.proposal.new_lines, s.proposal.user_edited, s.live ~= nil } or false,
    P.log_lines(), STARTED(), ENDED(), DEFAULT(),
  }
end
]]

local WRITE = ". Press 'i' to write"
local PANES = { ["calc.lua"] = "<C-w>h", chat = "<C-w>h<C-w>l<C-w>k<C-w>k", message = " ss", overview = " ss<C-w>j" }

--- Start a session, and send the goal if there is one.
local function start(t, goal)
  t.keys(" ss")
  T.wait(function()
    return t.lua("return vim.api.nvim_get_mode().mode == 'i' and PANE() == 'message'")
  end, "the Message box")
  t.keys(goal and goal .. "<CR>" or "<Esc>")
end

--- Type keys that each lead to another dialog, and wait for it.
local function press(t, ...)
  for _, k in ipairs({ ... }) do
    local before = t.lua("return vim.api.nvim_get_current_buf()")
    t.keys(k)
    T.wait(function()
      return t.lua("return vim.b.sherpa_dialog and vim.api.nvim_get_current_buf() ~= ...", before)
    end, "the dialog after " .. k)
  end
end

--- Close the dialog, or go back to the one before it.
local function esc(t)
  local before = t.lua("return vim.api.nvim_get_current_buf()")
  t.keys("<Esc>")
  T.wait(function()
    return t.lua("return vim.api.nvim_get_current_buf() ~= ...", before)
  end, "the dialog to close")
end

local function dialog(t)
  return t.lua("return vim.b.sherpa_dialog and vim.api.nvim_buf_get_lines(0, 0, -1, false) or false")
end

local function go(t, pane)
  t.keys(PANES[pane])
  T.eq(pane, t.lua("return PANE()"))
end

local function status(t, text)
  t.see(text, function(rows)
    return find(rows, text)
  end)
end

local function started(t, n)
  T.wait(function()
    return #t.lua("return STARTED()") == n
  end, n .. " turns")
  return t.lua("return STARTED()")[n]
end

--- Compare what KEPT() returned, one by one: all of it at once is too much to read.
local function same(before, after, when)
  for i = 1, 18 do
    T.eq(before[i], after[i], when .. ", " .. i)
  end
end

T.test("configure: from every pane in every state, and back to it with everything as it was", function()
  tui.with(CHILD, 120, 40, function(t)
    --- @param invite string what the empty Message box says
    --- @param key string the hint next to the ones that are always there
    local function check(invite, key, when)
      t.see(when .. ": " .. invite, function(rows)
        return find(rows, "│ " .. invite .. " ") and find(rows, "c Configure") and (find(rows, "sx Cancel agent") ~= nil) == (key == "x")
          and not find(rows, "<Tab>")
      end)
      T.wait(function()
        return #t.lua("return STARTED()") - #t.lua("return ENDED()") == (key == "x" and 1 or 0)
      end, when .. ": the process of the agent")
      go(t, "message")
      t.see(when .. ": how to write", function(rows)
        return find(rows, "│ " .. invite .. WRITE .. " ") and find(rows, "Configure")
      end)
      t.keys("imy draft<C-j>of two rows<Esc>kw")
      for pane in pairs(PANES) do
        go(t, pane)
        local before = t.lua("return KEPT()")
        T.eq("n", before[2])
        press(t, " sc")
        local rows = dialog(t)
        T.ok(rows and rows[1] == " Provider   Claude Code", when .. ", " .. pane .. ": " .. vim.inspect(rows))
        T.eq(when ~= "new", table.concat(rows, "\n"):find("The next turn uses this. Nothing is sent now", 1, true) ~= nil)
        esc(t)
        same(before, t.lua("return KEPT()"), when .. ", " .. pane)
      end
      t.lua("vim.api.nvim_buf_set_lines(C.buf, 0, -1, false, {})")
      go(t, "calc.lua")
    end
    start(t)
    t.keys("<C-w>h")
    check("Your goal", "", "new")
    t.keys(" ssiFix add<CR><C-w>h")
    check("Add context or instructions", "x", "planning")
    t.lua("REPLY('plan')")
    status(t, "review the plan")
    check("Ask or change plan", "", "plan proposed")
    t.keys(" sa")
    check("Ask or give direction", "x", "working")
    t.lua("REPLY('change')")
    status(t, "review the change")
    check("Ask or suggest changes", "", "change proposed")
    t.keys("GOmine<Esc>")
    check("Ask about your edits", "", "manually editing")
    t.keys("u")
    check("Ask or suggest changes", "", "undone")
    t.keys("<C-r>")
    status(t, "your edits need a review")
    t.keys(" sa")
    check("Ask about the review", "x", "reviewing")
    t.lua("REPLY('review')")
    status(t, "Accept edits")
    t.keys(" sa")
    check("Ask about the review", "x", "the final review")
    t.lua("REPLY('final')")
    status(t, "■ done")
    check("Ask a follow-up", "", "completed")
    T.eq(4, #t.lua("return STARTED()"), "and the agent only ran for what was asked of it")
    T.eq("mine", t.lua("return vim.fn.readfile('calc.lua')[7]"))
  end)
end)

T.test("configure: a change while the agent works counts from the next turn on, and nothing is lost", function()
  tui.with(CHILD, 120, 40, function(t)
    start(t, "Fix add")
    T.eq("claude -p", started(t, 1))
    t.keys("ia draft<Esc><C-w>h")
    local before = t.lua("return KEPT()")
    press(t, " sc")
    press(t, "<CR>", "j<CR>", "j<CR>", "j<CR>") -- there is no list of models, so one is typed
    T.ok(dialog(t)[1] == "", vim.inspect(dialog(t)))
    t.keys("<Esc>") -- to Normal mode
    esc(t)
    T.eq({ " Provider   Codex", " Model      CLI default", " Effort     CLI default" }, vim.list_slice(dialog(t), 1, 3), "back from the ID")
    press(t, "<CR>", "j<CR>", "my-model<CR>", "j<CR>", "jjj<CR>")
    T.eq({ " Provider   Codex", " Model      my-model", " Effort     high", " [ ] Set as default" }, vim.list_slice(dialog(t), 1, 4))
    T.eq("claude", t.lua("return S().agent.provider"), "not before the dialog is closed")
    esc(t)
    local after = t.lua("return KEPT()")
    T.eq({ provider = "codex", model = "my-model", effort = "high" }, after[9])
    T.eq({ "You", "  Use Codex · my-model · high effort from the next turn." }, vim.list_slice(after[15], #after[15] - 1))
    after[9], after[15] = before[9], before[15]
    same(before, after, "the turn, its process, the pane, the cursor and the draft")
    status(t, "Overview ─ next turn: Codex · my-model · high effort")
    vim.wait(100)
    T.eq({ { "claude -p" }, {}, false }, t.lua("return { STARTED(), ENDED(), DEFAULT() }"), "nothing is sent or saved")

    -- The turn ends with the agent it began with, and the plan is there.
    t.lua("REPLY('plan')")
    status(t, "review the plan")
    status(t, "Overview ─ Codex · my-model · high effort")
    T.eq({ { "claude -p" }, { "claude" } }, t.lua("return { STARTED(), ENDED() }"))
    t.keys(" sa")
    T.eq("codex exec --model my-model --effort high -", started(t, 2))
    local prompt = t.lua("return PROMPT()")
    T.ok(prompt:find("Fix add", 1, true) and prompt:find("Accepted the plan.", 1, true), "the new agent gets all that was said")
    T.ok(not prompt:find("Use Codex", 1, true), "and not what it is")

    -- Changed again and cancelled: the turn that runs is the one that stops.
    press(t, " sc<CR>", "k<CR>")
    esc(t)
    status(t, "next turn: Claude Code · CLI defaults")
    t.keys(" sx")
    status(t, "paused: continue or replan")
    status(t, "Overview ─ Claude Code · CLI defaults")
    t.keys(" sa")
    T.eq("claude -p", started(t, 3))
    t.lua("REPLY('change')")
    status(t, "review the change")

    -- With edits in the change, which the other agent then reviews.
    t.keys("ggOmine<Esc>")
    status(t, "your edits need a review")
    before = t.lua("return KEPT()")
    press(t, " sc<CR>", "j<CR>")
    esc(t)
    after = t.lua("return KEPT()")
    T.eq({ before[12], before[13], before[14], before[8] }, { after[12], after[13], after[14], after[8] }, "the edits and the plan")
    T.eq(3, #t.lua("return STARTED()"))
    t.keys(" sa")
    T.eq("codex exec -", started(t, 4))
    T.ok(t.lua("return PROMPT()"):find("mine", 1, true))
    t.lua("REPLY('review')")
    status(t, "Accept edits")

    -- A question while the final review runs: that goes on by itself, also with the dialog open.
    t.keys(" sa")
    started(t, 5)
    t.keys(":Sherpa chat why?<CR>")
    T.eq("codex exec -", started(t, 6))
    press(t, " sc<CR>", "k<CR>") -- Claude Code, not closed yet
    t.lua("REPLY('answer')")
    T.eq("codex exec -", started(t, 7), "not with half of a choice")
    T.eq(" Provider   Claude Code", dialog(t)[1], "and the dialog stays")
    press(t, "jj<CR>", "j<CR>")
    esc(t)
    t.lua("REPLY('final')")
    status(t, "■ done")
    T.eq("  return a + b", t.lua("return vim.fn.readfile('calc.lua')[5]"))

    -- Done: the next message is for the new one.
    T.eq(7, #t.lua("return STARTED()"))
    t.keys(" ss0Da<CR>") -- an empty message is not sent
    t.keys("iand now?<CR>")
    T.eq("claude -p --effort low", started(t, 8))
    T.eq({ "a draft", false }, { before[10][1], t.lua("return DEFAULT()") }, "never the default of other sessions")
  end)
end)

T.test("configure: a version of Claude is pinned in the list, saved, and what new sessions pass to the CLI", function()
  tui.with(CHILD, 120, 40, function(t)
    start(t)
    press(t, " scj<CR>")
    T.eq({
      " ● CLI default",
      "   claude-opus-5-6",
      "   claude-opus-5-5",
      "   claude-sonnet-5-6",
      "   claude-sonnet-5-5",
      "   claude-fable-5-2",
      "   claude-fable-5-1",
      "   claude-haiku-5-5",
      "   opus     alias, the CLI picks the version",
      "   sonnet   alias, the CLI picks the version",
      "   haiku    alias, the CLI picks the version",
      "   fable    alias, the CLI picks the version",
      "   Other model ID…",
    }, dialog(t))
    status(t, "opus     alias, the CLI picks the version")
    press(t, "j<CR>", "j<CR>", "jjj<CR>")
    T.eq({ " Model      claude-opus-5-6", " Effort     high" }, vim.list_slice(dialog(t), 2, 3))
    press(t, "j<CR>") -- Set as default
    esc(t)
    status(t, "Overview ─ Claude Code · claude-opus-5-6 · high")
    t.keys(":Sherpa exit keep<CR>")
    start(t, "Fix add")
    T.eq("claude -p --model claude-opus-5-6 --effort high", started(t, 1))
    -- An alias is passed on as the alias that it is.
    press(t, " scj<CR>", ("j"):rep(7) .. "<CR>")
    esc(t)
    status(t, "next turn: Claude Code · opus · high")
    t.keys(" sx")
    status(t, "no plan yet")
    t.keys(" ssiagain<CR>")
    T.eq("claude -p --model opus --effort high", started(t, 2))
  end)
end)

T.test("configure: the keys are only there in a session, and never taken from the user", function()
  local MAP = "return { vim.fn.maparg('<leader>sc', 'n', false, true).desc or '', vim.fn.maparg('<leader>sx', 'n', false, true).desc or '', RAN or 0 }"
  tui.with(CHILD, 120, 40, function(t)
    T.eq({ "", "", 0 }, t.lua(MAP))
    start(t)
    T.eq({ "Agent: choose the provider, the model and the effort", "", 0 }, t.lua(MAP))
    for _, mode in ipairs({ "i", "x", "o", "t" }) do
      T.eq("", t.lua("return vim.fn.maparg('<leader>sc', ...)", mode), mode)
    end
    t.keys(" sq")
    t.keys("j<CR>")
    T.eq({ "", "", 0 }, t.lua(MAP), "gone with the session")
    t.keys(":Sherpa settings<CR>")
    T.eq(false, dialog(t))
    T.ok(t.lua("return vim.fn.execute('messages')"):find("no session. Start one with <leader>ss", 1, true))
    -- Of the user, from the middle of a session.
    start(t)
    t.lua("vim.keymap.set('n', '<leader>sc', function() RAN = (RAN or 0) + 1 end, { desc = 'mine' })")
    t.keys(" sc")
    T.eq({ "mine", "", 1 }, t.lua(MAP))
    t.keys(":Sherpa exit keep<CR>")
    T.eq({ "mine", "", 1 }, t.lua(MAP), "and it stays")
  end)
  -- Of the user, from before Sherpa.
  local mine = "BEFORE = function() for _, k in ipairs({ 'sc', 'sx' }) do vim.keymap.set('n', '<leader>' .. k, function() RAN = (RAN or 0) + 1 end, { desc = 'mine' }) end end\n"
  tui.with(mine .. CHILD, 120, 40, function(t)
    start(t, "Fix add")
    status(t, "● planning")
    t.see("both commands instead of the keys", function(rows)
      local text = table.concat(rows, " ")
      return text:find(":Sherpa cancel", 1, true) and text:find(":Sherpa settings", 1, true)
    end)
    t.keys(" sc sx")
    T.eq({ "mine", "mine", 2 }, t.lua(MAP))
    T.eq(false, dialog(t))
    status(t, "● planning")
    t.keys(":Sherpa settings<CR>")
    T.ok(dialog(t), "the command opens it")
    t.keys("<Esc>:Sherpa cancel<CR>")
    status(t, "no plan yet")
    t.keys(":Sherpa exit keep<CR>")
    vim.wait(1100) -- the late press is over
    T.eq({ "mine", "mine", 2 }, t.lua(MAP))
  end)
end)

T.test("configure: however the dialog is left, the choice counts and the focus is where the user went", function()
  tui.with(CHILD, 120, 40, function(t)
    local WINS = "return #vim.tbl_filter(function(w) return vim.b[vim.api.nvim_win_get_buf(w)].sherpa_dialog or vim.b[vim.api.nvim_win_get_buf(w)].sherpa_frame end, vim.api.nvim_list_wins())"
    local function left(pane, effort, how)
      vim.wait(60)
      T.eq({ 0, pane, "n" }, { t.lua(WINS), t.lua("return PANE()"), t.lua("return vim.api.nvim_get_mode().mode") }, how)
      T.eq(effort, t.lua("return S().agent.effort or 'none'"), how)
    end
    start(t)
    t.keys("ia draft<Esc><C-w>h")
    press(t, " scjj<CR>", "j<CR>")
    t.keys(":Sherpa start<CR>")
    left("message", "low", "to the Message box, from the dialog")
    t.keys("<C-w>h")
    press(t, " scjj<CR>", "j<CR>")
    t.keys("<CR>")
    t.keys(":Sherpa activity<CR>")
    left("chat", "medium", "to Chat, from the list of efforts")
    press(t, " scj<CR>", ("j"):rep(11) .. "<CR>", "<CR>", ("j"):rep(12) .. "<CR>")
    T.eq({ "" }, dialog(t), "the ID of a model")
    t.keys("<Esc>:Sherpa start<CR>")
    left("message", "medium", "to the Message box, from the ID")
    T.eq("fable", t.lua("return S().agent.model"))
    -- All in one go: no key is for the Message box below, where <CR> would send the draft, and an
    -- empty ID is no choice.
    press(t, " sc")
    t.keys("jj<CR>j<CR>k<CR>j<CR><CR><CR>j<CR>")
    T.wait(function()
      return t.lua("return vim.api.nvim_get_mode().mode") == "i"
    end, "the ID of a model")
    press(t, "<CR>")
    T.eq({ " Model      fable   alias, the CLI picks the version", " Effort     high", " [ ] Set as default" }, vim.list_slice(dialog(t), 2, 4))
    press(t, "j<CR>", "k<CR>")
    esc(t)
    T.eq({ "message", "new", "a draft", "medium" }, t.lua("return { PANE(), S().state, C.text(), S().agent.effort }"))
    go(t, "overview")
    press(t, " scjj<CR>", "k<CR>")
    t.keys(":q<CR>")
    left("overview", "low", "closed as a window")
    t.keys(" sc")
    t.keys(":Sherpa settings<CR>")
    T.eq(2, t.lua(WINS), "one dialog and its frame, not two")
    t.keys("<Esc>")

    -- From Insert mode with a mapping of the user, with the sidebar hidden, and in another tab.
    t.lua("vim.keymap.set('i', '<F2>', '<Cmd>Sherpa settings<CR>')")
    t.keys(" ss0wi")
    t.lua("vim.api.nvim_input('<F2>')")
    vim.wait(60)
    T.ok(dialog(t))
    t.keys("<Esc>")
    vim.wait(60)
    t.keys("new ")
    T.eq({ "a new draft", "i" }, t.lua("return { C.text(), vim.api.nvim_get_mode().mode }"), "typing goes on")
    t.keys("<Esc><C-w>h3G:Sherpa panel<CR>")
    t.keys(" sc")
    T.ok(dialog(t))
    t.keys("<Esc>")
    T.eq({ "calc.lua", { 3, 0 }, false }, t.lua("return { PANE(), vim.api.nvim_win_get_cursor(0), P.is_open() }"))
    t.keys(":tabnew<CR>")
    t.keys(" sc")
    t.keys("<Esc>")
    T.eq({ 2, 1 }, t.lua("return { vim.fn.tabpagenr(), #vim.api.nvim_tabpage_list_wins(0) }"))
    t.keys(":tabclose<CR>")

    -- Only the checkbox makes it the default.
    T.eq(false, t.lua("return DEFAULT()"))
    t.keys(" scjjj<CR>")
    T.eq({ true, " [x] Set as default" }, { t.lua("return DEFAULT()"), dialog(t)[4] })
    t.keys("<CR>")
    T.eq({ false, " [ ] Set as default" }, { t.lua("return DEFAULT()"), dialog(t)[4] })
    -- The session ends under a list.
    t.keys("kkk<CR>")
    t.keys(":Sherpa exit keep<CR>")
    vim.wait(60)
    T.eq({ 0, 1, "" }, { t.lua(WINS), t.lua("return #vim.api.nvim_list_wins()"), t.lua("return vim.v.errmsg") })
  end)
end)
