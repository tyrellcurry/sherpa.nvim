local H = require("helpers")
local sherpa = require("sherpa")
local panel = require("sherpa.panel")
local api = vim.api

T.test("flow: plan, one change at a time, explicit accept, progress, done", function()
  local dir = H.fixture()
  vim.cmd.edit("calc.lua")
  local win = api.nvim_get_current_win()
  local before = H.read(dir .. "/calc.lua")
  local calls = H.script({ plan = { H.plan }, step = { H.fix, H.doc, { type = "done", summary = "finished" } } })

  sherpa.start("fix calc")
  local s = H.idle()
  T.eq("plan_review", s.state)
  T.ok(panel.is_open(), "panel opens")
  T.eq(win, api.nvim_get_current_win(), "panel does not take focus")
  T.eq(1, #calls, "no step is generated before the plan is accepted")
  T.ok(table.concat(panel.plan_lines(), "\n"):find("○ 1. Fix add", 1, true))

  s:accept()
  H.idle()
  T.eq("change_review", s.state)
  T.eq("Fix add", s.proposal.title)
  T.eq(before, H.read(dir .. "/calc.lua"), "disk untouched before accept")
  T.eq("  return a + b", api.nvim_buf_get_lines(s.proposal.bufnr, 3, 4, false)[1], "the change is in the real buffer")
  T.ok(H.marks(s.proposal.bufnr) >= 2, "with a diff")
  T.ok(table.concat(panel.plan_lines(), "\n"):find("▶ 1. Fix add", 1, true))

  -- No background speculation: nothing else is requested while the user reviews.
  vim.wait(150)
  T.eq(2, #calls)

  local buf = s.proposal.bufnr
  s:accept()
  T.eq("  return a + b", H.read(dir .. "/calc.lua")[4], "accept applies and writes")
  T.eq({ 0, false }, { H.marks(buf), vim.bo[buf].modified }, "nothing is marked any more")
  H.idle()
  T.eq("Document add", s.proposal.title)
  T.ok(table.concat(panel.plan_lines(), "\n"):find("✓ 1. Fix add", 1, true))
  T.eq("function M.add(a, b)", H.read(dir .. "/calc.lua")[3], "second change not applied yet")

  s:accept()
  H.idle()
  T.eq("done", s.state)
  T.eq("-- Adds two numbers.", H.read(dir .. "/calc.lua")[3])
  T.ok(table.concat(panel.plan_lines(), "\n"):find("Planned Tasks  all done", 1, true))
  T.eq(4, #calls)
end)

T.test("flow: decision pause, answer preserved in shared context", function()
  H.fixture()
  local decision = {
    type = "decision",
    question = "Integer or float math?",
    options = { { label = "Integer", detail = "truncate" }, { label = "Float" } },
    recommended = 2,
  }
  local calls = H.script({
    plan = { decision, H.plan },
    step = { H.fix },
  })
  sherpa.start("fix calc")
  local s = H.idle()
  T.eq("decision", s.state)
  T.eq(nil, s.plan, "no plan before the decision is made")
  vim.wait(100)
  T.eq(1, #calls, "paused: nothing runs until the user decides")
  T.eq(false, s:accept(), "accept does not bypass a decision")

  s:decide(1)
  H.idle()
  T.eq("plan_review", s.state)
  T.eq("Integer (truncate)", s.decisions[1].answer)
  T.ok(calls[2].prompt:find("Q: Integer or float math?", 1, true), "decision is sent with the next turn")
  T.ok(calls[2].prompt:find("A: Integer (truncate)", 1, true))

  s:accept()
  H.idle()
  T.ok(calls[3].prompt:find("A: Integer (truncate)", 1, true), "decision persists across turns")
  T.ok(H.log():find("Decision: Integer (truncate)", 1, true), "the activity log records the decision")
end)

T.test("flow: decision before a change, custom free text answer", function()
  H.fixture()
  local decision = { type = "decision", question = "Name?", options = { "sum", "add" } }
  local calls = H.script({ plan = { H.plan }, step = { decision, H.fix } })
  local s = H.to_change({ plan = { H.plan }, step = { decision, H.fix } })
  T.eq("decision", s.state)
  T.eq(nil, s.proposal)
  s:decide("keep add but alias sum")
  H.idle()
  T.eq("change_review", s.state)
  T.eq("keep add but alias sum", s.decisions[1].answer)
  local _ = calls
end)

T.test("ask: multi-turn with line and selection context, proposal stays", function()
  H.fixture()
  vim.cmd.edit("calc.lua")
  local s, calls = H.to_change({
    plan = { H.plan },
    step = { H.fix },
    ask = { { type = "answer", text = "Because it subtracts." }, { type = "answer", text = "Yes, both." } },
  })
  api.nvim_win_set_cursor(0, { 4, 0 })
  sherpa.ask("why is this wrong?")
  H.idle()
  local p1 = calls[#calls]
  T.eq("ask", p1.kind)
  T.ok(p1.prompt:find("calc.lua line 4 (with the change under review in it):\n  return a + b", 1, true), "line context is sent")
  T.ok(p1.prompt:find("Proposal currently under review", 1, true), "the proposal is part of the context")
  T.eq("change_review", s.state)
  T.ok(s.proposal, "asking keeps the proposal")
  T.ok(H.log():find("Agent\n  Because it subtracts.", 1, true))

  vim.cmd("3,5Sherpa ask does the fix cover all of this?")
  H.idle()
  local p2 = calls[#calls]
  T.ok(p2.prompt:find("calc.lua lines 3 to 5 (with the change under review in it):\nfunction M.add(a, b)\n  return a + b\nend", 1, true), "selection is sent")
  T.ok(p2.prompt:find("On the proposal 'Fix add': why is this wrong?", 1, true), "earlier question is in the conversation")
  T.ok(p2.prompt:find("Because it subtracts.", 1, true), "earlier answer is in the conversation")

  s:accept()
  H.idle()
  T.ok(calls[#calls].prompt:find("Yes, both.", 1, true), "conversation survives into later turns")
end)

T.test("revise: feedback produces a replacement proposal", function()
  local dir = H.fixture()
  local revised = vim.deepcopy(H.fix)
  revised.edits = { { search = "  return a - b\n", replace = "  return (a + b)\n" } }
  local s, calls = H.to_change({ plan = { H.plan }, step = { H.fix }, revise = { revised } })
  s:revise("wrap in parens")
  T.eq(false, s:accept(), "cannot accept while the revision is running")
  H.idle()
  T.eq("revise", calls[#calls].kind)
  T.ok(calls[#calls].prompt:find("Requested revision: wrap in parens", 1, true))
  T.eq("  return (a + b)", s.proposal.new_lines[4])
  T.eq("  return a - b", H.read(dir .. "/calc.lua")[4], "still nothing applied")
  s:accept()
  T.eq("  return (a + b)", H.read(dir .. "/calc.lua")[4])
end)

T.test("revise: plan can be revised before it is accepted", function()
  H.fixture()
  local plan2 = { type = "plan", summary = "Only fix.", steps = { { title = "Fix add" } } }
  local calls = H.script({ plan = { H.plan, plan2 } })
  sherpa.start("fix calc")
  local s = H.idle()
  s:revise("skip the docs")
  H.idle()
  T.eq("plan_review", s.state)
  T.eq(2, #s.plan.steps, "the fix and the final review")
  T.ok(calls[2].prompt:find("skip the docs", 1, true))
end)

T.test("discard and replan: nothing applied, done steps kept", function()
  local dir = H.fixture()
  local plan2 = { type = "plan", summary = "New route.", steps = { { title = "Rename add" } } }
  local s, calls = H.to_change({ plan = { H.plan }, step = { H.fix, H.doc }, replan = { plan2 } })
  s:accept()
  H.idle()
  T.eq("Document add", s.proposal.title)
  local buf = s.proposal.bufnr

  s:discard()
  T.eq("held", s.state)
  T.eq(nil, s.proposal)
  T.eq({ 0, false }, { H.marks(buf), vim.bo[buf].modified })
  T.eq("function M.add(a, b)", H.read(dir .. "/calc.lua")[3])
  vim.wait(100)
  T.eq(3, #calls, "discard does not trigger the agent")

  s:replan("docs are not needed, rename instead")
  H.idle()
  T.eq("plan_review", s.state)
  T.eq({ "Fix add", "Rename add", "Final Review" }, vim.tbl_map(function(st)
    return st.title
  end, s.plan.steps))
  T.eq({ "done", "pending", "pending" }, vim.tbl_map(function(st)
    return st.status
  end, s.plan.steps))
  local p = calls[#calls].prompt
  T.ok(p:find("docs are not needed, rename instead", 1, true))
  T.ok(p:find("Discarded the proposal 'Document add'", 1, true), "discard is part of the shared context")
  T.ok(p:find("step 1: Fix add (calc.lua)", 1, true), "accepted work is part of the shared context")
end)

T.test("discard then continue regenerates the same step", function()
  H.fixture()
  local s, calls = H.to_change({ plan = { H.plan }, step = { H.fix } })
  s:discard()
  s:next()
  H.idle()
  T.eq("change_review", s.state)
  T.eq("step", calls[#calls].kind)
end)

T.test("new file: only in the buffer, created on accept", function()
  local dir = H.fixture()
  local create = {
    type = "change",
    step = 1,
    title = "Add util",
    file = "lib/util.lua",
    create = true,
    content = "return {}\n",
  }
  local s = H.to_change({ plan = { H.plan }, step = { create, { type = "done" } } })
  T.eq("change_review", s.state)
  T.eq(nil, vim.uv.fs_stat(dir .. "/lib/util.lua"), "not created before accept")
  T.eq(nil, vim.uv.fs_stat(dir .. "/lib"))
  vim.cmd("silent! write")
  T.eq(nil, vim.uv.fs_stat(dir .. "/lib"), "and not by a write either")
  s:accept()
  T.eq({ "return {}" }, H.read(dir .. "/lib/util.lua"))
end)
