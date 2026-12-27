--- One pairing session: shared context plus the pause/continue state machine.
---
--- state is where the session rests while it waits for the user:
---   working, plan_review, change_review, decision, held, done, stopped
--- busy is set while an agent turn is running. At most one turn runs at a time and
--- a turn only starts from an explicit user action (or the single automatic retry
--- of a proposal the editor rejected before showing it).
local config = require("sherpa.config")
local protocol = require("sherpa.protocol")
local provider = require("sherpa.provider")
local proposal = require("sherpa.proposal")
local diff = require("sherpa.diff")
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
  self.transcript = {}
  self.proposal = nil
  self.pending_decision = nil
  self.busy = nil
  self.resume = nil
  self.req_id = 0
  self.follow = config.options.follow
  return self
end

-- Logging and context ------------------------------------------------------

function S:log(kind, text, meta)
  panel.log(kind, text, meta)
end

function S:say(role, text)
  table.insert(self.transcript, { role = role, text = text })
end

function S:refresh()
  panel.render(self)
end

function S:warn(msg)
  self:log("warn", msg)
  vim.notify("Sherpa: " .. msg, vim.log.levels.WARN)
  return false
end

function S:set_state(state)
  self.state = state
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

local RESUMABLE = { plan = true, replan = true, step = true }

function S:request(kind, extra)
  if self.busy then
    return self:warn("the agent is busy")
  end
  extra = extra or {}
  self.req_id = self.req_id + 1
  local id = self.req_id
  local prompt = protocol.build(self, kind, extra)
  self.last_prompt = prompt
  self.busy = { kind = kind, id = id, started = vim.uv.now(), origin = nav.snapshot(), prev_state = self.state }
  if RESUMABLE[kind] then
    self.resume = { kind = kind, extra = extra }
    self.state = "working"
  end
  self:refresh()

  local req = { kind = kind, prompt = prompt, cwd = self.root, session = self, extra = extra }
  self.busy.handle = provider.run(req, {
    on_activity = function(a)
      if self.busy and self.busy.id == id then
        self:log("activity", a.text, a.file and { file = a.file, line = a.line } or nil)
      end
    end,
    on_done = function(err, text)
      if not self.busy or self.busy.id ~= id then
        return -- cancelled or superseded: late output is ignored
      end
      local b = self.busy
      self.busy = nil
      if err then
        self:on_failure(kind, err)
      else
        local obj, perr = protocol.parse(text)
        perr = perr or protocol.validate(kind, obj)
        if perr then
          self:on_failure(kind, perr)
        else
          self:on_response(kind, obj, extra, b)
        end
      end
      self:refresh()
    end,
  })
  return true
end

function S:on_failure(kind, err)
  self:log("error", "Agent turn failed (" .. kind .. "): " .. err)
  if RESUMABLE[kind] then
    self.state = "held"
    self:log("system", "Paused. Continue to retry, or replan or stop.")
  end
  vim.notify("Sherpa: " .. err, vim.log.levels.ERROR)
end

function S:on_response(kind, obj, extra, b)
  local t = obj.type
  if t == "decision" then
    if kind == "revise" then
      self:drop_proposal()
    end
    self.pending_decision = obj
    self.resume = { kind = RESUMABLE[kind] and kind or "step", extra = RESUMABLE[kind] and extra or {} }
    self.state = "decision"
    self:log("agent", "I need a decision before going on: " .. obj.question)
    for i, o in ipairs(obj.options) do
      self:log("system", string.format("%d. %s%s", i, o.label, o.detail and (": " .. o.detail) or ""))
    end
    vim.notify("Sherpa needs a decision (:Sherpa decide)", vim.log.levels.INFO)
  elseif t == "plan" then
    self:set_plan(obj, kind == "replan")
  elseif t == "change" then
    self:set_change(kind, obj, extra, b)
  elseif t == "done" then
    for _, st in ipairs(self.plan and self.plan.steps or {}) do
      st.status = "done"
    end
    self.state = "done"
    self.resume = nil
    self:log("ok", "Done: " .. (obj.summary or "all steps are complete"))
  elseif t == "answer" then
    self:say("agent", obj.text)
    self:log("agent", obj.text)
  elseif t == "review" then
    local text = string.format("Review of your edit (%s): %s", obj.verdict or "feedback", obj.feedback)
    self:say("agent", text)
    self:log("agent", text)
    self:log("system", "You decide: accept your version, keep editing, ask for a revision, or discard.")
  end
end

function S:set_plan(obj, keep_done)
  local steps = {}
  if keep_done and self.plan then
    for _, st in ipairs(self.plan.steps) do
      if st.status == "done" then
        steps[#steps + 1] = st
      end
    end
  end
  for _, st in ipairs(obj.steps) do
    steps[#steps + 1] = { title = st.title, detail = type(st.detail) == "string" and st.detail or "", status = "pending" }
  end
  self.plan = { summary = type(obj.summary) == "string" and obj.summary or "", steps = steps, accepted = false }
  self.state = "plan_review"
  self.resume = nil
  self:log("agent", "Plan proposed: " .. self.plan.summary)
  self:log("system", "Review the plan on the left, then accept it or ask for a revision.")
end

function S:set_change(kind, obj, extra, b)
  local p, err = proposal.build(self, obj)
  if not p then
    self:log("warn", "The editor rejected a proposal before showing it: " .. err)
    if kind == "step" and not extra.error then
      self:log("system", "Asking the agent once for a corrected proposal.")
      self:request("step", { error = err })
    else
      self.state = self.proposal and "change_review" or "held"
      self:log("system", self.proposal and "The previous proposal is kept." or "Paused. Continue to try again.")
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
  self:log("agent", string.format("Proposed change for step %d: %s\n%s", p.step, p.title, p.explanation))
  self:log("system", string.format("%s:%d is waiting for your review. Nothing has been applied.", p.rel, line), {
    file = p.file,
    line = line,
  })
  if not nav.follow(self.follow, b.origin, p.bufnr, line) then
    vim.notify(string.format("Sherpa: change ready in %s:%d (:Sherpa goto)", p.rel, line), vim.log.levels.INFO)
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
  if not p then
    return
  end
  local stale = proposal.is_stale(p)
  if stale and not p.stale then
    p.stale = true
    diff.clear(p)
    self:log("warn", p.rel .. " changed, so the proposal is stale and cannot be applied. Undo your edit to restore it, or discard and continue to regenerate.")
  elseif not stale and p.stale then
    p.stale = false
    diff.render(p)
    self:log("system", "The buffer matches the proposal again; the preview is back.")
  end
  self:refresh()
end

function S:close_edit()
  local e = self.edit_buf
  self.edit_buf = nil
  if e and vim.api.nvim_buf_is_valid(e) then
    pcall(vim.api.nvim_buf_delete, e, { force = true })
  end
end

function S:drop_proposal()
  pcall(vim.api.nvim_del_augroup_by_name, AUGROUP)
  self:close_edit()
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
  self:request("plan")
end

function S:accept()
  if not self:idle_guard("accept") then
    return false
  end
  if self.state == "plan_review" then
    self.plan.accepted = true
    self:say("user", "Accepted the plan.")
    self:log("ok", "Plan accepted.")
    return self:request("step")
  elseif self.state ~= "change_review" then
    return self:warn("there is nothing to accept right now")
  end

  local p = self.proposal
  self:check_stale()
  if p.stale then
    return self:warn("the proposal is stale; undo your edits in " .. p.rel .. " or discard and continue")
  end
  local ok, note = proposal.apply(p)
  if not ok then
    return self:warn("not applied: " .. note)
  end
  table.insert(self.accepted, { step = p.step, title = p.title, rel = p.rel, user_edited = p.user_edited })
  local steps = self.plan and self.plan.steps or {}
  for i = 1, p.step - 1 do
    steps[i].status = "done"
  end
  if steps[p.step] then
    steps[p.step].status = p.step_complete and "done" or "active"
  end
  self.proposal = nil
  pcall(vim.api.nvim_del_augroup_by_name, AUGROUP)
  self:close_edit()
  diff.clear(p)
  self:log("ok", string.format("Accepted and applied: %s (%s)", p.title, p.rel))
  if note then
    self:log("system", note)
  end
  return self:request("step")
end

function S:ask(question, context)
  if not self:idle_guard("ask") then
    return false
  end
  local shown = question
  if context then
    shown = shown .. "\n[about " .. protocol.context_text(context):gsub(":\n.*", "") .. "]"
  end
  self:say("user", "Question: " .. question .. (context and ("\nAbout " .. protocol.context_text(context)) or ""))
  self:log("user", shown)
  return self:request("ask", { question = question, context = context })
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
    self:say("user", string.format("Requested a revision of '%s': %s", self.proposal.title, feedback))
    self:log("user", "Revise: " .. feedback)
    return self:request("revise", { feedback = feedback })
  end
  return self:warn("there is nothing to revise right now")
end

--- Open the proposed text in a scratch buffer. :write submits it for review.
function S:edit()
  if self.state ~= "change_review" or not self.proposal then
    return self:warn("there is no proposal to edit")
  end
  local p = self.proposal
  if self.edit_buf and vim.api.nvim_buf_is_valid(self.edit_buf) then
    local w = vim.fn.bufwinid(self.edit_buf)
    if w ~= -1 then
      vim.api.nvim_set_current_win(w)
      return true
    end
    self:close_edit()
  end
  local buf = vim.api.nvim_create_buf(false, true)
  self.edit_buf = buf
  vim.b[buf].sherpa = true
  vim.api.nvim_buf_set_name(buf, "sherpa://proposal/" .. p.rel)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, p.new_lines)
  vim.bo[buf].buftype = "acwrite"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = vim.bo[p.bufnr].filetype
  vim.bo[buf].modified = false
  vim.api.nvim_create_autocmd("BufWriteCmd", {
    buffer = buf,
    callback = function()
      self:submit_edit(buf)
    end,
  })
  local win = vim.api.nvim_open_win(buf, true, { split = "right", win = nav.editor_win(p.bufnr) })
  vim.wo[win].winbar = "%#SherpaTitle# Sherpa proposal (full proposed file): edit, then :w to submit for review %*"
  self:log("system", "Editing the proposal for " .. p.rel .. ". Write the buffer (:w) to submit your version.")
  return true
end

function S:submit_edit(buf, lines)
  local p = self.proposal
  if not p then
    return false
  end
  lines = lines or vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  if buf and vim.api.nvim_buf_is_valid(buf) then
    vim.bo[buf].modified = false
  end
  if util.lines_equal(lines, p.new_lines) then
    self:log("system", "No changes to the proposal.")
    return true
  end
  local before = p.new_lines
  p.new_lines = lines
  p.user_edited = true
  if not p.stale then
    diff.render(p)
  end
  self:say("user", "Manually edited the proposal '" .. p.title .. "'.")
  self:log("user", "Edited the proposal by hand. It is still not applied.")
  if self.busy and self.busy.kind == "review" then
    self:cancel(true)
  end
  if self.busy then
    self:log("system", "The agent is busy, so this edit was not reviewed.")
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
    self:drop_proposal()
    self.resume = { kind = "step", extra = {} }
    self:log("system", "Proposal discarded: " .. p.title .. ". Nothing was applied.")
  elseif self.state == "plan_review" then
    self:say("user", "Discarded the proposed plan.")
    self.plan = nil
    self.resume = { kind = "plan", extra = {} }
    self:log("system", "Plan discarded.")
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
  self:log("user", "Replan" .. (reason and reason ~= "" and (": " .. reason) or ""))
  return self:request(self.plan and "replan" or "plan", { reason = reason, feedback = reason })
end

--- Continue from a pause.
function S:next()
  if not self:idle_guard("continue") then
    return false
  end
  if self.state == "change_review" and self.proposal and self.proposal.stale then
    self:say("user", "The proposal went stale because the file changed; asked for a fresh one.")
    self:drop_proposal()
    return self:request("step")
  end
  if self.state ~= "held" then
    return self:warn("nothing to continue; the session is waiting for: " .. self.state)
  end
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
  pcall(b.handle.cancel)
  if RESUMABLE[b.kind] then
    self.state = "held"
  end
  if not quiet then
    self:log("system", "Cancelled the agent (" .. b.kind .. "). Nothing was applied.")
  end
  self:refresh()
  return true
end

function S:stop()
  self:cancel(true)
  self:drop_proposal()
  self.pending_decision = nil
  self.state = "stopped"
  self:log("system", "Session stopped.")
  self:refresh()
end

return S
