-- What a message does to a plan that is accepted: it only adds to what is left to do. Another
-- plan is an offer, and whatever is open stays until the user has agreed twice.
local H = require("helpers")
local sherpa = require("sherpa")
local panel = require("sherpa.panel")
local tasks = require("sherpa.tasks")
local api = vim.api

local function keys(k)
  api.nvim_feedkeys(api.nvim_replace_termcodes(k, true, false, true), "x", false)
  vim.wait(20)
end

local ICON = { done = "✓ ", active = "▶ ", pending = "" }
local function titles(steps)
  return vim.tbl_map(function(st)
    return ICON[st.status] .. st.title
  end, steps)
end

local function update(steps, more)
  return vim.tbl_extend("force", { type = "plan_update", summary = "", steps = steps }, more or {})
end

local TESTS = { title = "Update tests", detail = "cover add" }
local ADD_TESTS = update({ TESTS }, { summary = "Nothing covers add yet." })
-- An agent that sends everything again, in other words, although only the tests are new.
local ECHO = {
  type = "plan",
  summary = "I added the tests.",
  steps = { { title = "1. Fix the add", detail = "use +" }, { title = "Document add", detail = "comment" }, { title = "Add unit tests", detail = "cover add" }, { title = "Final Review" } },
}
local NEW_PLAN = { type = "replan", asked = true, reason = "You want to start over", summary = "Another route.", steps = { { title = "Rename add", detail = "to plus" } } }
local ANSWER = { type = "answer", text = "ok" }
local REVIEW = { type = "review", verdict = "approve", feedback = "Fine." }
local TEST_CHANGE = {
  type = "change",
  step = 3,
  step_complete = true,
  title = "Cover add",
  file = "calc_spec.lua",
  create = true,
  content = "assert(require('calc').add(1, 2) == 3)\n",
}

--- Everything that a message must not touch.
local function snapshot(s)
  return vim.deepcopy({
    state = s.state,
    next = s:action(),
    buffer = s.live and api.nvim_buf_get_lines(s.live.buf, 0, -1, false),
    marks = s.live and H.marks(s.live.buf),
    proposal = s.proposal and { s.proposal.title, s.proposal.new_lines, s.proposal.agent_lines, s.proposal.user_edited, s.proposal.reviewed, s.proposal.seen },
    window = api.nvim_get_current_win(),
    view = vim.fn.winsaveview(),
    undo = vim.fn.undotree().seq_cur,
    accepted = #s.accepted,
    live = s.live ~= nil,
  })
end

--- Send a message and check that it moved nothing.
local function send_keeps(s, text, what)
  local before, live = snapshot(s), s.live
  s:send(text)
  H.idle()
  T.eq(before, snapshot(s), what or text)
  T.ok(live == s.live, "the change was never taken out of the file")
end

local function start(responses, opts)
  local dir = H.fixture()
  vim.cmd.edit("calc.lua")
  responses.plan = responses.plan or { H.plan }
  responses.step = responses.step or { H.fix, H.doc, TEST_CHANGE }
  local s, calls = H.to_change(responses, opts)
  return s, calls, dir
end

T.test("revision: asking for tests adds one task before the Final Review, and the open change stays", function()
  local s, calls, dir = start({ ask = { ADD_TESTS }, review = { REVIEW } })
  local want = { "▶ Fix add", "Document add", "Update tests", "Final Review" }
  api.nvim_win_set_cursor(0, { 5, 1 })
  send_keeps(s, "I think we need a step to add tests too or update the tests")
  T.eq({ "change_review", "change", want }, { s.state, H.next(s), titles(s.plan.steps) })
  T.eq({ true, nil, nil }, { s.plan.accepted, s.before_plan, s.confirm })
  T.eq({ 1, 4 }, { panel.current_step(s) })
  T.eq(" Planned Tasks  step 1 of 4", panel.plan_lines()[1])
  T.ok(H.log():find("Agent\n  Plan updated: added Update tests. Nothing covers add yet.", 1, true), H.log())
  for _, gone in ipairs({ "New plan", "Plan, waiting", "drop" }) do
    T.eq(nil, (H.log() .. table.concat(panel.plan_lines(), "\n") .. H.foot()):find(gone, 1, true), gone)
  end

  -- Asked again and again, whatever the agent sends for it. An edit of the user stays too, and
  -- so does what a review said of it.
  H.edit(s, 4, 4, { "  return b + a -- mine" })
  send_keeps(s, "add tests")
  T.eq("review", H.next(s))
  s:accept()
  H.idle()
  T.eq("change", H.next(s))
  send_keeps(s, "update the tests please")
  T.eq(want, titles(s.plan.steps), "once")
  T.ok(H.log():find("The plan stays as it is: it has that already.", 1, true))
  T.eq("  return a - b", H.read(dir .. "/calc.lua")[4], "nothing is applied")

  -- The accept key does what it did, and the added task gets its turn.
  s:accept()
  H.idle()
  T.eq("  return b + a -- mine", H.read(dir .. "/calc.lua")[4])
  T.eq({ "✓ Fix add", "▶ Document add", "Update tests", "Final Review" }, titles(s.plan.steps))
  s:accept()
  H.idle()
  T.eq({ "Cover add", 3 }, { s.proposal.title, s.proposal.step })
  T.ok(calls[#calls].prompt:find("3. [pending] Update tests: cover add\n4. [pending] Final Review", 1, true), "the agent works from the same plan")
  s:accept()
  H.idle()
  T.eq({ "done", { "✓ Fix add", "✓ Document add", "✓ Update tests", "✓ Final Review" } }, { s.state, titles(s.plan.steps) })
end)

T.test("revision: a whole plan that is sent again only adds what is new", function()
  local s = start({ ask = { ECHO, ECHO, { type = "plan", summary = "Only tests.", steps = { TESTS } }, { type = "replan", asked = false, reason = "Tests are missing", steps = ECHO.steps } } })
  s:accept()
  H.idle()
  local want = { "✓ Fix add", "▶ Document add", "Update tests", "Final Review" }
  for _, text in ipairs({ "add tests", "add tests", "tests!", "and tests?" }) do
    send_keeps(s, text)
    T.eq(want, titles(s.plan.steps), text .. ": what is done stays done, and what is missing is not dropped")
  end
  T.eq("comment", s.plan.steps[2].detail)
end)

T.test("revision: after the work it goes on, and what is done is not done again", function()
  local s, calls, dir = start({ ask = { ADD_TESTS } })
  s:accept()
  H.idle()
  s:accept()
  H.idle()
  T.eq("done", s.state)
  local before = H.read(dir .. "/calc.lua")
  s:send("we need tests")
  H.idle()
  T.eq({ "held", "next", { "✓ Fix add", "✓ Document add", "Update tests", "Final Review" } }, { s.state, H.next(s), titles(s.plan.steps) })
  T.ok(H.foot():find("Continue", 1, true))
  sherpa.accept()
  H.idle()
  T.eq({ "step", "Cover add", 3 }, { calls[#calls].kind, s.proposal.title, s.proposal.step })
  T.eq(before, H.read(dir .. "/calc.lua"))
  s:accept()
  H.idle()
  T.eq({ "done", 1 }, { s.state, #vim.tbl_filter(function(st)
    return st.review
  end, s.plan.steps) })
end)

T.test("revision: while the agent works, that work goes on with the new plan", function()
  local slow = { delay = 80, response = H.doc }
  local s, calls = start({ step = { H.fix, slow, slow, TEST_CHANGE }, ask = { ADD_TESTS }, final = { { delay = 80, response = H.pass } } })
  s:accept()
  T.eq("step", s.busy.kind)
  s:send("add tests")
  T.wait(function()
    return s.state == "change_review" and not s.busy
  end, "the change that was in the making")
  T.eq({ "Document add", { "✓ Fix add", "▶ Document add", "Update tests", "Final Review" } }, { s.proposal.title, titles(s.plan.steps) })
  s:accept()
  H.idle()
  T.eq("Cover add", s.proposal.title)

  -- During the Final Review: the tests come first, and then it is done again.
  s:stop()
  sherpa.session = nil
  s, calls = start({ step = { H.fix, H.doc, TEST_CHANGE }, ask = { ADD_TESTS }, final = { { delay = 80, response = H.pass } } })
  s:accept()
  H.idle()
  s:accept()
  T.eq("final", s.busy.kind)
  s:send("add tests")
  T.wait(function()
    return s.state == "change_review" and not s.busy
  end, "the tests")
  T.eq({ "✓ Fix add", "✓ Document add", "▶ Update tests", "Final Review" }, titles(s.plan.steps))
  s:accept()
  H.idle()
  T.eq({ "done", "final" }, { s.state, calls[#calls].kind })
end)

T.test("revision: the review of an edit goes on, and so does a revision", function()
  for _, kind in ipairs({ "review", "revise" }) do
    local s, calls = start({
      ask = { ADD_TESTS },
      review = { { delay = 60, response = REVIEW } },
      revise = { { delay = 60, response = H.fix } },
    })
    if kind == "review" then
      H.edit(s, 4, 4, { "  return b + a" })
      s:accept()
    else
      s:revise("shorter")
    end
    s:send("add tests")
    T.wait(function()
      return #calls == 5 and not s.busy
    end, kind)
    T.eq({ kind, "change_review", "change" }, { calls[5].kind, s.state, H.next(s) })
    T.eq({ "▶ Fix add", "Document add", "Update tests", "Final Review" }, titles(s.plan.steps))
    s:stop()
    sherpa.session = nil
  end
end)

T.test("revision: a fix for the Final Review that is open does not finish what is added", function()
  local issues = { type = "final_review", verdict = "issues", summary = "no comment" }
  local one = { type = "plan", summary = "Fix it.", steps = { { title = "Fix add" } } }
  local s, calls = start({ plan = { one }, step = { H.fix, H.doc, TEST_CHANGE }, final = { issues, H.pass }, ask = { ADD_TESTS } })
  s:accept()
  H.idle()
  s:next()
  H.idle()
  T.eq({ "Document add", 2 }, { s.proposal.title, s.proposal.step })
  send_keeps(s, "add tests")
  T.eq({ { "✓ Fix add", "Update tests", "▶ Final Review" }, 3 }, { titles(s.plan.steps), s.proposal.step }, "the fix belongs to the same task")
  s:accept()
  T.eq("pending", s.plan.steps[2].status)
  H.idle()
  T.eq({ "Cover add", 2 }, { s.proposal.title, s.proposal.step })
  s:accept()
  H.idle()
  T.eq({ "done", "final" }, { s.state, calls[#calls].kind })
end)

T.test("revision: a turn that fails or is cancelled changes nothing", function()
  local s = start({ ask = { { error = "overloaded" }, { hang = true }, { type = "plan_update", steps = { { detail = "no title" } } }, { type = "replan", steps = {} } }, replan = { { error = "overloaded" }, { hang = true }, { type = "answer", text = "no" } } })
  H.edit(s, 4, 4, { "  return b + a" })
  local plan = vim.deepcopy(s.plan)
  local function same(what)
    T.eq(plan, s.plan, what)
    T.eq({ nil, nil, nil }, { s.before_plan, s.offer, s.confirm }, what)
  end
  send_keeps(s, "add tests", "an error")
  same("an error")
  local before = snapshot(s)
  s:send("add tests")
  s:cancel()
  T.eq(before, snapshot(s), "cancelled")
  same("cancelled")
  send_keeps(s, "add tests", "a bad update")
  send_keeps(s, "add tests", "a bad plan")
  same("bad replies")
  -- The same for a whole new plan that the user asks for.
  s:replan("again")
  H.idle()
  T.eq(before, snapshot(s), "a new plan that fails")
  s:replan("again")
  s:cancel()
  T.eq(before, snapshot(s), "a new plan that is cancelled")
  s:replan("again")
  H.idle()
  T.eq(before, snapshot(s), "a new plan that is none")
  same("replan")
end)

T.test("revision: a decision about it leaves the open change alone", function()
  local decision = { type = "decision", question = "Which runner?", options = { { label = "busted" }, { label = "plain" } } }
  local s, calls = start({ ask = { decision, ADD_TESTS } })
  local before = snapshot(s)
  s:send("add tests")
  H.idle()
  T.eq({ "decision", true }, { s.state, s.live ~= nil })
  s:decide(2)
  H.idle()
  T.eq(before, snapshot(s))
  T.eq({ "ask", "ask" }, { calls[#calls - 1].kind, calls[#calls].kind })
  T.ok(calls[#calls].prompt:find("A: plain", 1, true) and calls[#calls].prompt:find("Message: add tests", 1, true))
  T.eq({ "▶ Fix add", "Document add", "Update tests", "Final Review" }, titles(s.plan.steps))
end)

T.test("revision: only what is not started can be changed or removed, and only by name", function()
  local s = start({ ask = {
    update({ { title = "Add changelog", detail = "one line", before = "Document add" } }),
    update({ { title = "Document add", detail = "a docstring" } }, { remove = { "Document add" } }),
    update({}, { remove = { "Fix add", "Add changelog", "Final Review" } }),
    update({ { title = "Fix add", detail = "also for strings" } }),
    update({ { title = "Fix add", detail = "also for strings", more = true } }),
    update({ { title = "Fix add", detail = "and for nil", more = true } }),
  } })
  send_keeps(s, "a changelog, before the docs")
  T.eq({ "▶ Fix add", "Add changelog", "Document add", "Final Review" }, titles(s.plan.steps))
  send_keeps(s, "a docstring instead")
  T.eq("a docstring", s.plan.steps[3].detail)
  T.ok(H.log():find("Plan updated: changed Document add.", 1, true))
  send_keeps(s, "no changelog")
  T.eq({ "▶ Fix add", "Document add", "Final Review" }, titles(s.plan.steps))
  T.ok(H.log():find("Plan updated: removed Add changelog.\n  Not removed, because it is started: Fix add.", 1, true), H.log())
  send_keeps(s, "strings too")
  T.eq(3, #s.plan.steps)
  T.ok(H.log():find("Already started: Fix add.", 1, true), "the user is told that nothing came of it")
  send_keeps(s, "strings too, after this")
  send_keeps(s, "and nil")
  T.eq({ "▶ Fix add", "Document add", "Fix add (2)", "Final Review" }, titles(s.plan.steps))
  T.eq("also for strings\nand for nil", s.plan.steps[3].detail)
end)

T.test("revision: the merge itself", function()
  local function plan(list)
    local out = {}
    for i, name in ipairs(list) do
      local icon, title = name:match("^(✓) (.*)$")
      out[i] = { title = title or name, detail = "", status = icon and "done" or "pending", review = name:find("Final Review", 1, true) and true or nil }
    end
    return out
  end
  local function merge(list, names, at)
    local steps = vim.tbl_map(function(n)
      return { title = n }
    end, names)
    return titles((tasks.update(plan(list), { steps = steps }, at or 1, function() return false end)))
  end
  T.eq({ "A", "B", "Update tests", "Final Review" }, merge({ "A", "Update tests", "Final Review" }, { "B" }), "tests stay after the code")
  T.eq({ "✓ A", "Update tests", "B", "Final Review" }, merge({ "✓ A", "Update tests", "Final Review" }, { "B" }, 2), "unless they are what the session is on")
  T.eq({ "Update tests", "B", "Final Review" }, merge({ "Update tests", "B", "Final Review" }, { "Test the banner", "Write tests" }), "their place is kept")
  T.eq({ "✓ Move banner", "Final Review" }, merge({ "✓ Move banner", "Final Review" }, { "Move the banner", "Step 1: Move banner", "2. Final Review", "Plan" }, 2))
  T.eq({ "B" }, tasks.missing(plan({ "✓ A", "B", "C", "Final Review" }), { { title = "The C" } }))
end)

T.test("replan: another plan is only an offer, and keeping the one there is changes nothing", function()
  local s = start({ ask = { NEW_PLAN } })
  H.edit(s, 4, 4, { "  return b + a" })
  local plan, before = s.plan, snapshot(s)
  local function offer()
    s:send("start over, rename it instead")
    H.idle()
    T.eq({ "change_review", "confirm", "Replace plan" }, { s.state, H.next(s), s:action().label })
    T.ok(s.plan == plan and s.live, "nothing is replaced yet")
  end
  offer()
  T.ok(H.log():find("This needs another plan: You want to start over. Nothing is replaced until you confirm it.", 1, true))
  T.ok(H.status():find("replace the plan?", 1, true), H.status())
  sherpa.accept()
  vim.wait(20)
  local text = table.concat(H.dialog().lines, "\n")
  for _, part in ipairs({ "You want to start over", "Tasks that are not in it: Fix add, Document add.", 'The open change "Fix add" is dropped when you accept', "Your edits to the change are not accepted" }) do
    T.ok(text:find(part, 1, true), part .. " in " .. text)
  end
  keys("<CR>")
  T.eq(before, snapshot(s), "to keep it is the default")
  offer()
  sherpa.accept()
  vim.wait(20)
  keys("<Esc>")
  T.eq(before, snapshot(s))
  offer()
  sherpa.discard()
  T.eq(before, snapshot(s))
  T.ok(s.plan == plan)
end)

T.test("replan: once confirmed it is reviewed, and only accepting it drops the open change", function()
  local s = start({ ask = { NEW_PLAN }, step = { H.fix, H.doc, H.doc } })
  s:accept()
  H.idle()
  H.edit(s, 3, 3, { "-- My own comment." })
  local before, plan = snapshot(s), s.plan
  local function confirm()
    s:send("start over")
    H.idle()
    sherpa.accept()
    vim.wait(20)
    keys("j<CR>")
    T.eq({ "plan_review", nil }, { s.state, s.live })
    T.eq({ "✓ Fix add", "Rename add", "Final Review" }, titles(s.plan.steps), "what is done stays")
    T.ok(H.log():find("New plan proposed: Another route.\n  Accepting it drops the open change Document add.", 1, true), H.log())
  end
  confirm()
  s:discard()
  T.ok(s.plan == plan)
  T.eq({ before.state, before.next, before.buffer, before.proposal }, { s.state, s:action(), api.nvim_buf_get_lines(0, 0, -1, false), snapshot(s).proposal }, "everything is back, with the edits")
  confirm()
  s:accept()
  H.idle()
  T.eq({ true, "Rename add", 1 }, { s.plan.accepted, s.plan.steps[2].title, #s.accepted })
end)

T.test("replan: the command keeps the open change until the new plan is accepted", function()
  local plan2 = { type = "plan", summary = "New route.", steps = { { title = "Rename add" } } }
  local s = start({ replan = { { delay = 80, response = plan2 } } })
  local before, plan = snapshot(s), s.plan
  sherpa.replan("rename it")
  vim.wait(20)
  T.ok(table.concat(H.dialog().lines, "\n"):find('The open change "Fix add" stays until you accept the new plan', 1, true))
  keys("<Esc>")
  T.eq({ before, nil }, { snapshot(s), s.busy })
  sherpa.replan("rename it")
  vim.wait(20)
  keys("j<CR>")
  T.ok(s.live, "it is there while the agent plans")
  H.idle()
  T.eq({ "plan_review", nil, { "Rename add", "Final Review" } }, { s.state, s.live, titles(s.plan.steps) })
  s:discard()
  T.ok(s.plan == plan and s.live)
  T.eq({ "change_review", before.buffer }, { s.state, api.nvim_buf_get_lines(0, 0, -1, false) })
end)

T.test("revision: the agent is told to send only what is new", function()
  local s, calls = start({ ask = { ANSWER } })
  local function has(text)
    return calls[#calls].prompt:find(text, 1, true) ~= nil
  end
  s:send("hm?")
  H.idle()
  for _, text in ipairs({ '"type":"plan_update"', '"type":"replan"', '"steps" has only what is new', "Work that is only added is never a reason for this", 'titled "Update tests"' }) do
    T.ok(has(text), text)
  end
  T.eq(false, has('{"type":"plan",'), "a whole plan is not asked for")
end)
