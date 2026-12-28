local H = require("helpers")
local sherpa = require("sherpa")
local agent = T.root .. "/tests/fake_agent.sh"

local function use_cli(mode, format, extra)
  sherpa.setup({
    provider = "testcli",
    mappings = false,
    providers = {
      testcli = vim.tbl_extend("force", { format = format or "claude", cmd = { agent } }, extra or {}),
    },
  })
  vim.env.FAKE_AGENT_MODE = mode
end

T.test("cli: spawns the agent and parses the result", function()
  H.fixture()
  use_cli("ok")
  sherpa.start("fix calc")
  local s = H.session()
  T.wait(function()
    return not s.busy
  end, "cli agent", 5000)
  T.eq("plan_review", s.state)
  T.eq("prompt on stdin: yes", s.plan.summary)
  T.eq(nil, H.log():find("Looking around", 1, true), "narration is not dialogue")
  T.eq(nil, H.log():find("Read", 1, true), "and neither is a tool call")
end)

T.test("cli: plain text format", function()
  H.fixture()
  use_cli("text", "text")
  sherpa.start("fix calc")
  local s = H.session()
  T.wait(function()
    return not s.busy
  end, "cli agent", 5000)
  T.eq("plain", s.plan.summary)
end)

T.test("cli: cancel kills the process", function()
  H.fixture()
  local pidfile = vim.fn.tempname()
  vim.env.FAKE_AGENT_PIDFILE = pidfile
  use_cli("slow")
  sherpa.start("fix calc")
  local s = H.session()
  T.wait(function()
    return H.log():find("calc.lua:4 subtracts.", 1, true)
  end, "a live message from a running process", 5000)
  local pid = tonumber(H.read(pidfile)[1])
  T.eq(0, vim.uv.kill(pid, 0), "agent is running")
  s:cancel()
  T.eq("held", s.state)
  T.wait(function()
    return vim.uv.kill(pid, 0) ~= 0
  end, "agent process to exit", 5000)
end)

T.test("cli: timeout kills the process and pauses", function()
  H.fixture()
  use_cli("slow", "claude", { timeout_ms = 200 })
  sherpa.start("fix calc")
  local s = H.session()
  T.wait(function()
    return not s.busy
  end, "timeout", 5000)
  T.eq("held", s.state)
  T.ok(H.log():find("agent timed out", 1, true))
end)

T.test("cli: failures surface stderr and pause", function()
  H.fixture()
  use_cli("fail")
  sherpa.start("fix calc")
  local s = H.session()
  T.wait(function()
    return not s.busy
  end, "cli agent", 5000)
  T.eq("held", s.state)
  T.ok(H.log():find("exited with code 3: auth exploded", 1, true))
end)

T.test("cli: missing command is reported", function()
  H.fixture()
  sherpa.setup({ provider = "nope", mappings = false, providers = { nope = { format = "text", cmd = { "sherpa-no-such-agent" } } } })
  sherpa.start("fix calc")
  local s = H.session()
  T.wait(function()
    return not s.busy
  end)
  T.eq("held", s.state)
  T.ok(H.log():find("agent command not found", 1, true))
end)

T.test("cli: built-in providers are read-only by construction", function()
  local d = require("sherpa.config").defaults.providers
  local claude = table.concat(d.claude.cmd, " ")
  T.ok(claude:find("--tools Read,Grep,Glob", 1, true))
  T.ok(not claude:find("Edit", 1, true) and not claude:find("Write", 1, true) and not claude:find("Bash", 1, true))
  T.ok(not claude:find("bypass", 1, true) and not claude:find("dangerously", 1, true))
  T.ok(table.concat(d.codex.cmd, " "):find("--sandbox read-only", 1, true))
end)

--- Feed events to a parser and return what it passes on, the reply and the error.
local function parse(format, events)
  local p, seen = require("sherpa.provider.cli").parsers[format](), {}
  local function emit(text)
    seen[#seen + 1] = text
  end
  for _, ev in ipairs(events) do
    p.line(type(ev) == "table" and vim.json.encode(ev) or ev, emit)
  end
  local reply, err = p.finish(emit)
  return seen, reply, err
end

local function claude_text(text)
  return { type = "assistant", message = { content = { { type = "text", text = text } } } }
end

local function codex_text(text)
  return { type = "item.completed", item = { type = "agent_message", text = text } }
end

T.test("cli: tool calls are dropped by event type, for every provider", function()
  for _, format in ipairs({ "claude", "codex" }) do
    H.fixture()
    use_cli(format == "claude" and "chatter" or "codex", format)
    sherpa.start("Fix M.add")
    local s = H.session()
    T.wait(function()
      return not s.busy
    end, "cli agent", 5000)
    T.eq("plan_review", s.state, format)
    T.eq({
      "You",
      "  Goal: Fix M.add",
      "",
      "Agent",
      "  Got it. Working on a plan for the M.add fix.",
      "",
      "Agent",
      "  Read M.add in calc.lua:4 closely: it subtracts.",
      "  Is that on purpose?",
      "",
      "Agent",
      "  Plan proposed: Fix M.add in calc.lua.",
      "  Review the plan, then accept it or ask for a revision.",
    }, require("sherpa.panel").log_lines(), format)
    T.eq({ { role = "agent", text = "Read `M.add` in calc.lua:4 closely: it subtracts.\nIs that on purpose?" } }, s.transcript)
    s:stop()
    sherpa.session = nil
  end
end)

T.test("cli: the reply is not repeated as a message", function()
  local reply = '{"type":"done"}'
  for format, text in pairs({ claude = claude_text, codex = codex_text }) do
    local seen, final = parse(format, { text("First."), text("Second."), text(reply) })
    T.eq({ "First.", "Second." }, seen, format)
    T.eq(reply, final, format)
    -- A reply with prose around it, sent before the turn was really over.
    seen = parse(format, { text("Here it is:\n" .. reply), text("```lua\nreturn 1\n```"), text(reply) })
    T.eq({ "```lua\nreturn 1\n```" }, seen, format .. ": code is not mistaken for the reply")
  end
end)

T.test("cli: a failed turn keeps the last message and reports the error once", function()
  local seen, _, err = parse("claude", { claude_text("calc.lua is empty."), { type = "result", is_error = true, result = "overloaded" } })
  T.eq({ { "calc.lua is empty." }, "overloaded" }, { seen, err })
  seen, _, err = parse("claude", { claude_text("overloaded"), { type = "result", is_error = true, result = "overloaded" } })
  T.eq({ {}, "overloaded" }, { seen, err })
  seen, _, err = parse("codex", { codex_text("calc.lua is empty."), { type = "turn.failed", error = { message = "overloaded" } } })
  T.eq({ { "calc.lua is empty." }, "overloaded" }, { seen, err })
end)

T.test("cli: leaving Neovim kills a running agent", function()
  H.fixture()
  local pidfile = vim.fn.tempname()
  vim.env.FAKE_AGENT_PIDFILE = pidfile
  use_cli("slow")
  sherpa.start("fix calc")
  T.wait(function()
    return H.log():find("calc.lua:4 subtracts.", 1, true)
  end, "agent to start", 5000)
  local pid = tonumber(H.read(pidfile)[1])
  vim.api.nvim_exec_autocmds("VimLeavePre", {})
  T.wait(function()
    return vim.uv.kill(pid, 0) ~= 0
  end, "agent process to exit", 5000)
end)
