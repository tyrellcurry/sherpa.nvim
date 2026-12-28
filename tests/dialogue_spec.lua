local H = require("helpers")
local sherpa = require("sherpa")
local dialogue = require("sherpa.dialogue")

T.test("dialogue: a goal is acknowledged with a short phrase of its own", function()
  local plain = "Got it. Working on a plan."
  for goal, phrase in pairs({
    ["Move the migration banner"] = "for the migration banner move",
    ["move the migration banner to the top of the dashboard, above the nav"] = "for the migration banner move",
    ["Please fix the bug in calc.lua so that M.add returns the sum."] = "for the bug fix",
    ["Can you rename our config module?"] = "for the config module rename",
    ["Remove unused code"] = "for the unused code removal",
    ["I'd like to add a dark mode toggle to settings"] = "for the dark mode toggle",
    ["Add unit tests for the parser"] = "for the unit tests",
    ["Add support for dark mode"] = "to support dark mode",
    ["Fix the failing tests"] = "to fix the failing tests",
    ["Clean up our old migrations"] = "to clean up the old migrations",
    ["Hide tool chatter from the log"] = "to hide tool chatter",
    ["Update calc.lua\n\nKeep the public API."] = "for the calc.lua update",
  }) do
    T.eq("Got it. Working on a plan " .. phrase .. ".", dialogue.acknowledge(goal), goal)
  end
  for _, goal in ipairs({
    "teach Sherpa to add",
    "Don't move the banner",
    "Why is the banner late?",
    "Fix it",
    "Fix everything",
    "Refactor",
    "Migrate to TypeScript",
    "Move the old, ugly banner",
    "Fix login and logout",
    "Add numbers correctly",
    "Fix https://example.com/issues/1",
    "Update the very long name of one thing nobody can remember",
    "Add " .. string.rep("x", 400),
    "Verschiebe das Banner",
    "%s %d",
    "",
  }) do
    T.eq(plain, dialogue.acknowledge(goal), goal)
  end
end)

T.test("dialogue: only pure narration is routine", function()
  for _, text in ipairs({
    "I'll look at the code first.",
    "I’ll read lua/sherpa/panel.lua:",
    "Let me check the tests.",
    "Now let me quickly search for callers of M.add.",
    "Great, I'm going to inspect calc.lua next. Then I will check the docs.",
    "Reading calc.lua",
    "Drafting the plan...",
    " \n ",
  }) do
    T.eq(true, dialogue.is_routine(text), text)
  end
  for _, text in ipairs({
    "Read `M.add` in calc.lua:4 closely: it subtracts.",
    "Read, Grep and Glob are the only tools I have.",
    "calc.lua:4 subtracts. Let me check the callers.",
    "I'll look at calc.lua, but the public API must not change.",
    "I'll keep the old name and deprecate it.",
    "I will rename M.add to M.sum.",
    "Reading calc.lua failed with EACCES.",
    "Should I check the callers too?",
    "Let me know which one you prefer.",
    "I could not find the banner.",
    "```lua\nreturn a + b\n```",
  }) do
    T.eq(false, dialogue.is_routine(text), text)
  end
end)

local function count(text)
  return select(2, H.log():gsub(vim.pesc(text), ""))
end

T.test("dialogue: one acknowledgement per goal, at once, and only for the user", function()
  H.fixture()
  local goal = "Move the migration banner to the top of the dashboard.\nKeep the copy as it is, 100%."
  local calls = H.script({
    plan = { { error = "overloaded" }, H.plan },
    replan = { H.plan },
    step = { H.fix },
    ask = { { type = "answer", text = "sure" } },
  })
  sherpa.start(goal)
  local ack = "Got it. Working on a plan for the migration banner move."
  T.eq({
    "You",
    "  Goal: Move the migration banner to the top of the dashboard.",
    "  Keep the copy as it is, 100%.",
    "",
    "Agent",
    "  " .. ack,
  }, require("sherpa.panel").log_lines(), "it is there before the agent has said anything")
  local s = H.session()
  T.eq("plan", s.busy.kind)
  T.ok(H.title(require("sherpa.panel").plan_win):find("● planning (0s)", 1, true), "the status stays live")
  T.eq(1, #calls, "it takes no extra agent call")

  H.idle()
  T.ok(H.log():find("overloaded", 1, true), "errors are shown")
  s:next()
  H.idle()
  s:revise("shorter")
  H.idle()
  s:replan("other order")
  H.idle()
  s:ask("sure?")
  H.idle()
  s:accept()
  H.idle()
  T.eq(6, #calls)
  T.eq(1, count("Got it."), "a retry, a revision and a replan do not repeat it")
  for _, call in ipairs(calls) do
    T.ok(call.prompt:find(goal, 1, true), "the agent gets the whole goal")
    T.eq(nil, call.prompt:find("Got it.", 1, true), "and not the acknowledgement")
  end
end)

T.test("dialogue: messages stay, and later turns know them", function()
  H.fixture()
  local calls = H.script({
    plan = { { messages = { "Let me read calc.lua.", "calc.lua:4 subtracts." }, response = H.plan } },
    step = { { type = "decision", question = "Integer or float?", options = { { label = "Integer" }, { label = "Float" } } }, H.fix },
  })
  sherpa.start("fix calc")
  local s = H.idle()
  s:accept()
  H.idle()
  s:decide(1)
  H.idle()
  T.eq(0, count("Let me read"))
  for _, text in ipairs({
    "calc.lua:4 subtracts.",
    "Plan proposed: Fix add and document it.",
    "I need a decision before going on: Integer or float?",
    "Decision: Integer",
    "Proposed change for step 1: Fix add",
    "calc.lua:4 is waiting for your review.",
  }) do
    T.eq(1, count(text), text)
  end
  T.ok(calls[2].prompt:find("[agent] calc.lua:4 subtracts.", 1, true))
end)

-- Backtick markup ------------------------------------------------------------------

local panel = require("sherpa.panel")

--- The log as { text, block }, and the highlighted code spans as text.
local function drawn()
  local lines, blocks, spans = panel.log_lines(), {}, {}
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(panel.log_buf, panel.ns, 0, -1, { details = true })) do
    if m[4].line_hl_group == "SherpaCodeBlock" then
      blocks[#blocks + 1] = lines[m[2] + 1]
    elseif m[4].hl_group == "SherpaCode" then
      T.eq(m[2], m[4].end_row)
      spans[#spans + 1] = lines[m[2] + 1]:sub(m[3] + 1, m[4].end_col)
    end
  end
  return lines, blocks, spans
end

local function draw(kind, text)
  panel.reset()
  panel.log(kind, text)
  return drawn()
end

T.test("markup: inline code is highlighted without its delimiters", function()
  for text, want in pairs({
    ["Use `M.add` in `lua/calc.lua:4`, not `M.sum`."] = { "Use M.add in lua/calc.lua:4, not M.sum.", { "M.add", "lua/calc.lua:4", "M.sum" } },
    ["`a``b`"] = { "a``b", { "a``b" } },
    ["`a` `b`"] = { "a b", { "a", "b" } },
    ["Größe: `größe` → `名前`, ok ✓ `x`"] = { "Größe: größe → 名前, ok ✓ x", { "größe", "名前", "x" } },
    ["``a ` b`` and `` ` ``"] = { "a ` b and `", { "a ` b", "`" } },
    ["an unmatched ` here"] = { "an unmatched ` here", {} },
    ["`one` and an unmatched ` here"] = { "one and an unmatched ` here", { "one" } },
    ["escaped \\`not code\\` and `code`"] = { "escaped \\`not code\\` and code", { "code" } },
    ["`C:\\` ends in a backslash"] = { "C:\\ ends in a backslash", { "C:\\" } },
    ["```inline``` run"] = { "inline run", { "inline" } },
    ["no code, 100% %s"] = { "no code, 100% %s", {} },
  }) do
    local lines, blocks, spans = draw("agent", text)
    T.eq({ "Agent", "  " .. want[1] }, lines, text)
    T.eq(want[2], spans, text)
    T.eq({}, blocks)
  end
  local lines, _, spans = draw("agent", "an open ` on one line\nis not closed ` by the next")
  T.eq({ "Agent", "  an open ` on one line", "  is not closed ` by the next" }, lines)
  T.eq({}, spans)
end)

T.test("markup: fenced code keeps its text and indentation", function()
  local lines, blocks, spans = draw("agent", table.concat({
    "Change `M.add`:",
    "```lua",
    "function M.add(a, b)",
    "    return a + b -- `sum` größe",
    "",
    "\tend",
    "```",
    "Then run it.",
  }, "\n"))
  T.eq({
    "Agent",
    "  Change M.add:",
    "  function M.add(a, b)",
    "      return a + b -- `sum` größe",
    "",
    "  \tend",
    "  Then run it.",
  }, lines)
  T.eq({ unpack(lines, 3, 6) }, blocks, "every line of it is a block, the empty one too")
  T.eq({ "M.add" }, spans, "backticks in it are literal")

  lines, blocks = draw("agent", "1. Do:\n   ```\n   if x:\n     y\n   ```\n````\n```\nnested\n```\n````")
  T.eq({ "Agent", "  1. Do:", "  if x:", "    y", "  ```", "  nested", "  ```" }, lines)
  T.eq(5, #blocks)

  lines, blocks, spans = draw("agent", "Open:\n```lua\nlocal x = `y`")
  T.eq({ "Agent", "  Open:", "  ```lua", "  local x = y" }, lines, "a fence that is never closed stays readable")
  T.eq({ {}, { "y" } }, { blocks, spans })
end)

T.test("markup: what the user typed and errors are shown as they are", function()
  for _, kind in ipairs({ "user", "warn", "error" }) do
    local lines, blocks, spans = draw(kind, "`a`\n```\nb\n```")
    T.eq("`a`", vim.trim((lines[kind == "user" and 2 or 1]:gsub("^[!x] ", ""))), kind)
    T.eq({ {}, {} }, { blocks, spans }, kind)
  end
end)

T.test("markup: a long path wraps as code, and the agent gets the raw text", function()
  H.fixture()
  vim.o.columns = 80 -- the headless screen is never drawn wider than this
  vim.cmd("silent tabnew | silent tabonly")
  local path = "lua/a/very/long/path/that/does/not/fit/in/the/sidebar/at/all/banner.lua:12"
  local raw = "It is in `" .. path .. "`.\n```lua\n  return `x`\n```"
  local calls = H.script({ plan = { H.plan }, ask = { { type = "answer", text = raw } } })
  sherpa.start("fix calc")
  local s = H.idle()
  s:ask("where?")
  H.idle()
  s:ask("sure?")
  H.idle()
  T.ok(calls[3].prompt:find("[agent] " .. raw, 1, true), "later turns see the backticks")
  local row
  for i, l in ipairs(panel.log_lines()) do
    row = row or (l == "  It is in " .. path .. "." and i or nil)
  end
  T.ok(row, "one buffer line, so the window can wrap it at any width")
  -- On screen every cell of the path has the look of code, on all the rows it takes.
  vim.api.nvim_win_call(panel.log_win, function()
    vim.fn.winrestview({ topline = row, lnum = row })
  end)
  vim.cmd("redraw!")
  local function attr(col)
    local pos = vim.fn.screenpos(panel.log_win, row, col)
    return vim.fn.screenattr(pos.row, pos.col), pos.row
  end
  local from = #"  It is in " + 1
  local code, first = attr(from)
  T.ok(code ~= attr(from - 2), "code does not look like the text around it")
  local last
  for col = from, from + #path - 1 do
    local a, r = attr(col)
    T.eq(code, a, "column " .. col)
    last = r
  end
  T.ok(last > first, "the path wraps")
end)
