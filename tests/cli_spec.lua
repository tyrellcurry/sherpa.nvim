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

T.test("cli: spawns the agent, streams activity, parses the result", function()
  H.fixture()
  use_cli("ok")
  sherpa.start("fix calc")
  local s = H.session()
  T.wait(function()
    return not s.busy
  end, "cli agent", 5000)
  T.eq("plan_review", s.state)
  T.eq("prompt on stdin: yes", s.plan.summary)
  T.ok(H.log():find("· Looking around", 1, true), "commentary is streamed")
  T.ok(H.log():find("· Read calc.lua", 1, true), "tool use is streamed with a relative path")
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
    return H.log():find("· Grep add", 1, true)
  end, "live activity from a running process", 5000)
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

T.test("cli: codex event stream parser", function()
  local p = require("sherpa.provider.cli").parsers.codex()
  local seen = {}
  local emit = function(a)
    seen[#seen + 1] = a.text
  end
  p.line('{"type":"item.completed","item":{"type":"agent_message","text":"I will read it."}}', emit)
  p.line('{"type":"item.started","item":{"type":"command_execution","command":"cat calc.lua"}}', emit)
  p.line('{"type":"item.completed","item":{"type":"agent_message","text":"{\\"type\\":\\"done\\"}"}}', emit)
  T.eq({ "I will read it.", "$ cat calc.lua" }, seen)
  T.eq('{"type":"done"}', (p.finish()))
end)

T.test("cli: leaving Neovim kills a running agent", function()
  H.fixture()
  local pidfile = vim.fn.tempname()
  vim.env.FAKE_AGENT_PIDFILE = pidfile
  use_cli("slow")
  sherpa.start("fix calc")
  T.wait(function()
    return H.log():find("· Grep add", 1, true)
  end, "agent to start", 5000)
  local pid = tonumber(H.read(pidfile)[1])
  vim.api.nvim_exec_autocmds("VimLeavePre", {})
  T.wait(function()
    return vim.uv.kill(pid, 0) ~= 0
  end, "agent process to exit", 5000)
end)
