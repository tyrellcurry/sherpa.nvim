--- One pairing session: shared context plus the pause/continue state machine.
---
--- state is where the session rests while it waits for the user:
---   working, plan_review, change_review, decision, held, done, stopped
--- busy is set while an agent turn is running. At most one turn runs at a time and
--- a turn only starts from an explicit user action. The exceptions are read-only: the
--- single automatic retry of a proposal the editor rejected before showing it, and the
--- Final Review when the agent says that no further change is needed.
local activity = require("sherpa.activity")
local config = require("sherpa.config")
local protocol = require("sherpa.protocol")
local provider = require("sherpa.provider")
local proposal = require("sherpa.proposal")
local diff = require("sherpa.diff")
local dialogue = require("sherpa.dialogue")
local edit = require("sherpa.edit")
local rollback = require("sherpa.rollback")
local tasks = require("sherpa.tasks")
local panel = require("sherpa.panel")
local nav = require("sherpa.nav")
local util = require("sherpa.util")

local S = {}
S.__index = S

local AUGROUP = "SherpaProposal"

function S.new(goal)
  local self = setmetatable({}, S)
  self.root = util.realpath(vim.fn.getcwd())
  self.goal = goal
  self.state = "working"
  self.plan = nil
  self.decisions = {}
  self.accepted = {}
  -- Per file record of what accepting changed, for :Sherpa exit nuke.
  self.changes = {}
  self.change_order = {}
  self.transcript = {}
  self.proposal = nil
  self.pending_decision = nil
  self.findings = nil -- what the Final Review wants fixed
  self.notice = nil -- guidance shown above Status until the next action
  self.busy = nil
  self.resume = nil
  self.req_id = 0
  self.follow = config.options.follow
  return self
end

-- Logging and context ------------------------------------------------------

--- Once the session is closed nothing it still has in flight may touch the UI, which
--- can already belong to the next session.
function S:log(kind, text, meta)
  if not self.closed then
    panel.log(kind, text, meta)
  end
end

--- One entry in Comms for a decision or a command of the user. What they typed is logged as
--- it is instead, and what was refused or only moves the view is not logged at all.
function S:did(text)
  self:log("user", text)
end

function S:say(role, text)
  table.insert(self.transcript, { role = role, text = text })
end

function S:refresh()
  if not self.closed then
    panel.render(self)
  end
end

--- The session ended: draw its last state, then take every Sherpa window down.
function S:close()
  self:refresh()
  self.closed = true
  panel.shutdown()
end

function S:warn(msg)
  self:log("warn", msg)
  util.notify("Agent: " .. msg, vim.log.levels.WARN)
  return false
end

function S:set_state(state)
  self.state = state
  self.notice = nil
  self:refresh()
end

function S:idle_guard(action)
  if self.state == "stopped" then
    return self:warn("this session was stopped")
  end
  if self.busy then
    return self:warn("the agent is busy (" .. self.busy.kind .. "); cancel it first to " .. action)
  end
  return true
end

-- Agent turns ----------------------------------------------------------------

local RESUMABLE = { plan = true, replan = true, step = true, final = true }

local function flat(text)
  return (vim.trim(text or ""):gsub("%s+", " "))
end

--- `text`, or nothing when the agent already said it in this turn.
local function fresh(b, text)
  return b.said[flat(text)] and "" or vim.trim(text or "")
end

local function plural(n, what)
  return string.format("%d %s%s", n, what, n == 1 and "" or "s")
end

--- Ask for the next change, or for the Final Review once every task has its changes.
function S:advance()
  if tasks.open_step(self.plan) or self.findings then
    return self:request("step")
  end
  return self:request("final")
end

function S:request(kind, extra)
  if self.state == "stopped" then
    return self:warn("this session was stopped")
  end
  if self.busy then
    return self:warn("the agent is busy")
  end
  extra = extra or {}
  self.req_id = self.req_id + 1
  local id = self.req_id
  local prompt = protocol.build(self, kind, extra)
  self.last_prompt = prompt
  self.busy = {
    kind = kind,
    id = id,
    started = vim.uv.now(),
    activity = activity.new(kind),
    origin = nav.snapshot(),
    prev_state = self.state,
    proposal = self.proposal,
    lines = self.proposal and self.proposal.new_lines,
    said = {},
  }
  self.notice = nil
  if RESUMABLE[kind] then
    self.resume = { kind = kind, extra = extra }
    self.state = "working"
  end
  if kind == "final" and self.plan then
    self.plan.steps[#self.plan.steps].status = "active"
  end
  self:refresh()

  local req = { kind = kind, prompt = prompt, cwd = self.root, session = self, extra = extra }
  local callbacks = {
    on_message = function(text)
      local b = self.busy
      if b and b.id == id and not b.said[flat(text)] and not dialogue.is_routine(text) then
        b.said[flat(text)] = true
        self:say("agent", text)
        self:log("agent", text)
      end
    end,
    -- Only for the loading bar, which reads it. It is never logged or sent to the agent.
    on_activity = function(what)
      if self.busy and self.busy.id == id then
        activity.push(self.busy.activity, what)
      end
    end,
    on_done = function(err, text)
      if not self.busy or self.busy.id ~= id then
        return -- cancelled or superseded: late output is ignored
      end
      local b = self.busy
      self.busy = nil
      if not self.closed then
        panel.stop_timer()
      end
      if err then
        self:on_failure(kind, err)
      else
        local obj, perr = protocol.parse(text)
        perr = perr or protocol.validate(kind, obj, extra)
        if perr then
          self:on_failure(kind, perr)
        else
          self:on_response(kind, obj, extra, b)
        end
      end
      self:refresh()
    end,
  }
  local ok, handle = pcall(provider.run, req, callbacks)
  if ok then
    self.busy.handle = handle
  else
    callbacks.on_done("the agent could not be started: " .. tostring(handle))
  end
  return true
end

function S:on_failure(kind, err)
  self:log("error", "Agent turn failed (" .. kind .. "): " .. err)
  if RESUMABLE[kind] then
    self.state = "held"
  end
  util.notify("Agent: " .. err, vim.log.levels.ERROR)
end

function S:on_response(kind, obj, extra, b)
  local t = obj.type
  if kind == "ask" and t ~= "answer" then
    -- It was a request and not a question: go on as for a revision.
    if extra.revises == "change" then
      local p = self.proposal
      if self.editing or not p or p ~= b.proposal or p.new_lines ~= b.lines then
        self:log("agent", "You edited the change while I revised it, so your version stays. Ask again to revise that one.")
        return
      end
    end
    kind, extra = extra.revises == "plan" and "plan" or "revise", { feedback = extra.question }
  end
  if t == "decision" then
    if kind == "revise" then
      self:drop_proposal()
    end
    self.pending_decision = obj
    self.resume = { kind = RESUMABLE[kind] and kind or "step", extra = RESUMABLE[kind] and extra or {} }
    self.state = "decision"
    local lines = { "I need a decision before going on: " .. obj.question }
    for i, o in ipairs(obj.options) do
      lines[#lines + 1] = string.format("%d. %s%s", i, o.label, o.detail and (": " .. o.detail) or "")
    end
    self:log("agent", table.concat(lines, "\n"))
    vim.notify("Agent needs a decision (:Sherpa decide)", vim.log.levels.INFO)
  elseif t == "plan" then
    self:set_plan(obj, kind == "replan", b)
  elseif t == "change" then
    self:set_change(kind, obj, extra, b)
  elseif t == "done" then
    for _, st in ipairs(self.plan and self.plan.steps or {}) do
      st.status = st.review and st.status or "done"
    end
    self.findings = nil
    local why = fresh(b, type(obj.summary) == "string" and obj.summary or "")
    self:log("agent", "No further change needed" .. (why ~= "" and (": " .. why) or "."))
    self:request("final")
  elseif t == "final_review" then
    self:finish_review(obj, b)
  elseif t == "answer" then
    if fresh(b, obj.text) ~= "" then
      self:say("agent", obj.text)
      self:log("agent", obj.text)
    end
  elseif t == "review" then
    local text = string.format("Review of your edit (%s), not applied yet: %s", obj.verdict or "feedback", obj.feedback)
    self:say("agent", text)
    self:log("agent", text)
  end
end

--- The outcome of the Final Review. Only a review that passes ends the work.
function S:finish_review(obj, b)
  local passed = obj.verdict == "pass"
  local summary = fresh(b, obj.summary)
  local text = passed and "Final Review passed" or "Final Review found issues, not fixed yet"
  text = text .. (summary ~= "" and (": " .. summary) or ".")
  -- Nothing the agent runs with can execute tests, so there is always something to say.
  local open = #obj.unverified > 0 and table.concat(obj.unverified, "; ") or "tests and behavior at runtime"
  text = text .. "\nNot verified: " .. open:gsub("[%s.]+$", "") .. "."
  if passed then
    local changes, files = rollback.counts(self)
    text = text .. "\n" .. (changes == 0 and "No changes were applied." or string.format("%s applied in %s.", plural(changes, "change"), plural(files, "file")))
    self.plan.steps[#self.plan.steps].status = "done"
    self.state = "done"
    self.resume, self.findings = nil, nil
  else
    self.findings = obj.summary
    self.state = "held"
    self.resume = { kind = "step", extra = {} }
  end
  self:say("agent", text)
  self:log("agent", text)
end

function S:set_plan(obj, keep_done, b)
  local finished = vim.tbl_filter(function(st)
    return st.status == "done"
  end, keep_done and self.plan and self.plan.steps or {})
  local steps = tasks.build(obj.steps, finished)
  self.plan = { summary = type(obj.summary) == "string" and obj.summary or "", steps = steps, accepted = false }
  self.state = "plan_review"
  self.resume = nil
  self.findings = nil
  self.shown_step = nil
  local summary = fresh(b, self.plan.summary)
  self:log("agent", "Plan proposed" .. (summary ~= "" and (": " .. summary) or "."))
end

function S:set_change(kind, obj, extra, b)
  local p, err = proposal.build(self, obj)
  if not p then
    local retry = kind == "step" and not extra.error
    local next = retry and "\nAsking once for a corrected one." or (self.proposal and "\nThe previous proposal is kept." or "")
    self:log("warn", "The editor rejected a proposal before showing it: " .. err .. next)
    if retry then
      self:request("step", { error = err })
    else
      self.state = self.proposal and "change_review" or "held"
    end
    return
  end
  self:drop_proposal()
  self.proposal = p
  self.resume = nil
  if self.plan and self.plan.steps[p.step] then
    self.plan.steps[p.step].status = "active"
  end
  self.state = "change_review"
  self:watch_proposal()
  diff.render(p)
  local line = proposal.first_line(p)
  -- One header per task, also when the task takes several changes.
  local task = self.plan and self.plan.steps[p.step]
  if task and self.shown_step ~= p.step then
    self.shown_step = p.step
    self:log("step", string.format("Step %d/%d  %s", p.step, #self.plan.steps, task.title))
  end
  local why = fresh(b, p.explanation)
  local text = string.format("%s, not applied yet: %s (`%s:%d`)", kind == "revise" and "Revised proposal" or "Proposed", p.title, p.rel, line)
  self:log("agent", text .. (why ~= "" and why ~= p.title and ("\n" .. why) or ""), { file = p.file, line = line })
  if not nav.follow(self.follow, b.origin, p.bufnr, line) then
    util.notify(string.format("Agent: change ready in %s:%d (:Sherpa goto)", p.rel, line), vim.log.levels.INFO)
  end
end

-- Proposal lifecycle ---------------------------------------------------------

function S:watch_proposal()
  local group = vim.api.nvim_create_augroup(AUGROUP, { clear = true })
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "TextChangedP" }, {
    group = group,
    buffer = self.proposal.bufnr,
    callback = function()
      self:check_stale()
    end,
  })
end

--- Hide the preview while the buffer differs from what the proposal was built on.
function S:check_stale()
  local p = self.proposal
  if not p or self.editing then
    return -- in edit mode the buffer holds the proposal on purpose
  end
  local stale = proposal.is_stale(p)
  if stale and not p.stale then
    p.stale = true
    diff.clear(p)
    self:log("warn", p.rel .. " changed, so the proposal is stale and cannot be applied. Undo your edit to restore it, or use :Sherpa next to regenerate it.")
  elseif not stale and p.stale then
    p.stale = false
    diff.render(p)
    self:log("agent", "The proposal fits `" .. p.rel .. "` again and the preview is back. It is not applied yet.")
  end
  self:refresh()
end

function S:drop_proposal()
  pcall(vim.api.nvim_del_augroup_by_name, AUGROUP)
  if self.editing then
    edit.leave(self) -- puts the original buffer text back
  end
  local p = self.proposal
  if p then
    diff.clear(p)
    -- A buffer created only to preview a new file is left empty and unmodified.
    if self.plan and self.plan.steps[p.step] and self.plan.steps[p.step].status == "active" then
      self.plan.steps[p.step].status = "pending"
    end
  end
  self.proposal = nil
end

-- User actions ---------------------------------------------------------------

function S:start()
  panel.reset()
  nav.reset()
  panel.open()
  self:log("user", "Goal: " .. self.goal)
  self:log("agent", dialogue.acknowledge(self.goal))
  self:request("plan")
end

function S:accept()
  if not self:idle_guard("accept") then
    return false
  end
  if self.state == "plan_review" then
    self.plan.accepted = true
    self:say("user", "Accepted the plan.")
    local at, total = panel.current_step(self)
    self:did("Accepted the plan.")
    self:log("agent", string.format("Starting step %d of %d: %s.", at, total, self.plan.steps[at].title))
    return self:advance()
  elseif self.state ~= "change_review" then
    return self:warn("there is nothing to accept right now")
  end

  local p = self.proposal
  if self.editing then
    return self:warn("you are editing this proposal; finish editing first (:Sherpa edit), then accept")
  end
  self:check_stale()
  if p.stale then
    return self:warn("the proposal is stale; undo your edits in " .. p.rel .. " or use :Sherpa next to regenerate it")
  end
  local rec = rollback.before(self, p)
  local ok, note, written = proposal.apply(p)
  if not ok then
    return self:warn("not applied: " .. note)
  end
  self:did("Accepted the change.")
  rollback.after(self, p, rec, written)
  table.insert(self.accepted, { step = p.step, title = p.title, rel = p.rel, user_edited = p.user_edited })
  local steps = self.plan and self.plan.steps or {}
  for i = 1, p.step - 1 do
    steps[i].status = "done"
  end
  if steps[p.step] then
    -- Only the review itself completes the Final Review, not a fix it asked for.
    steps[p.step].status = p.step_complete and not steps[p.step].review and "done" or "active"
    if steps[p.step].review and p.step_complete then
      self.findings = nil
    end
  end
  self.proposal = nil
  pcall(vim.api.nvim_del_augroup_by_name, AUGROUP)
  diff.clear(p)
  local how = written and "Applied and saved" or "Applied to the buffer, not saved"
  self:log("agent", string.format("%s: %s (`%s`)", how, p.title, p.rel) .. (note and ("\n" .. note) or ""))
  return self:advance()
end

--- What a message to the agent can ask to have changed: "plan", "change" or nothing.
function S:revisable()
  if self.busy or self.editing then
    return nil
  end
  return self.state == "plan_review" and "plan" or self.state == "change_review" and "change" or nil
end

--- Send a message about what is on the screen. A question gets an answer. While a plan or a
--- change is under review it can also ask for a different one, which is then the reply.
function S:ask(question, context)
  if not self:idle_guard("ask") then
    return false
  end
  local revises = self:revisable()
  local on = revises == "plan" and "On the proposed plan: "
    or revises == "change" and string.format("On the proposal '%s': ", self.proposal.title)
    or "Question: "
  local shown = question
  if context then
    shown = shown .. "\n[about " .. protocol.context_text(context):gsub(":\n.*", "") .. "]"
  end
  self:say("user", on .. question .. (context and ("\nAbout " .. protocol.context_text(context)) or ""))
  self:log("user", shown)
  return self:request("ask", { question = question, context = context, revises = revises })
end

function S:revise(feedback)
  if not self:idle_guard("revise") then
    return false
  end
  if self.state == "plan_review" then
    self:say("user", "Requested a plan revision: " .. feedback)
    self:log("user", "Revise the plan: " .. feedback)
    return self:request("plan", { feedback = feedback })
  elseif self.state == "change_review" then
    if self.editing then
      return self:warn("you are editing this proposal; finish editing first (:Sherpa edit)")
    end
    self:say("user", string.format("Requested a revision of '%s': %s", self.proposal.title, feedback))
    self:log("user", "Revise: " .. feedback)
    return self:request("revise", { feedback = feedback })
  end
  return self:warn("there is nothing to revise right now")
end

--- Toggle edit mode. Entering puts the proposal into the real buffer, in the window
--- and at the position the user is already at. Leaving restores the buffer and
--- hands the edited text to the agent for a review. Applying still takes an accept.
function S:edit()
  if self.editing then
    return self:finish_edit({ review = true })
  end
  if self.state ~= "change_review" or not self.proposal then
    return self:warn("there is no proposal to edit")
  end
  if self.busy and self.busy.kind ~= "ask" and self.busy.kind ~= "review" then
    return self:warn("the agent is busy (" .. self.busy.kind .. "); cancel it first to edit")
  end
  local p = self.proposal
  self:check_stale()
  if p.stale then
    return self:warn("the proposal is stale; undo your edits in " .. p.rel .. " or use :Sherpa next to regenerate it")
  end
  diff.clear(p)
  local ok, err = edit.enter(self)
  if not ok then
    diff.render(p)
    return self:warn("cannot edit: " .. err)
  end
  self:did("Started editing the change.")
  self:refresh()
  return true
end

--- Leave edit mode. opts.review asks the agent to review the edited text.
function S:finish_edit(opts)
  local p = self.proposal
  local lines = edit.leave(self)
  if not p or not lines then
    self:refresh()
    return false
  end
  if opts.review and (util.lines_equal(lines, p.base_lines) or util.lines_equal(lines, p.new_lines)) then
    self:did("Finished editing.")
  end
  if util.lines_equal(lines, p.base_lines) then
    diff.render(p)
    self:log("agent", "Your version is the same as the current file, so the proposal stays as it was. It is not applied yet.")
    self:refresh()
    return true
  end
  return self:submit_edit(lines, opts.review)
end

--- Make `lines` the proposed text and, unless review is false, have it reviewed.
function S:submit_edit(lines, review)
  local p = self.proposal
  if not p then
    return false
  end
  if util.lines_equal(lines, p.new_lines) then
    diff.render(p)
    self:log("agent", "No changes to the proposal. It is not applied yet.")
    self:refresh()
    return true
  end
  local before = p.new_lines
  p.new_lines = lines
  p.user_edited = true
  if not p.stale then
    diff.render(p)
  end
  self:say("user", "Manually edited the proposal '" .. p.title .. "'.")
  self:did("Edited the change by hand.")
  if review == false then
    self:refresh()
    return true
  end
  if self.busy and self.busy.kind == "review" then
    self:cancel(true)
  end
  if self.busy then
    self:log("agent", "Your edit is in the proposal, but I was busy and did not review it.")
    self:refresh()
    return true
  end
  return self:request("review", { before = before, after = lines })
end

function S:discard()
  if not self:idle_guard("discard") then
    return false
  end
  if self.state == "change_review" then
    local p = self.proposal
    self:say("user", "Discarded the proposal '" .. p.title .. "'.")
    self:did("Discarded the change.")
    self:drop_proposal()
    self.resume = { kind = "step", extra = {} }
    self:log("agent", "Discarded, not applied: " .. p.title)
  elseif self.state == "plan_review" then
    self:say("user", "Discarded the proposed plan.")
    self:did("Discarded the plan.")
    self.plan = nil
    self.resume = { kind = "plan", extra = {} }
    self:log("agent", "Plan discarded. Nothing was applied.")
  else
    return self:warn("there is nothing to discard right now")
  end
  self:set_state("held")
  return true
end

function S:replan(reason)
  if not self:idle_guard("replan") then
    return false
  end
  if self.state == "done" then
    return self:warn("the session is done")
  end
  self:drop_proposal()
  self.pending_decision = nil
  self:say("user", "Asked to replan" .. (reason and reason ~= "" and (": " .. reason) or "."))
  self:did(reason and reason ~= "" and ("Replan: " .. reason) or "Asked for a new plan.")
  return self:request(self.plan and "replan" or "plan", { reason = reason, feedback = reason })
end

--- Continue from a pause.
function S:next()
  if not self:idle_guard("continue") then
    return false
  end
  if self.state == "change_review" and self.proposal and self.proposal.stale then
    self:say("user", "The proposal went stale because the file changed; asked for a fresh one.")
    self:did("Asked for a fresh change.")
    self:drop_proposal()
    return self:request("step")
  end
  if self.state ~= "held" then
    return self:warn("nothing to continue; the session is waiting for: " .. self.state)
  end
  self:did(self.findings and "Asked for a fix." or "Continued.")
  local r = self.resume or { kind = self.plan and "step" or "plan", extra = {} }
  return self:request(r.kind, r.extra)
end

--- Answer the pending decision with an option index or free text.
function S:decide(answer)
  if not self:idle_guard("decide") then
    return false
  end
  local d = self.pending_decision
  if self.state ~= "decision" or not d then
    return self:warn("there is no pending decision")
  end
  local text
  if type(answer) == "number" then
    local o = d.options[answer]
    if not o then
      return self:warn("no such option: " .. answer)
    end
    text = o.label .. (o.detail and o.detail ~= "" and (" (" .. o.detail .. ")") or "")
  else
    text = tostring(answer)
  end
  table.insert(self.decisions, { question = d.question, answer = text })
  self.pending_decision = nil
  self:log("user", "Decision: " .. text)
  local r = self.resume or { kind = "step", extra = {} }
  return self:request(r.kind, r.extra)
end

--- Stop the running agent turn. Late output from it is ignored.
function S:cancel(quiet)
  local b = self.busy
  if not b then
    if not quiet then
      self:warn("the agent is not running")
    end
    return false
  end
  self.busy = nil
  self.req_id = self.req_id + 1
  if b.handle then
    pcall(b.handle.cancel)
  end
  if RESUMABLE[b.kind] then
    self.state = "held"
  end
  if not quiet then
    self:did("Cancelled the agent.")
    self:log("agent", "Cancelled while " .. panel.busy_text(b.kind) .. ". Nothing new was applied.")
  end
  self:refresh()
  return true
end

function S:stop()
  self:did("Stopped the session.")
  self:cancel(true)
  self:drop_proposal()
  self.pending_decision = nil
  self.state = "stopped"
  self:log("agent", "Session stopped. Accepted changes stay as they are.")
  self:close()
end

--- End the session. "keep" leaves every accepted change in place and saves it.
--- "nuke" also takes the accepted changes back out, or refuses and changes nothing.
--- The UI goes away with the session, so what the user has to know is notified too.
--- @return boolean ended
function S:exit(mode)
  if self.state == "stopped" then
    return self:warn("this session was stopped")
  end
  self:did(mode == "nuke" and "Chose Nuke." or "Chose Save & Exit.")
  if mode == "nuke" then
    -- Hand edits go back into the proposal first, so a refusal loses nothing.
    if self.editing then
      self:finish_edit({ review = false })
    end
    local actions, conflicts = rollback.preflight(self)
    if #conflicts > 0 then
      self:log("error", "Nuke refused. Nothing was changed and the session is still running.\n" .. table.concat(conflicts, "\n"))
      self.notice = "Nuke refused: resolve by hand, or exit"
      util.notify("Agent: nuke refused, nothing was changed.\n" .. table.concat(conflicts, "\n"), vim.log.levels.ERROR)
      self:refresh()
      return false
    end
    self:cancel(true)
    self:drop_proposal()
    local steps, files = rollback.counts(self)
    local problems = rollback.apply(actions)
    self.changes, self.change_order = {}, {}
    self.pending_decision = nil
    self.state = "stopped"
    if #problems > 0 then
      self:log("error", "Some files could not be restored:\n" .. table.concat(problems, "\n"))
      vim.notify("Agent: some files could not be restored:\n" .. table.concat(problems, "\n"), vim.log.levels.ERROR)
    end
    local summary = string.format("Session nuked: %d accepted change(s) in %d file(s) were taken back out.", steps, files)
    self:log("agent", summary)
    self:close()
    vim.notify(string.format("Agent: nuked, %d accepted change(s) in %d file(s) taken back out", steps, files), vim.log.levels.INFO)
    return true
  end

  self:cancel(true)
  self:drop_proposal()
  local saved, left = rollback.save(self)
  self.pending_decision = nil
  self.state = "stopped"
  if #left > 0 then
    -- Not cut: the sidebar is about to close.
    local msg = "Not written, because these buffers also hold unsaved edits of yours: " .. table.concat(left, ", ")
    self:log("warn", msg)
    vim.notify("Agent: " .. msg, vim.log.levels.WARN)
  end
  local steps = rollback.counts(self)
  local summary = string.format("Session ended. %d accepted change(s) were kept.", steps)
  self:log("agent", summary .. (#saved > 0 and ("\nSaved: " .. table.concat(saved, ", ")) or ""))
  self:close()
  vim.notify("Agent: " .. summary, vim.log.levels.INFO)
  return true
end

return S
