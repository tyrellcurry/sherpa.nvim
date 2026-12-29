local util = require("sherpa.util")
local config = require("sherpa.config")
local keys = require("sherpa.keys")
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
- The user talks to you in a chat. You cannot accept, apply or save anything for them, and nothing you send does.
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
  plan_update = [[
{"type":"plan_update","summary":"one short sentence: why. The editor names the steps itself","steps":[{"title":"action label of 2 to 4 words","detail":"what is new, with the files, and why"}],"remove":[]}
- "steps" has only what is new. Do not send the other steps again: they all stay, and so do the finished ones, the current one and the change under review.
- To add to a step that is not started, send its title with only what is new in the detail. For more work on a step that is started or done, also set "more":true: it becomes a step of its own.
- Put all test work in one step titled "Update tests". The editor keeps "Final Review" last, so never list it.
- "before":"title of a later step" gives a new step its place, only when the user asked for one.
- "remove" has the titles of steps that are not started, only when the user asked to drop them. A title in both "remove" and "steps" is replaced.]],
  replan = [[
{"type":"replan","asked":<true only when the user asked to start over or for a new plan>,"reason":"one short sentence: why the plan does not hold any more","summary":"one short sentence","steps":[{"title":"...","detail":"..."}]}
"steps" is the whole plan for the work that is left.]],
  change = [[
One of:
{"type":"change","step":<plan step number>,"step_complete":<true only when accepting this change finishes everything in that step>,"title":"short title","explanation":"one or two short sentences: why, and what to look at","file":"path relative to the working directory","edits":[{"search":"exact existing text","replace":"new text"}]}
To create a new file use "create":true and "content":"full file text" instead of "edits".
{"type":"decision","question":"...","options":[{"label":"...","detail":"..."}],"recommended":1}
{"type":"done","summary":"one short sentence"} when no plan step needs another change, also when the code already does what is left. The editor then starts the Final Review.
Each "search" must be copied exactly from the current file, include enough surrounding lines to match exactly once, and edits are applied in order. Use whole lines.]],
  answer = [[
{"type":"answer","text":"the answer first, as short as it can be and still be complete, may use several lines"}]],
  clarify = [[
{"type":"clarify","text":"one short question"}]],
  decide = [[
{"type":"decide","answer":<the number of the option they chose, or their own answer as a string>}]],
  discard = [[
{"type":"discard","text":"one short sentence: what they want to drop"}]],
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
      "- %s%s (%s)%s",
      a.step and string.format("step %d: ", a.step) or "",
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
    local unsaved = vim.bo[buf].modified
    if s.live and s.live.buf == buf then
      unsaved = s.live.p.modified
    end
    if vim.api.nvim_buf_is_loaded(buf) and unsaved and vim.bo[buf].buftype == "" then
      local name = vim.api.nvim_buf_get_name(buf)
      if name ~= "" then
        local abs = util.realpath(name)
        if abs:sub(1, #s.root + 1) == s.root .. "/" then
          -- The buffer of the change under review holds text that is not accepted yet.
          local lines = s.live and s.live.buf == buf and s.live.base_lines or vim.api.nvim_buf_get_lines(buf, 0, -1, false)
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
    "Step %d, title: %s\nFile: %s%s\nExplanation: %s\nDiff against the file without it, which is what your edits have to match:\n%s",
    p.step,
    p.title,
    p.rel,
    p.user_edited and "\n(The user has edited this proposal by hand. Keep what they changed unless they ask for something else.)" or "",
    p.explanation,
    util.unified(p.base_lines, p.new_lines)
  )
end

--- "calc.lua lines 3 to 5"
function M.where(ctx)
  local where = ctx.file or "[unnamed buffer]"
  if ctx.start_line == ctx.end_line then
    where = where .. " line " .. ctx.start_line
  else
    where = string.format("%s lines %d to %d", where, ctx.start_line, ctx.end_line)
  end
  return where
end

local function context_text(ctx)
  if not ctx then
    return nil
  end
  local where = M.where(ctx)
  if ctx.proposed then
    where = where .. " (with the change under review in it)"
  end
  return where .. ":\n" .. table.concat(ctx.lines, "\n")
end

M.context_text = context_text

local DOING = {
  plan = "working on the plan",
  replan = "working on the new plan",
  step = "preparing the next change",
  revise = "revising the change",
  review = "reviewing the user's edit",
  final = "doing the final review",
}

local task_for

--- What a chat message can lead to depends on where the session is. `extra.types` says which
--- replies are possible, see Session:chat.
local function chat_task(s, extra)
  local can = extra.types
  local during = extra.interrupted
  local out, formats = {}, {}
  local function rule(text, format)
    out[#out + 1] = "- " .. text
    if format and not vim.tbl_contains(formats, format) then
      formats[#formats + 1] = format
    end
  end
  local accept = keys.label("accept")

  out[1] = "The user wrote a message in the chat. First decide what it is:"
  rule('A question, or anything that could be one: answer it with "answer" and propose nothing. If the answer is that '
    .. "something should change, say so and let the user ask for it.", FORMATS.answer)
  rule('A request that can be read in more than one way, with different work to do: ask with "clarify". Do not guess.', FORMATS.clarify)
  if during then
    rule("Anything that steers the work you were interrupted in: do that work now with the message in mind, and send its result. "
      .. "If it is only a question, answer it. The work then starts over by itself.")
  end
  if can.change and s.proposal then
    rule("A clear request for a different version of the change under review: send a replacement for the same step.", FORMATS.change)
  elseif can.change then
    rule("A clear request for how to do the next change: send that change.", FORMATS.change)
  end
  if can.replan then
    rule("A clear request that adds to the work, or changes or drops steps that are not started, such as tests or docs: "
      .. "send only that as an update of the accepted plan. Work goes on where it is. If the plan already has it, say so with \"answer\".", FORMATS.plan_update)
    rule("The user clearly asks to start over, or what they say makes the accepted scope itself wrong: propose another plan. "
      .. "The editor asks the user before it replaces anything. Work that is only added is never a reason for this.", FORMATS.replan)
  elseif s.state == "plan_review" then
    rule("A clear request for a different plan: send the whole plan again with that request in it.", FORMATS.plan)
  else
    rule("A clear request that changes what is to be done, or adds to it, beyond a single change: send a plan for the remaining work. "
      .. "Steps that are done stay done and are not listed again.", FORMATS.plan)
  end
  if can.decide then
    local d = s.pending_decision
    local lines = { "Decision that waits for the user: " .. d.question }
    for i, o in ipairs(d.options) do
      lines[#lines + 1] = string.format("  %d. %s%s", i, o.label, o.detail and (": " .. o.detail) or "")
    end
    rule('A clear answer to the decision below: send it with "decide".\n' .. table.concat(lines, "\n"), FORMATS.decide)
  end
  if can.discard then
    rule(string.format('A clear request to drop the %s: use "discard". The editor asks the user to confirm it.', can.discard), FORMATS.discard)
  end
  rule(string.format('They agree, or tell you to accept, apply or go on: you cannot do that. Use "answer" to say that %s does it.', accept))

  local task = table.concat(out, "\n") .. "\nMessage: " .. extra.question
  local ctx = context_text(extra.context)
  if ctx then
    task = task .. "\nIt refers to " .. ctx
  end
  if during then
    local work, format = task_for(s, during.kind, during.extra)
    task = task .. string.format("\n\nYou were %s when the message came. That work was:\n%s", DOING[during.kind] or "working", work)
    formats[#formats + 1] = "For the work you were interrupted in:\n" .. format
  end
  return task, "One of these, for what the message is:\n" .. table.concat(formats, "\n")
end

--- @return string task, string format
function task_for(s, kind, extra)
  local task, format
  if kind == "plan" then
    task = "Inspect the code as needed, then produce the plan for the goal."
    format = FORMATS.plan
    if extra.feedback then
      task = task .. "\nThe user asked you to revise the previous plan: " .. extra.feedback
    end
    if extra.context then
      task = task .. "\nThe goal refers to " .. context_text(extra.context)
    end
    if extra.types and extra.types.answer then
      task = task
        .. "\nIf the goal is only a question, answer it instead. If it can be read in more than one way that leads to "
        .. "different work, ask one short question instead."
      format = format .. "\nor, only for a goal that is a question or not clear:\n" .. FORMATS.answer .. "\n" .. FORMATS.clarify
    end
  elseif kind == "replan" then
    task = "The user wants to replan the remaining work. Steps marked done stay done. "
      .. "A change that was under review is not applied. "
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
    return chat_task(s, extra)
  elseif kind == "review" then
    task = "The user edited your proposal by hand and sent it back to you. Review their version. They keep final control, "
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
  return task, format
end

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
  local work = extra.interrupted and extra.interrupted.kind or kind
  if work == "final" then
    section(out, "Diff of every change applied in this session", applied_text(s))
  elseif work ~= "plan" and work ~= "replan" and work ~= "step" then
    section(out, "Proposal currently under review", proposal_text(s))
  end
  local task, format = task_for(s, kind, extra)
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

local function check_steps(obj)
  for _, step in ipairs(obj.steps) do
    if type(step) ~= "table" or not is_str(step.title) then
      return "plan step without a title"
    end
  end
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

-- The replies to each kind of request. A chat message has its own, see Session:chat.
M.replies = {
  plan = { plan = true, decision = true },
  replan = { plan = true, decision = true },
  step = { change = true, decision = true, done = true },
  revise = { change = true, decision = true },
  final = { final_review = true, decision = true },
  ask = { answer = true, clarify = true },
  review = { review = true },
}

--- Validate a parsed response for a request kind.
--- @param extra table|nil what the request was made with
--- @return string|nil err
function M.validate(kind, obj, extra)
  local t = obj.type
  if not (extra and extra.types or M.replies[kind])[t] then
    return string.format("unexpected response type %q for a %s request", tostring(t), kind)
  end
  if t == "plan" then
    if type(obj.steps) ~= "table" then
      return "plan has no steps"
    elseif #obj.steps == 0 and not is_str(obj.summary) then
      return "plan without steps does not say why"
    end
    return check_steps(obj)
  elseif t == "plan_update" then
    obj.steps = type(obj.steps) == "table" and obj.steps or {}
    obj.remove = type(obj.remove) == "table" and vim.tbl_filter(is_str, obj.remove) or {}
    return check_steps(obj)
  elseif t == "replan" then
    if type(obj.steps) ~= "table" or #obj.steps == 0 then
      return "replan without steps"
    elseif not is_str(obj.reason) then
      return "replan without a reason"
    end
    return check_steps(obj)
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
  elseif t == "answer" or t == "clarify" then
    if not is_str(obj.text) then
      return "empty " .. t
    end
  elseif t == "decide" then
    if type(obj.answer) ~= "number" and not is_str(obj.answer) then
      return "decide without an answer"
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
