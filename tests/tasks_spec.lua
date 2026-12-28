local H = require("helpers")
local sherpa = require("sherpa")
local panel = require("sherpa.panel")
local protocol = require("sherpa.protocol")
local tasks = require("sherpa.tasks")

local function titles(steps)
  return vim.tbl_map(function(st)
    return (st.status == "done" and "✓ " or "") .. st.title
  end, steps)
end

local function build(names, finished)
  return tasks.build(vim.tbl_map(function(n)
    return { title = n, detail = "about " .. n }
  end, names), finished)
end

T.test("plan: tests are one task and the Final Review is always the last one", function()
  T.eq(
    { "Move migration banner", "Update tests", "Final Review" },
    titles(build({ "Move migration banner", "Assert banner order on Cache health", "Assert banner sits below the heading on Overview" }))
  )
  T.eq({ "Add parser", "Add printer", "Update tests", "Final Review" }, titles(build({ "Add parser", "Add parser tests", "Add printer", "Write tests for the printer" })))
  T.eq({ "Move banner", "Final Review" }, titles(build({ "Final review", "Plan", "Move banner", "`Move banner`", "Final Review of everything" })))
  T.eq({ "Final Review" }, titles(build({})))
  T.eq({ "Speed up the tests", "Test-runner upgrade", "Contest page", "Final Review" }, titles(build({ "Speed up the tests", "Test-runner upgrade", "Contest page" })), "work on something else keeps its name")
  local merged = build({ "Assert order", "Update tests" })[1]
  T.eq("Assert order: about Assert order\nabout Update tests", merged.detail, "the agent still knows every case")

  local finished = { { title = "Move banner", status = "done" }, { title = "Update tests", status = "done" } }
  T.eq({ "✓ Move banner", "Hide banner", "Update tests", "Final Review" }, titles(build({ "Hide banner", "Cover the tests" }, finished)), "a replan opens the test task again")
end)

T.test("plan: every plan, revision and replan ends with one Final Review", function()
  H.fixture()
  local sloppy = vim.deepcopy(H.plan)
  sloppy.steps = { { title = "Final Review" }, { title = "Fix add" }, { title = "Assert add" }, { title = "Assert sub" }, { title = "final review." } }
  local want = { "Fix add", "Update tests", "Final Review" }
  local calls = H.script({ plan = { sloppy, sloppy }, replan = { sloppy }, step = { H.fix, H.doc } })
  sherpa.start("fix calc")
  local s = H.idle()
  T.eq(want, titles(s.plan.steps))
  T.eq(
    { "", " Planned Tasks", " ○ 0. Plan, waiting for your approval", " ○ 1. Fix add", " ○ 2. Update tests", " ○ 3. Final Review" },
    vim.list_slice(panel.plan_lines(), 1, 6),
    "the full scope, before anything is changed"
  )
  s:revise("shorter")
  H.idle()
  T.eq(want, titles(s.plan.steps))
  s:accept()
  H.idle()
  s:accept()
  H.idle()
  s:replan("again")
  H.idle()
  T.eq(want, titles(s.plan.steps), "fixing add again opens it again")
  T.ok(calls[3].prompt:find("3. [pending] Final Review", 1, true), "the agent sees the same tasks")
end)

T.test("plan: the prompt asks for grouped tasks", function()
  H.fixture()
  local calls = H.script({ plan = { H.plan } })
  sherpa.start("fix calc")
  H.idle()
  for _, text in ipairs({ "Never split by file", '"Update tests"', "do not invent a step", 'adds "Final Review"', "2 to 4 words" }) do
    T.ok(calls[1].prompt:find(text, 1, true), text)
  end
end)

T.test("tasks: one task takes several changes, each with its own approval", function()
  H.fixture()
  local plan = { type = "plan", summary = "Fix it.", steps = { { title = "Repair add" } } }
  local first, second = vim.deepcopy(H.fix), vim.deepcopy(H.doc)
  first.step_complete, second.step = false, 1
  local s, calls = H.to_change({ plan = { plan }, step = { first, second } })
  s:accept()
  T.eq({ 1, 2 }, { panel.current_step(s) }, "still on the task")
  H.idle()
  T.eq({ "change_review", "Document add", "active" }, { s.state, s.proposal.title, s.plan.steps[1].status })
  T.ok(calls[3].prompt:find("A step may take several changes", 1, true))
  T.eq("function M.add(a, b)", H.read("calc.lua")[3], "the second change waits for its own accept")
  T.eq(1, select(2, H.log():gsub("Step 1/2  Repair add", "")), "one header")
  s:accept()
  T.eq({ "final", "done", "active" }, { s.busy.kind, s.plan.steps[1].status, s.plan.steps[2].status })
  T.eq("─ Status  ● doing the final review (0s)", H.title(panel.plan_win))
  T.eq("working", s.state, "not done before the review is")
  H.idle()
  T.eq("done", s.state)
end)

T.test("final review: it gets the real diffs and says what it could not check", function()
  H.fixture()
  local s, calls = H.to_change({ plan = { H.plan }, step = { H.fix, H.doc } })
  s:accept()
  H.idle()
  s:accept()
  H.idle()
  local last = calls[#calls]
  T.eq("final", last.kind)
  for _, text in ipairs({ "### calc.lua: Fix add", "-  return a - b\n+  return a + b", "+-- Adds two numbers.", "whole scope", "You cannot run tests" }) do
    T.ok(last.prompt:find(text, 1, true), text)
  end
  T.ok(H.log():find("Agent\n  Final Review passed: add works.\n  Not verified: tests were not run.\n  2 changes applied in 1 file.", 1, true), H.log())
  T.ok(table.concat(panel.plan_lines(), "\n"):find("✓ 3. Final Review", 1, true))
  T.eq(#calls, 4, "one turn, nothing after it")

  -- An agent that claims to have checked everything does not get away with it.
  H.fixture()
  s:stop()
  s = H.to_change({ plan = { H.plan }, step = { { type = "done" } }, final = { { type = "final_review", verdict = "pass", summary = "Fine.", unverified = {} } } })
  T.eq("done", s.state)
  T.ok(H.log():find("Not verified: tests and behavior at runtime.\n  No changes were applied.", 1, true))
end)

T.test("final review: issues are not done, they are fixed and reviewed again", function()
  H.fixture()
  local one = { type = "plan", summary = "Fix it.", steps = { { title = "Fix add" } } }
  local issues = { type = "final_review", verdict = "issues", summary = "add has no comment", unverified = "the tests" }
  local s, calls = H.to_change({ plan = { one }, step = { H.fix, H.doc }, final = { issues, { error = "overloaded" }, H.pass } })
  s:accept()
  H.idle()
  T.eq({ "held", "active" }, { s.state, s.plan.steps[2].status })
  T.ok(H.log():find("Final Review found issues, not fixed yet: add has no comment\n  Not verified: the tests.", 1, true), H.log())
  T.ok(H.title(panel.plan_win):find("paused: the final review found issues", 1, true))
  T.ok(table.concat(panel.plan_lines(), "\n"):find("fix the issues", 1, true))
  vim.wait(50)
  T.eq(3, #calls, "nothing is fixed without the user")

  s:next()
  H.idle()
  T.ok(calls[4].prompt:find("Findings: add has no comment", 1, true))
  T.eq({ "change_review", 2 }, { s.state, s.proposal.step }, "the fix belongs to the Final Review")
  s:discard()
  s:next()
  H.idle()
  T.ok(calls[5].prompt:find("Findings: add has no comment", 1, true), "a discard keeps the findings")
  s:accept()
  T.eq({ "final", "active" }, { s.busy.kind, s.plan.steps[2].status }, "a fix does not complete the review")
  H.idle()
  T.eq("held", s.state, "neither does a review that failed")
  s:next()
  H.idle()
  T.eq({ "done", "final" }, { s.state, calls[#calls].kind })
end)

T.test("final review: work that is already there gets no invented change", function()
  H.fixture()
  local before = H.read("calc.lua")
  local calls = H.script({ plan = { { type = "plan", summary = "`M.add` already does this.", steps = {} } } })
  sherpa.start("fix calc")
  local s = H.idle()
  T.eq({ "plan_review", { "Final Review" } }, { s.state, titles(s.plan.steps) })
  s:accept()
  H.idle()
  T.eq({ "done", "final", 2 }, { s.state, calls[2].kind, #calls })
  T.eq(before, H.read("calc.lua"))
  T.ok(H.log():find("Plan accepted. Starting step 1 of 1: Final Review.", 1, true))
end)

T.test("final review: replies are checked", function()
  T.ok(protocol.validate("final", { type = "done" }), "it cannot be skipped")
  T.ok(protocol.validate("final", { type = "final_review", summary = "x" }), "no verdict")
  T.ok(protocol.validate("final", { type = "final_review", verdict = "pass" }), "no summary")
  T.ok(protocol.validate("step", { type = "final_review", verdict = "pass", summary = "x" }), "not in a step")
  T.ok(protocol.validate("plan", { type = "plan", steps = {} }), "no steps and no reason")
  local obj = { type = "final_review", verdict = "pass", summary = "x", unverified = { "a", 1, "" } }
  T.eq(nil, protocol.validate("final", obj))
  T.eq({ "a" }, obj.unverified)
end)
