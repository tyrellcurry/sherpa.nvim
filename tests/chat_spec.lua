local H = require("helpers")
local tui = require("tui")
local sherpa = require("sherpa")
local chat = require("sherpa.chat")
local panel = require("sherpa.panel")
local api = vim.api

local function keys(k)
  api.nvim_feedkeys(api.nvim_replace_termcodes(k, true, false, true), "x", false)
end

local PLAN2 = { type = "plan", summary = "Only fix.", steps = { { title = "Fix add" } } }
local PARENS = vim.deepcopy(H.fix)
PARENS.edits = { { search = "  return a - b\n", replace = "  return (a + b)\n" } }

local function answer(text)
  return { type = "answer", text = text or "ok" }
end

-- What a message leads to ---------------------------------------------------------

T.test("chat: a question is only answered, a request only proposed, wherever the session is", function()
  local dir = H.fixture()
  vim.cmd.edit("calc.lua")
  local calls = H.script({ plan = { H.plan }, step = { H.fix, { type = "done" } }, ask = { answer(), PLAN2, answer(), PARENS } })
  sherpa.start("fix calc")
  local s = H.idle()
  local plan = s.plan
  s:send("what is this for?")
  H.idle()
  T.eq({ "plan_review", plan }, { s.state, s.plan })
  s:send("skip the docs")
  H.idle()
  T.eq({ "plan_review", "Only fix.", false }, { s.state, s.plan.summary, s.plan.accepted }, "a new plan has to be accepted too")
  s:accept()
  H.idle()
  local p = s.proposal
  s:send("why +?")
  H.idle()
  T.eq({ "change_review", p }, { s.state, s.proposal })
  s:send("wrap it in parens")
  H.idle()
  T.eq({ "change_review", "  return (a + b)", "change" }, { s.state, s.proposal.new_lines[4], H.next(s) })
  T.eq("  return a - b", H.read(dir .. "/calc.lua")[4], "nothing is applied")
  T.eq({ "plan", "ask", "ask", "step", "ask", "ask" }, vim.tbl_map(function(c)
    return c.kind
  end, calls))
  T.ok(H.log():find("Revised proposal, not applied yet: Fix add", 1, true))
end)

T.test("chat: what a message can lead to is said to the agent, and nothing else is taken from it", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local calls = H.script({ plan = { H.plan }, step = { H.fix }, ask = { H.fix, { type = "decide", answer = 1 }, { type = "discard" }, { type = "accept" } } })
  sherpa.start("fix calc")
  local s = H.idle()
  local function has(text)
    return calls[#calls].prompt:find(text, 1, true) ~= nil
  end
  s:send("go ahead and apply it")
  H.idle()
  T.ok(H.log():find('unexpected response type "change" for a ask request', 1, true), "there is no change before the plan is accepted")
  T.ok(has("You cannot accept, apply or save anything for them") and has("say that :Sherpa accept does it"))
  T.eq({ true, true, true, true, false, false }, { has('"type":"answer"'), has('"type":"clarify"'), has('"type":"plan"'), has('"type":"discard"'), has('"type":"change"'), has('"type":"decide"') })
  s:accept()
  H.idle()
  s:send("yes, do it")
  H.idle()
  T.ok(H.log():find('unexpected response type "decide"', 1, true))
  T.ok(has('"type":"change"'))
  s:send("forget it")
  H.idle()
  T.eq({ "change_review", "confirm" }, { s.state, H.next(s) }, "dropping needs a yes")
  T.ok(s.proposal)
  s:send("accept it")
  H.idle()
  T.ok(H.log():find('unexpected response type "accept"', 1, true))
  T.eq({ "change_review", "change" }, { s.state, H.next(s) }, "and another message takes that back")
end)

T.test("chat: a request that is not clear is asked about, and the answer is known to be one", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local calls = H.script({ plan = { { type = "clarify", text = "Which add?" }, H.plan }, step = { H.fix }, ask = { H.plan, { type = "clarify", text = "Faster or shorter?" }, PARENS } })
  sherpa.start("fix it")
  local s = H.idle()
  T.eq({ "held", nil }, { s.state, s.plan })
  T.ok(H.log():find("Agent\n  Which add?", 1, true))
  T.ok(H.status() and table.concat(panel.foot_lines(), "\n"):find("The agent asked you something", 1, true))
  s:send("the one in calc.lua")
  H.idle()
  T.eq("plan_review", s.state)
  T.ok(calls[2].prompt:find("[agent] Which add?", 1, true))
  s:accept()
  H.idle()
  s:send("make it better")
  H.idle()
  T.eq({ "change_review", "change" }, { s.state, H.next(s) }, "nothing changed")
  s:send("shorter")
  H.idle()
  T.ok(calls[#calls].prompt:find("make it better", 1, true) and calls[#calls].prompt:find("Faster or shorter?", 1, true))
end)

T.test("chat: a goal that is a question gets an answer and no plan", function()
  H.fixture()
  H.script({ plan = { answer("It adds.") }, ask = { H.plan } })
  sherpa.start("what does calc do?")
  local s = H.idle()
  T.eq({ "held", nil }, { s.state, s.plan })
  s:send("then fix it")
  H.idle()
  T.eq("plan_review", s.state)
end)

T.test("chat: a decision can be answered in words, by number or by name, or asked about first", function()
  local decision = { type = "decision", question = "Style?", options = { { label = "Plain", detail = "p" }, { label = "Fancy" } } }
  for text, want in pairs({ ["2"] = "Fancy", ["fancy."] = "Fancy", ["the plain one please"] = "Plain (p)", ["neither, use green"] = "green" }) do
    H.fixture()
    local calls = H.script({ plan = { decision, H.plan }, ask = {
      answer("Plain is shorter."),
      { type = "decide", answer = text:find("green") and "green" or 1 },
    } })
    sherpa.start("fix calc")
    local s = H.idle()
    s:send("which is shorter?")
    H.idle()
    T.eq("decision", s.state, "a question leaves it open")
    s:send(text)
    T.wait(function()
      return s.state == "plan_review"
    end, text)
    T.eq({ { question = "Style?", answer = want } }, s.decisions, text)
    T.ok(calls[#calls].prompt:find("A: " .. want, 1, true), "the next turn knows it")
    s:stop()
    sherpa.session = nil
  end
end)

T.test("chat: a new plan in the middle of the work replaces the old one only when it is accepted", function()
  local dir = H.fixture()
  vim.cmd.edit("calc.lua")
  local more = { type = "plan", summary = "More.", steps = { { title = "Add sub" } } }
  local s = H.to_change({ plan = { H.plan }, step = { H.fix, H.doc, H.doc }, ask = { more } })
  s:accept()
  H.idle()
  H.edit(s, 3, 3, { "-- My own comment." })
  s:send("also add sub")
  H.idle()
  T.eq({ "plan_review", nil }, { s.state, s.live })
  T.eq({ "Fix add", "Add sub", "Final Review" }, vim.tbl_map(function(st)
    return st.title
  end, s.plan.steps), "what is done stays")
  T.ok(H.foot():find("accept the plan, drop the open change", 1, true), "it says what is lost")
  s:discard()
  T.eq({ "change_review", "-- My own comment.", "Document add" }, { s.state, api.nvim_buf_get_lines(0, 2, 3, false)[1], s.plan.steps[2].title }, "everything is back, with the edits")
  s:send("also add sub")
  H.idle()
  s:accept()
  H.idle()
  T.eq("Add sub", s.plan.steps[2].title)
  T.eq("  return a + b", H.read(dir .. "/calc.lua")[4])
end)

-- While the agent works ------------------------------------------------------------

T.test("steer: a message stops what runs, its late result is ignored, and the work is done with the message in mind", function()
  local dir = H.fixture()
  vim.cmd.edit("calc.lua")
  local cancelled = 0
  local calls = H.script({ plan = { H.plan }, step = { { delay = 120, messages = { "Looking." }, response = H.fix } }, ask = { { delay = 200, response = PARENS } } })
  sherpa.start("fix calc")
  local s = H.idle()
  s:accept()
  local handle = s.busy.handle
  local cancel = handle.cancel
  handle.cancel = function()
    cancelled = cancelled + 1
    cancel()
  end
  s:send("with parens please")
  T.eq({ 1, "ask" }, { cancelled, s.busy.kind })
  vim.wait(150)
  T.eq({ nil, true }, { s.proposal, s.busy ~= nil }, "the first change comes too late")
  H.idle()
  T.eq({ "change_review", "  return (a + b)", 3 }, { s.state, s.proposal.new_lines[4], #calls })
  local prompt = calls[3].prompt
  T.ok(prompt:find("You were preparing the next change when the message came", 1, true))
  T.ok(prompt:find("Propose the next single change for the first plan step", 1, true), "it has the task that was interrupted")
  T.ok(prompt:find("While you were preparing the next change: with parens please", 1, true))
  T.eq("  return a - b", H.read(dir .. "/calc.lua")[4])
end)

T.test("steer: a question in between is answered, and the work starts over by itself", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local calls = H.script({ plan = { { delay = 80, response = H.plan } }, step = { { delay = 80, response = H.fix } }, ask = { { delay = 20, response = answer("Soon.") } } })
  sherpa.start("fix calc")
  local s = H.session()
  s:send("how long?")
  T.wait(function()
    return s.state == "plan_review"
  end, "the plan")
  T.ok(H.log():find("Soon.", 1, true))
  s:accept()
  s:send("how long?")
  s:send("really?") -- the message before it is given up, not the work
  T.wait(function()
    return s.state == "change_review" and not s.busy
  end, "the change")
  T.eq({ "plan", "ask", "plan", "step", "ask", "ask", "step" }, vim.tbl_map(function(c)
    return c.kind
  end, calls))
  T.ok(calls[6].prompt:find("[user] While you were preparing the next change: how long?", 1, true))
end)

T.test("steer: a review of an edit that is no longer there does not count", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local s = H.to_change({ plan = { H.plan }, step = { H.fix }, review = { { delay = 60, response = { type = "review", verdict = "approve", feedback = "Fine." } } }, ask = { answer() } })
  H.edit(s, 4, 4, { "  return b + a" })
  s:accept()
  H.edit(s, 4, 4, { "  os.exit()" })
  H.idle()
  T.eq("review", H.next(s))
  T.ok(H.log():find("You changed it again since, so the new version needs another look", 1, true))
  -- Interrupted by a question, the review of the old text does not start over.
  s:accept()
  H.edit(s, 4, 4, { "  return 0" })
  s:send("ok?")
  H.idle()
  T.eq({ "change_review", "review" }, { s.state, H.next(s) })
end)

T.test("steer: a revision that comes late never replaces what the user edited meanwhile", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local s = H.to_change({ plan = { H.plan }, step = { H.fix }, ask = { { delay = 60, response = PARENS } } })
  s:send("wrap it in parens")
  H.edit(s, 4, 4, { "  return b + a" })
  H.idle()
  T.eq("  return b + a", api.nvim_buf_get_lines(0, 3, 4, false)[1])
  T.ok(H.log():find("so your version stays", 1, true))
  -- Not touched while it works, an edited one is replaced on request.
  s:send("wrap it in parens")
  H.idle()
  T.eq({ "  return (a + b)", false }, { s.proposal.new_lines[4], s.proposal.user_edited })
end)

-- The message box ------------------------------------------------------------------

T.test("chat: the draft and what it is about stay until it is sent, the history is there after that", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local calls = H.script({ plan = { H.plan }, ask = { answer() } })
  sherpa.start("fix calc")
  local s = H.idle()
  local win, box = api.nvim_get_current_win(), panel.input_win
  vim.cmd("3,5Sherpa chat")
  T.eq(box, api.nvim_get_current_win())
  keys("iabout these<Esc>")
  T.eq({ box, "about these", 10 }, { api.nvim_get_current_win(), chat.text(), api.nvim_win_get_cursor(box)[2] }, "<Esc> only leaves Insert mode")
  keys("<Esc>")
  T.eq({ box, "about these" }, { api.nvim_get_current_win(), chat.text() }, "and does nothing in Normal mode")
  api.nvim_set_current_win(win)
  api.nvim_win_set_cursor(win, { 1, 0 })
  sherpa.chat()
  T.ok(H.title(box):find("calc.lua:3-5", 1, true), "the line under the cursor does not replace a selection")
  keys("<Esc>")
  api.nvim_win_set_cursor(box, { 1, 4 })
  sherpa.panel()
  T.eq(false, api.nvim_win_is_valid(box))
  sherpa.panel()
  box = panel.input_win
  T.eq({ "about these", { 1, 4 } }, { chat.text(), api.nvim_win_get_cursor(box) }, "hiding the sidebar keeps the draft and the cursor in it")
  T.ok(H.title(box):find("calc.lua:3-5", 1, true))
  api.nvim_set_current_win(box)
  keys("A lines<C-j>and more<CR>")
  H.call(calls, 2)
  T.ok(calls[2].prompt:find("Message: about these lines\nand more\nIt refers to calc.lua lines 3 to 5:", 1, true))
  T.eq({ "", box, "n" }, { chat.text(), api.nvim_get_current_win(), api.nvim_get_mode().mode }, "the box stays, empty")
  T.eq(nil, H.title(box):find("about", 1, true))
  api.nvim_set_current_win(win)
  sherpa.chat()
  T.ok(H.title(box):find("calc.lua:1", 1, true))
  keys("idraft<C-p>")
  T.eq("about these lines\nand more", chat.text())
  keys("i<C-n>")
  T.eq("draft", chat.text())
  -- It belongs to this session.
  s:stop()
  sherpa.start()
  T.eq("", chat.text())
  keys("i<C-p>")
  T.eq("", chat.text())
end)

T.test("chat: nothing is sent for an empty message, and Enter also sends from Normal mode", function()
  H.fixture()
  local calls = H.script({ plan = { H.plan } })
  sherpa.start()
  keys("i  <C-j> <CR>")
  T.eq({ 0, "new" }, { #calls, H.session().state })
  keys("ggcGfix it<Esc><CR>")
  H.idle()
  T.eq({ 1, "fix it" }, { #calls, H.session().goal })
end)

T.test("chat: exiting says that a draft is lost", function()
  H.fixture()
  H.to_change({ plan = { H.plan }, step = { H.fix } })
  sherpa.chat()
  keys("inot sent<Esc>")
  sherpa.exit()
  T.ok(table.concat(H.dialog().lines, "\n"):find("! The message that you have not sent will be lost.", 1, true))
end)

T.test("chat: a goal that cannot be sent goes below the draft that is there", function()
  H.fixture()
  sherpa.setup({ mappings = false, providers = { claude = { cmd = { "sherpa-no-claude" } } } })
  sherpa.start()
  keys("imine<Esc>")
  sherpa.start("fix it")
  T.eq({ "mine\nfix it", "new", panel.input_win }, { chat.text(), H.session().state, api.nvim_get_current_win() })
end)

T.test("chat: a file that is opened from the box goes to the code window, and the box stays", function()
  local dir = H.fixture()
  vim.cmd.edit("calc.lua")
  vim.fn.writefile({ "one", "two" }, dir .. "/other.lua")
  local win = api.nvim_get_current_win()
  H.to_change({ plan = { H.plan }, step = { H.fix } }, { follow = false })
  api.nvim_set_current_win(panel.input_win)
  keys("ia draft<Esc>")
  vim.cmd("edit +2 other.lua")
  vim.wait(20)
  T.eq({ win, "other.lua", { 2, 0 } }, { api.nvim_get_current_win(), vim.fn.expand("%:t"), api.nvim_win_get_cursor(0) })
  T.eq({ chat.buf, "a draft" }, { api.nvim_win_get_buf(panel.input_win), chat.text() })
  T.ok(panel.pins.box_foot and H.title(panel.input_win):find("Message", 1, true))
  T.eq({ "", "" }, { vim.wo[win].winbar, vim.wo[win].statuscolumn }, "with none of the look of the box")
end)

T.test("chat: a box that the user closes comes back with its draft", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local win = api.nvim_get_current_win()
  local s = H.to_change({ plan = { H.plan }, step = { H.fix } })
  api.nvim_set_current_win(panel.input_win)
  keys("ia draft<Esc>")
  vim.cmd("close")
  vim.wait(20)
  T.eq({ true, nil, nil }, { panel.is_open(), panel.input_win, panel.pins.box_foot })
  s:refresh()
  T.ok(H.foot():find("start Focus chat", 1, true), H.foot())
  api.nvim_set_current_win(win)
  vim.cmd("Sherpa chat")
  T.eq({ panel.input_win, "a draft" }, { api.nvim_get_current_win(), api.nvim_get_current_line() })
  T.ok(panel.pins.box_foot)
end)

local CHILD = [[
vim.cmd("runtime plugin/sherpa.lua")
vim.o.swapfile, vim.o.number = false, true
vim.g.mapleader = " "
local d = vim.fn.tempname() vim.fn.mkdir(d, "p") vim.cmd.cd(d)
vim.fn.writefile({ "local M = {}", "", "function M.add(a, b)", "  return a - b", "end", "", "return M" }, "calc.lua")
vim.cmd.edit("calc.lua")
vim.api.nvim_win_set_cursor(0, { 4, 5 })
require("sherpa").setup({ provider = "fake", providers = { fake = { script = function(req)
  if req.kind == "plan" then
    return { delay = 100, response = { type = "plan", summary = "A plan.", steps = { { title = "Fix add" } } } }
  elseif req.kind == "step" then
    return { delay = 1500, activity = "search", response = { type = "done" } }
  end
  return { delay = 700, response = { type = "answer", text = "Because of the sign." } }
end } } })
P = require("sherpa.panel")
S = function() return require("sherpa").session end
AT = function() return { vim.fn.expand("%:t"), vim.api.nvim_get_mode().mode, vim.api.nvim_win_get_cursor(0) } end
]]

T.test("chat: on a real screen, from the greeting to an answer", function()
  tui.with(CHILD, 120, 40, function(t)
    local find = tui.find
    t.keys(" ss")
    t.see("the greeting above the box, and the box apart from the Overview", function(rows)
      local hello, box, over = find(rows, "What are we working on today? Let's make a plan."), find(rows, "╭─ Message ──"), find(rows, "─ Overview ─ Demo ──")
      return hello and box and over and hello < box and rows[box - 1] == "" and rows[over - 1] == ""
        and rows[box + 1]:find("^│ Your goal +│$")
        and over - box == 6 and rows[over - 2]:find("^╰─ <CR> send | <C%-j> new line ──.*──╯$")
        and find(rows, "<Esc> Normal mode") and not find(rows, "<Tab>") and find(rows, "waiting for you: say what to work on")
    end)
    T.eq("i", t.lua("return AT()")[2])
    T.eq(vim.NIL, t.lua("return S().busy"))
    -- It grows with the text, up to a limit, and Chat stays in view above it.
    local function box_rows()
      return t.lua("return vim.api.nvim_win_get_height(P.input_win)")
    end
    T.eq(5, box_rows(), "with its title and its border")
    t.keys("one<C-j>two<C-j>three")
    T.eq(5, box_rows())
    t.keys("<C-j>four")
    T.eq(6, box_rows())
    t.keys(("<C-j>more"):rep(12) .. "<C-j>last")
    T.eq(10, box_rows())
    t.see("its last rows above the border, and the end of Chat", function(rows)
      local at = find(rows, "│ last ")
      return at and rows[at + 1]:find("^╰─ <CR> send") and find(rows, "Let's make a plan.")
    end)
    t.keys("<Esc>")
    t.see("the same box in Normal mode", function(rows)
      local at = find(rows, "│ last ")
      return at and rows[at + 1]:find("^╰──.*──╯$") and find(rows, "<leader>sc Configure | <leader>sq exit") and not find(rows, "<Tab>") and not find(rows, "to write")
    end)
    T.eq({ "message", "n", { 17, 3 } }, t.lua("return AT()"))
    t.keys("<C-w>h")
    T.eq({ "calc.lua", "n", { 4, 5 } }, t.lua("return AT()"), "in the code the cursor is where it was")
    t.keys("<C-w>l<C-w>j")
    t.lua("vim.api.nvim_set_current_win(P.input_win)")
    T.eq({ "message", "n", { 17, 3 } }, t.lua("return AT()"), "and so is the one in the draft")
    t.keys("ggVGcFix add<CR>")
    t.see("the goal and the plan, with an empty box", function(rows)
      return find(rows, "Goal: Fix add") and find(rows, "Plan proposed: A plan.") and find(rows, "<leader>sa accept the plan") and find(rows, "│ Ask or change plan. Press 'i' to write ")
    end)
    T.eq({ "message", "n", { 1, 0 } }, t.lua("return AT()"), "the cursor stays in the box, in Normal mode")
    T.eq(5, box_rows())

    -- About a selection, while the agent works.
    t.keys(" sa")
    t.see("the work", function(rows)
      return find(rows, "||||") and find(rows, "│ Ask or give direction. Press 'i' to write ") and find(rows, "<leader>sx Cancel agent | <leader>sc Configure")
    end)
    t.keys("<C-w>hVj:Sherpa chat<CR>")
    t.see("what it is about, below the loading bar", function(rows)
      return find(rows, "╭─ Message ─ about calc.lua:4-5 ──") and find(rows, "||||")
    end)
    t.keys("why?<CR>")
    t.see("the question and the loading bar", function(rows)
      return find(rows, "why?") and find(rows, "[about calc.lua lines 4 to 5]") and find(rows, "||||") and find(rows, "replying to you")
    end)
    -- The next message is written while the answer comes in.
    t.keys("iand then")
    local before = t.lua("return AT()")
    t.see("the answer, and the work that goes on", function(rows)
      return find(rows, "Because of the sign.") and find(rows, "preparing the next change") and find(rows, "│ and then ")
    end)
    T.eq(before, t.lua("return AT()"), "a reply moves nothing in the box")
    t.keys("?")
    T.eq("and then?", t.lua("return require('sherpa.chat').text()"))
  end)
end)

T.test("chat: the box says what a message is for, and how to write and send it when that is what the keys do", function()
  tui.with(CHILD, 120, 40, function(t)
    --- Wait for a box with these rows of text, and the keys in its border below.
    local function box(text, below, when)
      local more = ""
      if type(text) == "table" then
        text, more = text[1], text[2]
      end
      t.see(when .. ": " .. text .. " / " .. more .. " / " .. below, function(rows)
        local at = tui.find(rows, "╭─ Message ─")
        local function inside(row)
          return vim.trim((rows[row]:gsub("^│", ""):gsub("│$", "")))
        end
        return at and inside(at + 1) == text and inside(at + 2) == more
          and vim.trim((rows[at + 4]:gsub("─", ""):gsub("╰", ""):gsub("╯", ""))) == below
          and rows[at + 4]:find("^╰─.*─╯$")
      end)
    end
    local SEND, WRITE = "<CR> send | <C-j> new line", "Press 'i' to write"
    t.keys(" ss")
    box("Your goal", SEND, "a new session, Insert mode")
    t.keys("<Esc>")
    box("Your goal. " .. WRITE, "", "Normal mode")
    t.keys("<C-w>h")
    box("Your goal", "", "from the code, where i is for the code")
    t.keys("<C-w>l<C-w>k")
    box("Your goal", "", "from Chat")
    t.keys(" ss")
    box("Your goal. " .. WRITE, "", "back with the start key")
    t.keys("ix")
    box("x", SEND, "a text, Insert mode")
    t.keys("<Esc>")
    box("x", "", "a text, Normal mode")
    t.keys("sFix add")
    box("Fix add", SEND, "another one")
    -- Narrow: what does not fit in a row goes below it, or is left out of the border.
    t.keys("<Esc>:vertical resize 30<CR>dd")
    box({ "Your goal", WRITE }, "", "Normal mode, narrow") -- 24 cells
    t.keys("i")
    box("Your goal", "<CR> send", "Insert mode, narrow")
    t.keys("<Esc>:vertical resize 40<CR>i")
    box("Your goal", SEND, "Insert mode, less narrow")
    t.keys("Fix add<CR>")
    box({ "Add context or instructions", WRITE }, "", "while the agent plans")
    t.keys(":vertical resize 56<CR>")
    box("Ask or change plan. " .. WRITE, "", "the plan")
    t.keys("v")
    box("Ask or change plan. " .. WRITE, "", "any mode but Insert mode")
    t.keys("<Esc> sa")
    box("Ask or give direction. " .. WRITE, "", "the work")
    t.keys("R")
    box("Ask or give direction", SEND, "Replace mode")
    t.keys("<Esc>:Sherpa cancel<CR>")
    box("Ask or give direction. " .. WRITE, "", "a pause")
  end)
end)

T.test("chat: Chat, the Message box and the Overview are three windows, in both directions", function()
  for _, own in ipairs({ false, true }) do
    -- With the usual mappings of a config, and with none.
    local maps = own and "vim.keymap.set('n', '<C-j>', '<C-w>j', { desc = 'mine' }) vim.keymap.set('n', '<C-k>', '<C-w>k', { desc = 'mine' })\n" or ""
    for _, laststatus in ipairs({ 2, 3 }) do
      tui.with(maps .. "vim.o.laststatus = " .. laststatus .. "\n" .. CHILD, 110, 32, function(t)
        local function at(key, want)
          t.keys(key)
          local now = t.lua([[
            local names = { [P.log_win] = "chat", [P.input_win] = "message", [P.plan_win] = "overview" }
            return { names[vim.api.nvim_get_current_win()] or "code", vim.api.nvim_get_mode().mode }
          ]])
          T.eq({ want, "n" }, now, string.format("%s, laststatus %d, %s mappings", key, laststatus, own and "own" or "no"))
        end
        t.keys(" ssA draft<C-j>of two lines")
        at("<Esc>", "message")
        for _, keys in ipairs({ { "<C-j>", "<C-k>" }, { "<C-w>j", "<C-w>k" }, { "<C-w><C-j>", "<C-w><C-k>" }, { "<C-w>\27[B", "<C-w>\27[A" }, { "<C-w>w", "<C-w>W" } }) do
          at(keys[2], "chat")
          at(keys[1], "message")
          at(keys[1], "overview")
          at(keys[2], "message")
        end
        at("2<C-k>", "chat")
        at("2<C-j>", "overview")
        at("<C-w>h", "code")
        t.keys("<C-w>b")
        at("<C-k>", "message")
        T.eq({ { "A draft", "of two lines" }, { 2, 11 } }, t.lua("return { vim.api.nvim_buf_get_lines(0, 0, -1, false), vim.api.nvim_win_get_cursor(0) }"), "the draft and its cursor stay")
        -- In Insert mode <C-j> is only a new line.
        t.keys("A<C-j>x")
        T.eq({ "A draft", "of two lines", "x" }, t.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"))
        T.eq(own and "mine" or "Agent: the section below", t.lua("return vim.fn.maparg('<C-j>', 'n', false, true).desc"))
      end)
    end
  end
end)

T.test("chat: the box is a buffer to edit like any other", function()
  tui.with(CHILD, 120, 40, function(t)
    local function text()
      return t.lua("return vim.api.nvim_buf_get_lines(require('sherpa.chat').buf, 0, -1, false)")
    end
    local function did(keys, want, why)
      t.keys(keys)
      T.eq(want, text(), (why or "") .. " " .. keys)
      T.eq("message", t.lua("return AT()")[1])
    end
    t.keys(" ss")
    did("rename foo in foo and foo<Esc>", { "rename foo in foo and foo" })
    did("0wcwbar<Esc>u", { "rename foo in foo and foo" }, "undo")
    did(":s/foo/bar/g<CR>", { "rename bar in bar and bar" }, "a command")
    did("u", { "rename foo in foo and foo" })
    did("<C-r>", { "rename bar in bar and bar" }, "redo")
    did("0wciwbaz<Esc>w.", { "rename baz baz bar and bar" }, "a text object and a repeat")
    did("yyp", { "rename baz baz bar and bar", "rename baz baz bar and bar" }, "yank and put")
    did("ggVGJ", { "rename baz baz bar and bar rename baz baz bar and bar" }, "a linewise selection")
    did("0vee\"ad", { " baz bar and bar rename baz baz bar and bar" }, "a characterwise one, into a register")
    did("$\"ap", { " baz bar and bar rename baz baz bar and barrename baz" })
    did("0x:%s/ /\\r/g<CR>", vim.split("baz bar and bar rename baz baz bar and barrename baz", " "))
    did("gg<C-v>GI- <Esc>", vim.tbl_map(function(w)
      return "- " .. w
    end, vim.split("baz bar and bar rename baz baz bar and barrename baz", " ")), "a blockwise one")
    did("ggdGqqihi <Esc>q2@q", { "hihihi   " }, "a macro: q records")
    t.keys("<C-w>hgg0y$<C-w>b<C-w>k")
    did("ggVp", { "local M = {}" }, "text from the code")
    t.keys("yy<C-w>h")
    T.eq("local M = {}\n", t.lua("return vim.fn.getreg('\"')"), "and back")
    T.eq("n", t.lua("return AT()")[2])
  end)
end)

T.test("chat: long text wraps inside of the border, and scrolls with the cursor above it", function()
  tui.with(CHILD, 120, 40, function(t)
    --- The rows of text in the box, and whether the border is whole.
    local function box()
      local rows, out = t.rows(), {}
      local from = tui.find(rows, "╭─ Message ──")
      local i = from + 1
      while rows[i]:find("^│") do
        out[#out + 1] = rows[i]:match("^│ (.*) │$") or error("text in the border:\n" .. t.screen())
        i = i + 1
      end
      T.ok(rows[from]:find("──╮$") and rows[i]:find("^╰─.*─╯$"), t.screen())
      return out
    end
    --- The row of the box that the cursor is on.
    local function cursor()
      return t.lua("return vim.fn.winline()")
    end
    local words = {}
    for i = 1, 90 do
      words[i] = "word" .. i
    end
    t.keys(" ss" .. table.concat(words, " "))
    vim.wait(60)
    local rows = box()
    T.eq({ 8, 8 }, { #rows, cursor() })
    T.ok(vim.trim(rows[8]):find("word90$"), "the end is in view")
    T.eq({ table.concat(words, " ") }, t.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"), "it is one line")
    -- Every word is there once, whole, on the way to the top.
    local seen = {}
    t.keys("<Esc>")
    for _ = 1, 90 do
      for _, row in ipairs(box()) do
        for w in row:gmatch("%S+") do
          seen[w] = true
        end
      end
      T.ok(cursor() <= 8, "never on the border")
      t.keys("b")
    end
    vim.wait(60)
    T.eq("word1", box()[1]:match("^%S+"))
    for _, w in ipairs(words) do
      T.ok(seen[w], w .. " is never in view")
      seen[w] = nil
    end
    T.eq({}, seen, "no word is broken")
    -- The wheel scrolls the text and takes the cursor along.
    t.lua("vim.o.mouse = 'a'")
    t.keys("G$")
    local row = t.lua("return vim.api.nvim_win_get_position(P.input_win)[1]") + 4
    for _ = 1, 4 do
      t.keys(string.format("\27[<64;100;%dM", row))
      T.ok(cursor() <= 8, "never on the border")
    end
    vim.wait(60)
    T.eq("word1", box()[1]:match("^%S+"), "up to the start")
    -- Narrow, wide, and without the text: it is wrapped again and shrinks.
    for _, width in ipairs({ 30, 70, 24 }) do
      t.keys(":vertical resize " .. width .. "<CR>")
      vim.wait(80)
      T.eq(width - 6, vim.fn.strdisplaywidth(box()[1]), "as wide as the box")
    end
    t.keys("ggdG")
    vim.wait(60)
    T.eq(3, #box())
    t.keys("i" .. ("x"):rep(18))
    vim.wait(60)
    T.eq({ ("x"):rep(18), 1 }, { box()[1], cursor() }, "a full row, with the cursor right after it")
    t.keys("y")
    vim.wait(60)
    T.eq({ ("x"):rep(18), "y", 2 }, { box()[1], vim.trim(box()[2]), cursor() })
  end)
end)

T.test("chat: the box stays at every size of the terminal, with the draft in it", function()
  tui.with(CHILD, 120, 40, function(t)
    t.keys(" ssdraft one<C-j>draft two")
    t.keys("<Esc>")
    for _, size in ipairs({ { 120, 24 }, { 80, 24 }, { 80, 16 }, { 60, 12 }, { 120, 40 } }) do
      t.lua("vim.o.columns, vim.o.lines = ...", size[1], size[2])
      vim.wait(80)
      local now = t.lua([[
        local h = vim.api.nvim_win_get_height
        local foot = P.pins.box_foot and vim.api.nvim_win_get_config(P.pins.box_foot)
        return { box = h(P.input_win), log = h(P.log_win), plan = h(P.plan_win), cursor = vim.api.nvim_win_get_cursor(P.input_win), row = vim.fn.winline(), foot = foot and foot.row - (foot.relative == "editor" and vim.api.nvim_win_get_position(P.input_win)[1] + 1 or 0) }
      ]])
      local when = size[1] .. "x" .. size[2] .. " " .. vim.inspect(now)
      T.ok(now.box >= 2 and now.log >= 2 and now.plan >= 2, when)
      T.eq({ 2, 8 }, now.cursor, when)
      T.ok(now.row <= math.max(1, now.box - 2), "the cursor is in view, " .. when)
      T.eq(now.box > 2 and now.box - 1 or nil, now.foot, "the border is at its end, " .. when)
    end
    T.eq({ "message", "n", { 2, 8 } }, t.lua("return AT()"))
  end)
end)

T.test("chat: the settings come back to the draft as it was, and <Tab> writes a tab", function()
  tui.with(CHILD, 120, 40, function(t)
    t.keys(" ss")
    t.keys("one two<C-j>three\27[D\27[D")
    t.keys("X<Esc>")
    T.eq({ "message", "n", { 2, 3 } }, t.lua("return AT()"))
    t.keys(" sc")
    t.see("the settings", function()
      return t.screen():find("<Esc> save and exit ─╯", 1, true)
    end)
    T.ok(t.lua("return vim.b.sherpa_dialog"))
    t.keys("<Esc>")
    T.eq({ "message", "n", { 2, 3 } }, t.lua("return AT()"))
    t.keys("i<Tab>")
    T.eq("one two\nthr\tXee", t.lua("return require('sherpa.chat').text()"))
    t.keys("<Esc>u")
    T.eq("one two\nthrXee", t.lua("return require('sherpa.chat').text()"))
    t.keys("<CR>")
    t.see("the plan", function(rows)
      return tui.find(rows, "accept the plan")
    end)
    t.keys(" sc")
    T.ok(t.lua("return vim.b.sherpa_dialog"), "there are settings after that too")
    t.keys("<Esc>")
    T.eq({ "message", "n" }, vim.list_slice(t.lua("return AT()"), 1, 2))
  end)
end)
