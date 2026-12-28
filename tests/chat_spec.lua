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
  T.ok(table.concat(panel.plan_lines(), "\n"):find("accept the plan, drop the open change", 1, true), "it says what is lost")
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
  local win = api.nvim_get_current_win()
  vim.cmd("3,5Sherpa chat")
  keys("iabout these")
  keys("<Esc>")
  T.eq({ false, win, "about these" }, { chat.is_open(), api.nvim_get_current_win(), chat.text() })
  api.nvim_win_set_cursor(win, { 1, 0 })
  sherpa.chat()
  T.ok(H.title(panel.pins.input):find("calc.lua:3-5", 1, true), "the line under the cursor does not replace a selection")
  keys("A lines<C-j>and more<CR>")
  H.call(calls, 2)
  T.ok(calls[2].prompt:find("Message: about these lines\nand more\nIt refers to calc.lua lines 3 to 5:", 1, true))
  T.eq({ "", false, win }, { chat.text(), chat.is_open(), api.nvim_get_current_win() })
  sherpa.chat()
  T.ok(H.title(panel.pins.input):find("calc.lua:1", 1, true))
  keys("idraft<C-p>")
  T.eq("about these lines\nand more", chat.text())
  keys("i<C-n>")
  T.eq("draft", chat.text())
  keys("<Esc>")
  -- It belongs to this session.
  s:stop()
  sherpa.start()
  T.eq("", chat.text())
  keys("i<C-p>")
  T.eq("", chat.text())
end)

T.test("chat: nothing is sent for an empty message", function()
  H.fixture()
  local calls = H.script({ plan = { H.plan } })
  sherpa.start()
  keys("i  <C-j> <CR>")
  T.eq({ 0, "new", true }, { #calls, H.session().state, chat.is_open() })
end)

T.test("chat: exiting says that a draft is lost", function()
  H.fixture()
  H.to_change({ plan = { H.plan }, step = { H.fix } })
  sherpa.chat()
  keys("inot sent")
  keys("<Esc>")
  sherpa.exit()
  T.ok(table.concat(H.dialog().lines, "\n"):find("! The message that you have not sent will be lost.", 1, true))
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
S = function() return require("sherpa").session end
AT = function() return { vim.fn.expand("%:t"), vim.api.nvim_get_mode().mode, vim.api.nvim_win_get_cursor(0) } end
]]

T.test("chat: on a real screen, from the greeting to an answer", function()
  tui.with(CHILD, 120, 40, function(t)
    local find = tui.find
    t.keys(" ss")
    t.see("the greeting above the box, and the box above the Overview", function(rows)
      local hello, box, over = find(rows, "What are we working on today? Let's make a plan."), find(rows, "Your goal. <Tab> for the agent settings"), find(rows, "─ Overview ─ Demo ──")
      return hello and box and over and hello < box and box == over - 2 and find(rows, "<Tab> agent settings") and find(rows, "waiting for you: say what to work on")
    end)
    T.eq("i", t.lua("return AT()")[2])
    T.eq(vim.NIL, t.lua("return S().busy"))
    -- It grows with the text, up to a limit, and Comms stays in view above it.
    local function box_rows()
      return t.lua("return vim.api.nvim_win_get_height(require('sherpa.panel').pins.input)")
    end
    T.eq(2, box_rows(), "with its title")
    t.keys("one<C-j>two")
    T.eq(3, box_rows())
    t.keys(("<C-j>more"):rep(12))
    T.eq(9, box_rows())
    t.see("its last rows and the end of Comms", function(rows)
      return find(rows, "more") and find(rows, "Let's make a plan.")
    end)
    t.keys("<Esc>")
    t.see("no box", function(rows)
      return not find(rows, "more") and find(rows, "say what to work on")
    end)
    T.eq({ "calc.lua", "n", { 4, 5 } }, t.lua("return AT()"), "back in the code, where the cursor was")
    t.keys(" ss")
    t.see("the draft again", function(rows)
      return find(rows, "more")
    end)
    t.keys("<C-u>" .. ("\127\21"):rep(13) .. "Fix add")
    t.keys("<CR>")
    t.see("the goal and the plan", function(rows)
      return find(rows, "Goal: Fix add") and find(rows, "Plan proposed: A plan.") and find(rows, "<leader>sa accept the plan")
    end)
    T.eq({ "calc.lua", "n", { 4, 5 } }, t.lua("return AT()"), "sending goes back to the code too")

    -- About a selection, while the agent works.
    t.keys(" sa")
    t.see("the work", function(rows)
      return find(rows, "||||") and find(rows, "<leader>sc ask or steer") and find(rows, ":Sherpa cancel stop the agent")
    end)
    t.keys("Vj sc")
    t.see("what it is about, over the loading bar", function(rows)
      return find(rows, "calc.lua:4-5") and find(rows, "Ask, or say what to change") and find(rows, "||||")
    end)
    t.keys("why?<CR>")
    t.see("the question and the loading bar", function(rows)
      return find(rows, "why?") and find(rows, "[about calc.lua lines 4 to 5]") and find(rows, "||||") and find(rows, "replying to you")
    end)
    t.see("the answer, and the work that goes on", function(rows)
      return find(rows, "Because of the sign.") and find(rows, "preparing the next change")
    end)
  end)
end)
