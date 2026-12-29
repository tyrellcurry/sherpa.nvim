--- One pairing session: shared context plus the pause/continue state machine.
---
--- state is where the session rests while it waits for the user:
---   new (no goal yet), working, plan_review, change_review, decision, held, done, stopped
--- busy is set while an agent turn is running. At most one turn runs at a time and
--- a turn only starts from an explicit user action. The exceptions are read-only: the
--- single automatic retry of a proposal the editor rejected before showing it, the Final
--- Review when the agent says that no further change is needed, and work that a question of
--- the user interrupted, which starts over after the answer.
---
--- A proposal is in the buffer of its file while it is under review, see live.lua. `live` is
--- set as long as it is. Whatever a chat message leads to is only proposed.
local activity = require("sherpa.activity")
local config = require("sherpa.config")
local protocol = require("sherpa.protocol")
local provider = require("sherpa.provider")
local proposal = require("sherpa.proposal")
local dialogue = require("sherpa.dialogue")
local live = require("sherpa.live")
local merge = require("sherpa.merge")
local rollback = require("sherpa.rollback")
local tasks = require("sherpa.tasks")
local chat = require("sherpa.chat")
local keys = require("sherpa.keys")
local panel = require("sherpa.panel")
local settings = require("sherpa.settings")
local nav = require("sherpa.nav")
local util = require("sherpa.util")

local S = {}
S.__index = S

local GREETING = "What are we working on today? Let's make a plan."

function S.new()
  local self = setmetatable({}, S)
  self.root = util.realpath(vim.fn.getcwd())
  self.goal = nil
  self.agent = settings.resolve()
  self.state = "new"
  self.plan = nil
  self.decisions = {}
  self.accepted = {}
  -- Per file record of what accepting changed, for :Sherpa exit nuke.
  self.changes = {}
  self.change_order = {}
  self.transcript = {}
  self.proposal = nil
  self.live = nil -- the buffer that has the proposal in it
  self.confirm = nil -- what the agent understood that the user wants to drop: "plan" or "change"
  self.before_plan = nil -- what a plan from the chat would replace, until it is accepted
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

--- One entry in Chat for a decision or a command of the user. What they typed is logged as
--- it is instead, and what was refused or only moves the view is not logged at all.
function S:did(text)
  self:log("user", text)
end

function S:say(role, text)
  table.insert(self.transcript, { role = role, text = text })
end

function S:refresh()
  if not self.closed then
    keys.working(self.busy ~= nil)
    panel.render(self)
    chat.refresh()
    live.refresh(self)
  end
end

--- The session ended: draw its last state, then take every Sherpa window down.
function S:close()
  self:refresh()
  self.closed = true
  keys.session(false)
  panel.shutdown()
  chat.reset()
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

--- The line of a message that says what it is about.
local function about(context)
  return context and ("\n[about " .. protocol.where(context) .. "]") or ""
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
  live.sync(self)
  self.confirm = nil
  self.req_id = self.req_id + 1
  local id = self.req_id
  local prompt = protocol.build(self, kind, extra)
  self.last_prompt = prompt
  self.busy = {
    kind = kind,
    extra = extra,
    id = id,
    agent = self.agent, -- the one that runs, also when another one is chosen meanwhile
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
      local obj, perr
      if not err then
        obj, perr = protocol.parse(text)
        err = perr or protocol.validate(kind, obj, extra)
      end
      self:when_free(id, not err and obj, function(b)
        self.busy = nil
        if not self.closed then
          panel.stop_timer()
        end
        if err then
          self:on_failure(kind, err)
        else
          self:on_response(kind, obj, extra, b)
        end
        self:refresh()
      end)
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

--- Take in a reply. A change waits while the user types in the file that it is for: its text
--- must not change under them. The turn goes on until then, so it can still be cancelled.
function S:when_free(id, obj, fn)
  local b = self.busy
  if not b or b.id ~= id then
    return
  elseif not obj or obj.type ~= "change" or not live.typing_in(self.root, obj.file) then
    return fn(b)
  end
  b.waiting = true
  self:refresh()
  vim.api.nvim_create_autocmd("ModeChanged", {
    pattern = "*:n",
    once = true,
    callback = vim.schedule_wrap(function()
      b.waiting = nil
      self:when_free(id, obj, fn)
    end),
  })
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
  local during = extra.interrupted
  if t == "answer" or t == "clarify" then
    if fresh(b, obj.text) ~= "" then
      self:say("agent", obj.text)
      self:log("agent", obj.text)
    end
    if kind == "plan" then
      self.state = "held" -- the goal was a question, so there is no plan yet
    end
    if t == "clarify" then
      self.notice = "The agent asked you something"
    elseif during and (during.kind ~= "review" or util.lines_equal(during.extra.after, self.proposal.new_lines)) then
      -- The user only asked something, so the work they had asked for goes on.
      self:request(during.kind, during.extra)
    end
  elseif t == "discard" then
    self.confirm = extra.types.discard
    local what = self.confirm == "plan" and "the plan" or "the change"
    local text = string.format("You want to drop %s. Nothing is dropped until you confirm it.", what)
    self:say("agent", text)
    self:log("agent", text)
  elseif t == "decide" then
    self:decide(obj.answer)
  elseif t == "decision" then
    self.pending_decision = obj
    if kind == "ask" and during then
      kind, extra = during.kind, during.extra
    elseif kind == "ask" and self.state == "plan_review" then
      kind, extra = "plan", { feedback = extra.question }
    elseif kind == "ask" and self.state == "change_review" then
      kind, extra = "revise", { feedback = extra.question }
    end
    self.resume = (RESUMABLE[kind] or kind == "revise") and { kind = kind, extra = extra }
      or { kind = self.plan and self.plan.accepted and "step" or "plan", extra = {} }
    self.state = "decision"
    local lines = { "I need a decision before going on: " .. obj.question }
    for i, o in ipairs(obj.options) do
      lines[#lines + 1] = string.format("%d. %s%s", i, o.label, o.detail and (": " .. o.detail) or "")
    end
    self:log("agent", table.concat(lines, "\n"))
    util.notify("Agent: needs a decision. " .. keys.label("accept"), vim.log.levels.INFO)
  elseif t == "plan" then
    self:set_plan(obj, kind, b)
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
  elseif t == "review" then
    local after = extra.after or (during and during.extra.after)
    local p = self.proposal
    if not p or not after then
      return
    end
    p.reviewed = after
    local text = string.format("Review of your edit (%s), not applied yet: %s", obj.verdict or "feedback", obj.feedback)
    if not util.lines_equal(p.new_lines, after) then
      text = text .. "\nYou changed it again since, so the new version needs another look."
    end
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

--- @param kind string the request that led to the plan. One from the chat, in the middle of the
--- work, only replaces the plan before it when it is accepted.
function S:set_plan(obj, kind, b)
  local from_chat = kind == "ask" and self.state ~= "plan_review"
  if from_chat then
    self:park()
    self.before_plan = {
      plan = self.plan,
      state = self.state,
      proposal = self.proposal,
      decision = self.pending_decision,
      resume = self.resume,
      findings = self.findings,
    }
    self.proposal, self.pending_decision = nil, nil
  elseif kind == "replan" then
    self.before_plan = nil
  end
  -- What a plan is made for is what is left to do, so what is done stays in it.
  local old = self.before_plan and self.before_plan.plan or (kind == "replan" and self.plan) or nil
  local finished = vim.tbl_filter(function(st)
    return st.status == "done" and not st.review
  end, old and old.steps or {})
  self.plan = {
    summary = type(obj.summary) == "string" and obj.summary or "",
    steps = tasks.build(obj.steps, finished),
    accepted = false,
  }
  self.state = "plan_review"
  self.resume = nil
  self.findings = nil
  self.shown_step = nil
  local summary = fresh(b, self.plan.summary)
  local lead = (old and "New plan proposed" or "Plan proposed") .. (summary ~= "" and ":" or ".")
  self:log("agent", lead .. (summary ~= "" and " " .. summary or ""), { lead = lead })
end

function S:set_change(kind, obj, extra, b)
  live.sync(self)
  local old = self.proposal
  if old and (kind == "ask" or kind == "revise") and (old ~= b.proposal or not util.lines_equal(old.new_lines, b.lines)) then
    self:log("agent", "You edited the change while I revised it, so your version stays. Ask again to revise that one.")
    return
  end
  local moved = nav.moved_since(b.origin)
  -- The file as it is without the old change, which is what the edits have to match.
  self:park()
  local p, err = proposal.build(self, obj)
  if not p then
    local retry = kind == "step" and not extra.error
    local next = retry and "\nAsking once for a corrected one." or (old and "\nThe previous proposal is kept." or "")
    self:log("warn", "The editor rejected a proposal before showing it: " .. err .. next)
    if old then
      self:place()
    end
    if retry then
      self:request("step", { error = err })
    else
      self.state = old and "change_review" or "held"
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
  -- One header per task, also when the task takes several changes.
  local task = self.plan and self.plan.steps[p.step]
  if task and self.shown_step ~= p.step then
    self.shown_step = p.step
    self:log("step", string.format("Step %d/%d  %s", p.step, #self.plan.steps, task.title))
  end
  local line = proposal.first_line(p)
  local why = fresh(b, p.explanation)
  local text = string.format("%s, not applied yet: %s (`%s:%d`)", old and "Revised proposal" or "Proposed", p.title, p.rel, line)
  self:log("agent", text .. (why ~= "" and why ~= p.title and ("\n" .. why) or ""), { file = p.file, line = line })
  if not self:place() then
    return
  end
  local first = proposal.chunks(p)[1]
  if nav.follow(self.follow, moved, p.bufnr, first.line, first.above) then
    p.seen = true
  elseif not p.seen then
    util.notify(string.format("Agent: change ready in %s:%d. %s shows it", p.rel, line, keys.label("accept")), vim.log.levels.INFO)
  end
  live.sync(self)
end

-- Proposal lifecycle ---------------------------------------------------------

--- Put the proposal into its buffer.
function S:place()
  if self.live then
    return true
  end
  local ok, err = live.enter(self)
  if not ok then
    return self:warn("the change is not in the file: " .. err)
  end
  return true
end

--- Take it out for now. The proposal keeps what the user changed in it.
function S:park()
  live.leave(self)
end

function S:drop_proposal()
  live.leave(self)
  local p = self.proposal
  if p and self.plan and self.plan.steps[p.step] and self.plan.steps[p.step].status == "active" then
    self.plan.steps[p.step].status = "pending"
  end
  self.proposal = nil
end

--- True while the proposal has edits of the user that the agent has not looked at.
function S:unreviewed()
  local p = self.proposal
  return p ~= nil and p.user_edited and not (p.reviewed ~= nil and util.lines_equal(p.new_lines, p.reviewed))
end

--- The file of the proposal was changed by something else than this Neovim.
function S:file_changed()
  local p = self.proposal
  if not p then
    return
  elseif p.modified then
    -- The buffer has older unsaved text of the user, and accepting does not write it.
    self:log("warn", p.rel .. " also changed on disk. Your buffer has unsaved text and was not loaded again, so compare them before you write it.")
  elseif live.outdated(p) and not p.changed_on_disk then
    p.changed_on_disk = true
    self:log("warn", p.rel .. " changed on disk while you were reviewing. The change is not applied, and nothing is overwritten.")
  end
  self:refresh()
end

--- The buffer was closed or loaded again with the change in it.
function S:change_lost()
  if vim.v.exiting ~= vim.NIL then
    return -- everything goes, and the sidebar may be gone already
  elseif self.proposal and not self.live and not self.closed then
    self:log("warn", "The change is not in " .. self.proposal.rel .. " any more, because the buffer was closed or loaded again. I still have it, with your edits.")
    self:refresh()
  end
end

--- Neovim did not quit, because the proposal has edits of the user that are not accepted.
function S:quit_refused()
  if self.live and not self.closed then
    self.notice = "Not accepted: your edits. :qa! drops them"
    self:refresh()
    util.notify("Agent: your edits in " .. self.proposal.rel .. " are not accepted. :qa! drops them", vim.log.levels.WARN)
  end
end

--- Put the change on top of what the file has now. Where the two overlap only the agent can.
function S:rebase()
  local p = self.proposal
  self:park()
  if not vim.api.nvim_buf_is_loaded(p.bufnr) then
    p.bufnr = vim.fn.bufadd(p.file)
    vim.fn.bufload(p.bufnr)
  end
  local now = util.read(p.file)
  local base = vim.api.nvim_buf_get_lines(p.bufnr, 0, -1, false)
  local mine, at, theirs
  if now or p.is_new then
    mine, at = merge.merge3(p.base_lines, p.new_lines, base)
    theirs = merge.merge3(p.base_lines, p.agent_lines, base)
  end
  if mine then
    p.reviewed = p.reviewed and util.lines_equal(p.new_lines, p.reviewed) and mine or nil
    p.base_lines, p.disk, p.changed_on_disk = base, now, false
    p.modified = vim.bo[p.bufnr].modified
    p.new_lines, p.agent_lines = mine, theirs or mine
    self:log("agent", "The change now sits on top of the new `" .. p.rel .. "`. It is not applied yet.")
    local ok = self:place()
    self:refresh()
    return ok
  end
  local why = at and string.format("overlaps what changed at line %d", at) or "is for a file that is gone"
  local text = string.format("The change %s, so I am making a new one.", why)
  if p.user_edited then
    -- What the user wrote is not lost: they can yank it, and the agent gets it.
    text = text .. "\nThe old one with your edits:\n```\n" .. util.unified(p.base_lines, p.new_lines) .. "```"
  end
  self:say("agent", text)
  self:log("agent", text)
  self:drop_proposal()
  return self:request("step")
end

-- User actions ---------------------------------------------------------------

--- Show the sidebar of a new session. Nothing is started until there is a goal.
--- @param quiet boolean|nil the goal follows at once
function S:open(quiet)
  chat.start(self)
  panel.reset()
  nav.reset()
  keys.session(true)
  panel.open()
  if not quiet then
    self:log("agent", GREETING)
    local missing = settings.missing(self.agent.provider)
    if missing then
      self:log("warn", string.format("%s is not on your PATH. Install it and log in, or choose another agent with %s.", missing, keys.label("settings")))
    end
  end
  self:refresh()
end

--- Use another agent from the next turn on. Nothing is sent, and a turn that runs goes on with
--- the agent it was started with.
function S:use(sel)
  if self.closed or settings.same(sel, self.agent) then
    return
  end
  self.agent = sel
  if self.state ~= "new" then
    self:did("Use " .. settings.describe(sel) .. " from the next turn.")
  end
  self:refresh()
end

--- Whether a message can go out right now. If not, the user is told why.
function S:can_send()
  if self.state == "stopped" then
    return self:warn("this session was stopped")
  end
  local missing = settings.missing(self.agent.provider)
  if missing then
    return self:warn(string.format("%s is not on your PATH. Choose another agent with %s, or install it.", missing, keys.label("settings")))
  end
  return true
end

--- Send a message of the user. The first one is the goal.
function S:send(text, context)
  if self.state ~= "new" then
    return self:chat(text, context)
  end
  self.root = util.realpath(vim.fn.getcwd())
  self.goal = text
  self.state = "working"
  self:log("user", "Goal: " .. text .. about(context))
  self:log("agent", dialogue.acknowledge(text))
  return self:request("plan", { context = context, types = { plan = true, decision = true, answer = true, clarify = true } })
end

-- What a message is for, by what the agent does. Anything else it does is work on the change.
local INVITES = {
  plan = "Add context or instructions",
  replan = "Add context or instructions",
  review = "Ask about the review",
  final = "Ask about the review",
}

--- What an empty Message box says.
function S:invites()
  if self.state == "new" then
    return "Your goal"
  elseif self.busy then
    return INVITES[self.busy.kind] or "Ask or give direction"
  elseif self.state == "plan_review" then
    return "Ask or change plan"
  elseif self.state == "change_review" then
    return self:unreviewed() and "Ask about your edits" or "Ask or suggest changes"
  elseif self.state == "done" then
    return "Ask a follow-up"
  elseif self.state == "held" and self.findings then
    return "Ask about the review"
  elseif self.state == "held" and not self.plan then
    return "Add context or instructions"
  end
  return "Ask or give direction"
end

--- What comes next, which is what the accept key does.
--- @return table|nil act { id, label }
function S:action()
  local function act(id, label)
    return { id = id, label = label }
  end
  if self.busy then
    return nil
  elseif self.confirm then
    return act("confirm", "confirm: discard the " .. self.confirm)
  elseif self.state == "plan_review" then
    local old = self.before_plan and self.before_plan.proposal
    return act("plan", old and "accept the plan, drop the open change" or "accept the plan")
  elseif self.state == "change_review" then
    local p = self.proposal
    if p.changed_on_disk then
      return act("rebase", "fit the change to the new file")
    elseif not self.live then
      return act("place", "put the change back in the file")
    elseif util.lines_equal(p.new_lines, p.base_lines) then
      return act("drop", "discard it, nothing is left to apply")
    elseif not p.seen then
      return act("show", "show the change")
    elseif self:unreviewed() then
      return act("review", "send your edits for review")
    end
    return act("change", p.user_edited and "accept your version" or "accept the change")
  elseif self.state == "decision" then
    return act("decide", "answer the decision")
  elseif self.state == "held" then
    local label = self.findings and "fix the issues" or not self.plan and "make the plan" or "continue"
    return act("next", label)
  end
end

--- Do what action() says for the plan or the change under review.
function S:accept()
  if not self:idle_guard("accept") then
    return false
  end
  live.sync(self)
  local p = self.proposal
  if self.state == "change_review" and not p.modified and live.outdated(p) and not p.changed_on_disk then
    self:file_changed()
    return self:warn(p.rel .. " changed on disk. " .. keys.label("accept") .. " fits the change to it")
  end
  local id = (self:action() or {}).id
  if id == "plan" then
    self.plan.accepted = true
    self.before_plan = nil
    self:say("user", "Accepted the plan.")
    local at, total = panel.current_step(self)
    self:did("Accepted the plan.")
    self:log("agent", string.format("Starting step %d of %d: %s.", at, total, self.plan.steps[at].title))
    return self:advance()
  elseif id == "rebase" then
    return self:rebase()
  elseif id == "place" then
    if live.enter(self) then
      p.seen = false -- it can be in another place than before
      live.sync(self)
      self:refresh()
      return true
    end
    return self:rebase()
  elseif id == "drop" then
    return self:discard()
  elseif id == "show" then
    live.show(self, true)
    self:refresh()
    return true
  elseif id == "review" then
    self:say("user", "Edited the proposal '" .. p.title .. "' by hand and sent it for review.")
    self:did("Sent my edits for review.")
    return self:request("review", { before = p.agent_lines, after = p.new_lines })
  elseif id == "change" then
    return self:apply()
  end
  return self:warn("there is nothing to accept right now")
end

--- Make the proposal, as it is in the buffer, part of the file.
function S:apply()
  local p = self.proposal
  -- The text does not change, so neither does what the windows show.
  local views = {}
  for _, w in ipairs(vim.fn.win_findbuf(p.bufnr)) do
    views[w] = vim.api.nvim_win_call(w, vim.fn.winsaveview)
  end
  -- Out and in again as one step, on top of the undo history that the file had.
  self:park()
  local rec = rollback.before(self, p)
  local ok, note, written = proposal.apply(p)
  if not ok then
    self:warn("not applied: " .. note)
    self:refresh()
    return false
  end
  if util.lines_equal(vim.api.nvim_buf_get_lines(p.bufnr, 0, -1, false), p.new_lines) then
    for w, view in pairs(views) do
      vim.api.nvim_win_call(w, function()
        vim.fn.winrestview(view)
      end)
    end
  end
  self:did(p.user_edited and "Accepted my version of the change." or "Accepted the change.")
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
  local how = written and "Applied and saved" or "Applied to the buffer, not saved"
  self:log("agent", string.format("%s: %s (`%s`)", how, p.title, p.rel) .. (note and ("\n" .. note) or ""))
  return self:advance()
end

--- The option that a message names: its number, or its label.
local function option_of(d, text)
  local name = vim.trim(text:lower():gsub("[.!]+$", ""))
  for i, o in ipairs(d.options) do
    if name == tostring(i) or name == vim.trim(o.label:lower()) then
      return i
    end
  end
end

--- A message about anything, at any time. The agent finds out whether it is a question, a
--- request or an answer. Whatever comes of it is proposed, and nothing is ever applied by it.
--- While the agent works the message interrupts it: what it was doing is thrown away, and it
--- does that again with the message in mind.
function S:chat(text, context)
  if self.state == "stopped" then
    return self:warn("this session was stopped")
  end
  live.sync(self)
  local b = self.busy
  local during, while_text = nil, ""
  if b then
    if b.kind == "ask" then
      during = b.extra.interrupted
    else
      during = { kind = b.kind, extra = b.extra }
    end
    while_text = "While you were " .. panel.busy_text(b.kind) .. ": "
    self:cancel(true)
  end
  self:log("user", text .. about(context))
  if self.state == "decision" then
    local choice = option_of(self.pending_decision, text)
    if choice then
      return self:decide(choice, true)
    end
  end
  local on = self.state == "plan_review" and "On the proposed plan: "
    or self.state == "change_review" and string.format("On the proposal '%s': ", self.proposal.title)
    or ""
  self:say("user", while_text .. on .. text .. (context and ("\nAbout " .. protocol.context_text(context)) or ""))

  local types = { answer = true, clarify = true, decision = true, plan = true }
  if during then
    types = vim.tbl_extend("force", types, protocol.replies[during.kind])
  end
  if self.state == "change_review" then
    types.change, types.discard = true, "change"
  elseif self.state == "plan_review" then
    types.discard = "plan"
  elseif self.state == "decision" then
    types.decide = true
  elseif self.state == "held" and self.plan and self.plan.accepted and (tasks.open_step(self.plan) or self.findings) then
    types.change = true
  end
  return self:request("ask", { question = text, context = context, types = types, interrupted = during })
end

--- Have the plan or the change under review replaced, whatever the text reads like.
function S:revise(feedback)
  if not self:idle_guard("revise") then
    return false
  end
  if self.state == "plan_review" then
    self:say("user", "Requested a plan revision: " .. feedback)
    self:log("user", "Revise the plan: " .. feedback)
    return self:request("plan", { feedback = feedback })
  elseif self.state == "change_review" then
    self:say("user", string.format("Requested a revision of '%s': %s", self.proposal.title, feedback))
    self:log("user", "Revise: " .. feedback)
    return self:request("revise", { feedback = feedback })
  end
  return self:warn("there is nothing to revise right now")
end

function S:discard()
  if not self:idle_guard("discard") then
    return false
  end
  self.confirm = nil
  if self.state == "change_review" then
    local p = self.proposal
    self:say("user", "Discarded the proposal '" .. p.title .. "'.")
    self:did("Discarded the change.")
    self:drop_proposal()
    self.resume = { kind = "step", extra = {} }
    self:log("agent", "Discarded, not applied: " .. p.title)
  elseif self.state == "plan_review" and self.before_plan then
    self:say("user", "Discarded the new plan and went back to the one before it.")
    self:did("Discarded the new plan.")
    local old = self.before_plan
    self.before_plan, self.confirm, self.notice = nil, nil, nil
    self.plan, self.proposal, self.pending_decision = old.plan, old.proposal, old.decision
    self.state, self.resume, self.findings = old.state, old.resume, old.findings
    self:log("agent", "The new plan is gone, and everything is as it was before it.")
    if self.proposal then
      self:place()
    end
    self:refresh()
    return true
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
  self.pending_decision, self.before_plan = nil, nil
  self:say("user", "Asked to replan" .. (reason and reason ~= "" and (": " .. reason) or "."))
  self:did(reason and reason ~= "" and ("Replan: " .. reason) or "Asked for a new plan.")
  return self:request(self.plan and "replan" or "plan", { reason = reason, feedback = reason })
end

--- Continue from a pause.
function S:next()
  if not self:idle_guard("continue") then
    return false
  end
  if self.state ~= "held" then
    return self:warn("nothing to continue; the session is waiting for: " .. self.state)
  end
  self:did(self.findings and "Asked for a fix." or "Continued.")
  local r = self.resume or { kind = self.plan and "step" or "plan", extra = {} }
  return self:request(r.kind, r.extra)
end

--- Answer the pending decision with an option index or free text.
--- @param logged boolean|nil whether what the user wrote is in Chat already
function S:decide(answer, logged)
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
  if not logged then
    self:log("user", "Decision: " .. text)
  end
  local r = self.resume or { kind = "step", extra = {} }
  if r.kind == "revise" then
    self.state = "change_review" -- the change stays until there is another one
  elseif self.plan and not self.plan.accepted then
    self.state = "plan_review" -- and so does the plan
  end
  return self:request(r.kind, r.extra)
end

--- Stop the running agent turn. Late output from it is ignored. What was under review before
--- it still is.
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
  panel.stop_timer()
  if b.handle then
    pcall(b.handle.cancel)
  end
  if b.prev_state == "plan_review" and not self.plan.accepted then
    self.state, self.resume = "plan_review", nil
  elseif RESUMABLE[b.kind] then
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
    -- The files are checked without the change under review. A refusal puts it back.
    self:park()
    local actions, conflicts = rollback.preflight(self)
    if #conflicts > 0 then
      if self.proposal then
        live.enter(self) -- if it does not fit any more, the Overview says how to go on
      end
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
    end
    local summary = string.format("Session nuked: %d accepted change(s) in %d file(s) were taken back out.", steps, files)
    self:log("agent", summary)
    self:close()
    -- One message at most: a second one would stop a stock Neovim at a hit-enter prompt.
    if #problems > 0 then
      util.notify("Agent: not restored: " .. table.concat(problems, ", ") .. ". See :Sherpa panel", vim.log.levels.ERROR)
    else
      util.notify(string.format("Agent: nuked, %d accepted change(s) in %d file(s) taken back out", steps, files), vim.log.levels.INFO)
    end
    return true
  end

  self:cancel(true)
  self:drop_proposal()
  local saved, left = rollback.save(self)
  self.pending_decision = nil
  self.state = "stopped"
  if #left > 0 then
    self:log("warn", "Not written, because these buffers also hold unsaved edits of yours: " .. table.concat(left, ", "))
  end
  local steps = rollback.counts(self)
  local summary = string.format("Session ended. %d accepted change(s) were kept.", steps)
  self:log("agent", summary .. (#saved > 0 and ("\nSaved: " .. table.concat(saved, ", ")) or ""))
  self:close()
  if #left > 0 then
    util.notify("Agent: not written: " .. table.concat(left, ", ") .. " (has unsaved edits of yours). " .. summary, vim.log.levels.WARN)
  else
    util.notify("Agent: " .. summary, vim.log.levels.INFO)
  end
  return true
end

return S
