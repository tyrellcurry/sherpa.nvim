local util = require("sherpa.util")
local config = require("sherpa.config")
local rollback = require("sherpa.rollback")
local tasks = require("sherpa.tasks")

local M = {}

local MAX_DIFF = 40000

local RULES = [[
You are Sherpa, an AI pair programmer embedded in the user's Neovim.

Hard rules:
- You are strictly read-only. You may read and search files in the working directory. Never create, modify or delete anything and never run commands that change state. The editor applies a change only after the user explicitly accepts it.
- Propose exactly one logical change at a time: one file, the smallest coherent edit that moves the current plan step forward.
- Before any meaningful engineering choice that the goal and the recorded decisions do not already settle (public API shape, data model, new dependency, algorithm with real trade-offs, behavior outside the stated goal), stop and return a decision request instead of choosing yourself. Do not ask about trivia.
- Your text is read in a narrow chat panel. Lead with the outcome in one or two short sentences. Do not narrate what you read or searched, and do not repeat a title. A change you propose is not applied yet, so never say that it is. Put code, names and paths in backticks.
- Respect every recorded decision and everything the user said earlier in the conversation.
- Reply with exactly one JSON object and nothing else: no prose before or after it and no code fences.
]]

local FORMATS = {
  plan = [[
Either a plan:
{"type":"plan","summary":"one short sentence","steps":[{"title":"action label of 2 to 4 words","detail":"everything this step covers, with the files, and why"}]}
or, when a meaningful choice must be settled first:
{"type":"decision","question":"...","options":[{"label":"short name","detail":"consequences"}],"recommended":1}
The steps are the full scope and the user sees all of them before anything is changed:
- One step per distinct area or outcome, named for what it does, such as "Move migration banner". Never split by file or by individual edit. A step may take several changes, so put the parts in its detail.
- If tests have to change, put all of that in one step titled "Update tests" and list the cases in its detail. Never use one step per test or assertion.
- List only work that is still to do. If the code already does what the goal asks, also in uncommitted edits, say so in the summary and do not invent a step for it. "steps" may be empty.
- Do not list planning, approval or a final review. The editor always adds "Final Review" as the last step.
Usually 1 to 3 steps are enough.]],
  change = [[
One of:
{"type":"change","step":<plan step number>,"step_complete":<true only when accepting this change finishes everything in that step>,"title":"short title","explanation":"one or two short sentences: why, and what to look at","file":"path relative to the working directory","edits":[{"search":"exact existing text","replace":"new text"}]}
To create a new file use "create":true and "content":"full file text" instead of "edits".
{"type":"decision","question":"...","options":[{"label":"...","detail":"..."}],"recommended":1}
{"type":"done","summary":"one short sentence"} when no plan step needs another change, also when the code already does what is left. The editor then starts the Final Review.
Each "search" must be copied exactly from the current file, include enough surrounding lines to match exactly once, and edits are applied in order. Use whole lines.]],
  answer = [[
{"type":"answer","text":"the answer first, as short as it can be and still be complete, may use several lines"}]],
  review = [[
{"type":"review","verdict":"approve" or "concerns","feedback":"concise, specific feedback on the user's edit: correctness, consistency with the plan and decisions, anything they should double check"}]],
  final = [[
Either the outcome of the review:
{"type":"final_review","verdict":"pass" or "issues","summary":"one or two short sentences: what now works, or what is wrong and where","unverified":["each check you could not do, in a few words"]}
or, when a meaningful choice must be settled first:
{"type":"decision","question":"...","options":[{"label":"...","detail":"..."}],"recommended":1}
Use "issues" for anything that is missing, broken or outside the goal. You cannot run tests or the app, so never say that they pass: list them in "unverified".]],
}

local function section(out, title, body)
  if body and body ~= "" then
    out[#out + 1] = "## " .. title
    out[#out + 1] = body
    out[#out + 1] = ""
  end
end

local function plan_text(s)
  if not s.plan then
    return nil
  end
  local lines = {}
  if s.plan.summary and s.plan.summary ~= "" then
    lines[#lines + 1] = s.plan.summary
  end
  for i, step in ipairs(s.plan.steps) do
    lines[#lines + 1] = string.format("%d. [%s] %s: %s", i, step.status, step.title, step.detail or "")
  end
  return table.concat(lines, "\n")
end

--- What the final review looks at: the real diffs, not the agent's memory of them.
local function applied_text(s)
  local diff = rollback.diff(s)
  if diff == "" then
    return "No change was applied in this session. Check the code as it is."
  end
  return util.truncate(diff, MAX_DIFF)
end

local function decisions_text(s)
  local lines = {}
  for i, d in ipairs(s.decisions) do
    lines[#lines + 1] = string.format("%d. Q: %s\n   A: %s", i, d.question, d.answer)
  end
  return table.concat(lines, "\n")
end

local function accepted_text(s)
  local lines = {}
  for _, a in ipairs(s.accepted) do
    lines[#lines + 1] = string.format(
      "- step %d: %s (%s)%s",
      a.step,
      a.title,
      a.rel,
      a.user_edited and " [user edited the proposal before accepting]" or ""
    )
  end
  return table.concat(lines, "\n")
end

local function transcript_text(s)
  local c = config.options.context
  local lines = {}
  local first = math.max(1, #s.transcript - c.max_transcript + 1)
  for i = first, #s.transcript do
    local e = s.transcript[i]
    lines[#lines + 1] = string.format("[%s] %s", e.role, util.truncate(e.text, c.max_entry_chars))
  end
  return table.concat(lines, "\n")
end

local function unsaved_text(s)
  local c = config.options.context
  local out = {}
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].modified and vim.bo[buf].buftype == "" then
      local name = vim.api.nvim_buf_get_name(buf)
      if name ~= "" then
        local abs = util.realpath(name)
        if abs:sub(1, #s.root + 1) == s.root .. "/" then
          local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
          if #lines <= c.max_unsaved_lines then
            out[#out + 1] = string.format(
              "### %s (editor buffer, differs from disk; this is the text edits must match)\n%s",
              util.rel(s.root, abs),
              table.concat(lines, "\n")
            )
          else
            out[#out + 1] = string.format("### %s has unsaved changes too large to include", util.rel(s.root, abs))
          end
        end
      end
    end
  end
  return table.concat(out, "\n\n")
end

local function proposal_text(s)
  local p = s.proposal
  if not p then
    return nil
  end
  return string.format(
    "Step %d, title: %s\nFile: %s%s\nExplanation: %s\nDiff against the current buffer:\n%s",
    p.step,
    p.title,
    p.rel,
    p.user_edited and "\n(The user has manually edited this proposal.)" or "",
    p.explanation,
    util.unified(p.base_lines, p.new_lines)
  )
end

local function context_text(ctx)
  if not ctx then
    return nil
  end
  local where = ctx.file or "[unnamed buffer]"
  if ctx.start_line == ctx.end_line then
    where = where .. " line " .. ctx.start_line
  else
    where = string.format("%s lines %d to %d", where, ctx.start_line, ctx.end_line)
  end
  return where .. ":\n" .. table.concat(ctx.lines, "\n")
end

M.context_text = context_text

--- Build the full stateless prompt for one agent turn.
function M.build(s, kind, extra)
  extra = extra or {}
  local out = { RULES, "Working directory: " .. s.root, "" }
  section(out, "Goal", s.goal)
  section(out, "Plan", plan_text(s))
  section(out, "Decisions made by the user", decisions_text(s))
  section(out, "Changes already accepted and applied", accepted_text(s))
  section(out, "Conversation so far", transcript_text(s))
  section(out, "Unsaved editor buffers", unsaved_text(s))
  if kind == "final" then
    section(out, "Diff of every change applied in this session", applied_text(s))
  elseif kind ~= "plan" and kind ~= "replan" and kind ~= "step" then
    section(out, "Proposal currently under review", proposal_text(s))
  end

  local task, format
  if kind == "plan" then
    task = "Inspect the code as needed, then produce the plan for the goal."
    if extra.feedback then
      task = task .. "\nThe user asked you to revise the previous plan: " .. extra.feedback
    end
    format = FORMATS.plan
  elseif kind == "replan" then
    task = "The user wants to replan the remaining work. Steps marked done stay done. "
      .. "Produce a new plan for the remaining work only."
    if extra.reason and extra.reason ~= "" then
      task = task .. "\nReason given: " .. extra.reason
    end
    format = FORMATS.plan
  elseif kind == "step" then
    if s.findings and not tasks.open_step(s.plan) then
      task = "The final review found problems. Propose the next single change that fixes them, as part of the "
        .. "last plan step. Set step_complete to true when it fixes all of them.\nFindings: "
        .. s.findings
        .. "\n"
    else
      task = "Propose the next single change for the first plan step that is not done. "
        .. "A step may take several changes, one per proposal. "
    end
    task = task .. "Read the current file contents first; they may have changed."
    if extra.error then
      task = task
        .. "\nYour previous proposal was rejected by the editor before the user saw it: "
        .. extra.error
        .. "\nRe-read the file and send a corrected proposal."
    end
    format = FORMATS.change
  elseif kind == "revise" then
    task = "The user asked for a revision of the proposal under review. Send a replacement for the same step.\n"
      .. "Requested revision: "
      .. extra.feedback
    format = FORMATS.change .. '\nDo not use "done" in this turn.'
  elseif kind == "ask" then
    format = FORMATS.answer
    if extra.revises then
      local plan = extra.revises == "plan"
      task = string.format(
        "The user wrote a message about the %s under review. First decide what it is:\n"
          .. "- A question, or anything that could be one: answer it and propose nothing. If the answer is that the %s "
          .. "should change, say so and let the user ask for it.\n"
          .. "- A clear request for something different: send %s.\nMessage: %s",
        plan and "plan" or "change",
        plan and "plan" or "change",
        plan and "the whole plan again with that request in it" or "a replacement for the change, for the same step",
        extra.question
      )
      format = "To answer:" .. format .. "\n\nTo do what was requested:\n"
        .. (plan and FORMATS.plan or FORMATS.change .. '\nDo not use "done" in this turn.')
    else
      task = "Answer the user's question. Do not propose changes in this turn.\nQuestion: " .. extra.question
    end
    local c = context_text(extra.context)
    if c then
      task = task .. "\nIt refers to " .. c
    end
  elseif kind == "review" then
    task = "The user manually edited your proposal. Review their version. They keep final control, "
      .. "so give feedback only.\nTheir edit relative to your version:\n"
      .. util.unified(extra.before, extra.after)
    format = FORMATS.review
  elseif kind == "final" then
    task = "Do the Final Review of the whole scope. Read every changed file as it is now, and the code and tests "
      .. "that use it. Check it against the goal, every plan step and every decision: is anything missing, broken, "
      .. "inconsistent or out of scope? Propose nothing in this turn."
    format = FORMATS.final
  else
    error("unknown request kind: " .. tostring(kind))
  end
  section(out, "Your task now", task)
  section(out, "Response format", format)
  return table.concat(out, "\n")
end

--- Extract the JSON object from agent output.
--- @return table|nil obj, string|nil err
function M.parse(text)
  if type(text) ~= "string" or vim.trim(text) == "" then
    return nil, "agent returned no output"
  end
  local body = vim.trim(text)
  local opts = { luanil = { object = true, array = true } }
  local ok, obj = pcall(vim.json.decode, body, opts)
  if not ok or type(obj) ~= "table" then
    local first, last = body:find("{", 1, true), nil
    for i = #body, 1, -1 do
      if body:sub(i, i) == "}" then
        last = i
        break
      end
    end
    if first and last and last > first then
      ok, obj = pcall(vim.json.decode, body:sub(first, last), opts)
    end
  end
  if not ok or type(obj) ~= "table" then
    return nil, "agent output was not a JSON object: " .. util.truncate(body, 200)
  end
  return obj
end

local function is_str(v)
  return type(v) == "string" and v ~= ""
end

local function check_decision(obj)
  if not is_str(obj.question) then
    return "decision without a question"
  end
  if type(obj.options) ~= "table" or #obj.options < 2 then
    return "decision needs at least two options"
  end
  for i, o in ipairs(obj.options) do
    if type(o) == "string" then
      obj.options[i] = { label = o }
    elseif type(o) ~= "table" or not is_str(o.label) then
      return "decision option without a label"
    end
  end
  if type(obj.recommended) ~= "number" or not obj.options[obj.recommended] then
    obj.recommended = nil
  end
end

local allowed = {
  plan = { plan = true, decision = true },
  replan = { plan = true, decision = true },
  step = { change = true, decision = true, done = true },
  revise = { change = true, decision = true },
  final = { final_review = true, decision = true },
  ask = { answer = true },
  review = { review = true },
}

--- Validate a parsed response for a request kind.
--- @param extra table|nil what the request was made with
--- @return string|nil err
function M.validate(kind, obj, extra)
  local t = obj.type
  local revises = kind == "ask" and extra and extra.revises
  if not allowed[kind][t] and not (revises and (t == revises or t == "decision")) then
    return string.format("unexpected response type %q for a %s request", tostring(t), kind)
  end
  if t == "plan" then
    if type(obj.steps) ~= "table" then
      return "plan has no steps"
    elseif #obj.steps == 0 and not is_str(obj.summary) then
      return "plan without steps does not say why"
    end
    for _, step in ipairs(obj.steps) do
      if type(step) ~= "table" or not is_str(step.title) then
        return "plan step without a title"
      end
    end
  elseif t == "decision" then
    return check_decision(obj)
  elseif t == "change" then
    if not is_str(obj.file) then
      return "change without a file"
    end
    if not is_str(obj.title) then
      obj.title = "Change " .. obj.file
    end
    if obj.create then
      if type(obj.content) ~= "string" then
        return "file creation without content"
      end
    else
      if type(obj.edits) ~= "table" or #obj.edits == 0 then
        return "change without edits"
      end
      for _, e in ipairs(obj.edits) do
        if type(e) ~= "table" or not is_str(e.search) or type(e.replace) ~= "string" then
          return "edit needs a non-empty search and a replace string"
        end
      end
    end
  elseif t == "answer" then
    if not is_str(obj.text) then
      return "empty answer"
    end
  elseif t == "review" then
    if not is_str(obj.feedback) then
      return "empty review"
    end
  elseif t == "final_review" then
    if obj.verdict ~= "pass" and obj.verdict ~= "issues" then
      return "final review without a verdict"
    elseif not is_str(obj.summary) then
      return "final review without a summary"
    end
    local list = type(obj.unverified) == "table" and obj.unverified or { obj.unverified }
    obj.unverified = vim.tbl_filter(is_str, list)
  end
end

return M
