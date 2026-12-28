-- Real provider smoke test on a synthetic fixture. Uses the configured agent CLI and
-- therefore real credentials and tokens. Not part of the default test run.
--   nvim --headless -u NONE -i NONE -l tests/smoke_real.lua [claude|codex]
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.rtp:prepend(root)
vim.cmd("runtime plugin/sherpa.lua")
vim.o.swapfile = false
vim.o.columns, vim.o.lines = 160, 50
vim.notify = function() end

local name = arg[1] or "claude"
local dir = vim.fn.tempname()
vim.fn.mkdir(dir, "p")
vim.fn.writefile({ "local M = {}", "", "function M.add(a, b)", "  return a - b", "end", "", "return M" }, dir .. "/calc.lua")
vim.cmd.cd(dir)
dir = vim.uv.fs_realpath(dir)

local function snapshot()
  local out = {}
  for path, kind in vim.fs.dir(dir, { depth = 5 }) do
    if kind == "file" then
      out[path] = table.concat(vim.fn.readfile(dir .. "/" .. path), "\n")
    end
  end
  return out
end

local function say(...)
  io.stdout:write(table.concat(vim.tbl_map(tostring, { ... }), " ") .. "\n")
end

local function fail(msg)
  say("SMOKE FAIL: " .. msg)
  say(table.concat(require("sherpa.panel").log_lines(), "\n"))
  os.exit(1)
end

local sherpa = require("sherpa")
sherpa.setup({ provider = name, mappings = false })
vim.cmd.edit("calc.lua")
local start = snapshot()
sherpa.start("Fix the bug in calc.lua so that M.add returns the sum of its arguments. Keep the change minimal.")
local s = sherpa.session

local function settle()
  if not vim.wait(240000, function()
    return not s.busy
  end, 50) then
    fail("agent did not finish in time")
  end
end

local asked, accepted = false, 0
for turn = 1, 10 do
  settle()
  say(string.format("turn %d: state=%s", turn, s.state))
  if s.state == "decision" then
    s:decide(s.pending_decision.recommended or 1)
  elseif s.state == "plan_review" then
    if not vim.deep_equal(start, snapshot()) then
      fail("files changed during planning")
    end
    say("plan steps: " .. #s.plan.steps)
    s:accept()
  elseif s.state == "change_review" then
    if not vim.deep_equal(start, snapshot()) then
      fail("files changed before the user accepted")
    end
    if not asked then
      asked = true
      vim.api.nvim_win_set_cursor(0, { 4, 0 })
      sherpa.ask("In one sentence, why is this change needed?")
      settle()
      if s.state ~= "change_review" or not s.proposal then
        fail("asking lost the proposal")
      end
      if not vim.deep_equal(start, snapshot()) then
        fail("files changed while answering a question")
      end
      if s.proposal.new_lines[4]:find("(", 1, true) then
        fail("the question was taken for a request")
      end
      -- The same prompt also takes a request for a different change.
      sherpa.ask("Put the sum in parentheses: return (a + b)")
      settle()
      if s.state ~= "change_review" or not s.proposal.new_lines[4]:find("return (a + b)", 1, true) then
        fail("the request did not revise the change")
      end
      if not vim.deep_equal(start, snapshot()) then
        fail("files changed while revising")
      end
    end
    if not s:accept() then
      fail("accept was refused")
    end
    accepted = accepted + 1
    start = snapshot()
  elseif s.state == "held" and s.findings then
    say("the final review found issues: " .. s.findings)
    s:next()
  elseif s.state == "done" then
    break
  else
    fail("unexpected state " .. s.state)
  end
end

say(table.concat(require("sherpa.panel").log_lines(), "\n"))
local text = table.concat(vim.fn.readfile(dir .. "/calc.lua"), "\n")
say("--- calc.lua after the session\n" .. text)
if s.state ~= "done" then
  fail("session did not reach done")
end
local last = s.plan.steps[#s.plan.steps]
if last.title ~= "Final Review" or last.status ~= "done" or not table.concat(require("sherpa.panel").log_lines(), "\n"):find("Not verified: ", 1, true) then
  fail("the final review is missing")
end
if accepted < 1 or not text:find("(a + b)", 1, true) then
  fail("the fix was not applied")
end
say(string.format("SMOKE OK: provider=%s accepted=%d asked=%s", name, accepted, tostring(asked)))
os.exit(0)
