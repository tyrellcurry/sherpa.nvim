--- Codex.
local activity = require("sherpa.activity")
local messages = require("sherpa.provider.messages")
local util = require("sherpa.util")

local function str(v)
  return type(v) == "string" and v or nil
end

--- `codex exec --json`
local function parser()
  local last_text, err
  local said = messages()
  return {
    line = function(line, emit, act)
      local ok, ev = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
      if not ok or type(ev) ~= "table" then
        return
      end
      local item = type(ev.item) == "table" and ev.item or nil
      local what = item
        and (
          item.type == "command_execution" and activity.of_command(str(item.command) or "")
          or item.type == "web_search" and "web"
          or item.type == "mcp_tool_call" and "tool"
        )
      if what then
        -- Some items are only reported when they are over. They count too.
        act(what)
        if ev.type == "item.completed" then
          act(nil)
        end
      end
      if ev.type == "item.completed" and item and item.type == "agent_message" and str(item.text) then
        last_text = item.text
        said.add(item.text, emit)
      elseif ev.type == "error" or ev.type == "turn.failed" then
        err = str(ev.message) or (type(ev.error) == "table" and str(ev.error.message)) or "agent reported an error"
      end
    end,
    finish = function(emit)
      if err then
        said.failed(err, emit)
      end
      return last_text, err
    end,
  }
end

--- The models that the Codex CLI has listed for this login, from the file it keeps them in.
--- Reading it starts nothing. Without it a model can still be typed.
local function listed()
  local home = vim.env.CODEX_HOME or vim.fs.normalize("~/.codex")
  local fd = io.open(home .. "/models_cache.json", "r")
  if not fd then
    return {}
  end
  local text = fd:read("*a")
  fd:close()
  local ok, data = pcall(vim.json.decode, text, { luanil = { object = true, array = true } })
  local out = {}
  for _, m in ipairs(ok and type(data) == "table" and type(data.models) == "table" and data.models or {}) do
    if type(m) == "table" and util.is_arg(m.slug) and m.visibility ~= "hide" then
      local efforts = {}
      for _, e in ipairs(type(m.supported_reasoning_levels) == "table" and m.supported_reasoning_levels or {}) do
        if type(e) == "table" and util.is_arg(e.effort) then
          efforts[#efforts + 1] = e.effort
        end
      end
      out[#out + 1] = { id = m.slug, efforts = efforts }
    end
  end
  return out
end

--- For the default of the CLI, and for a model that is not listed, only the efforts that every
--- listed model takes.
local function efforts(model)
  local shared
  for _, m in ipairs(listed()) do
    if m.id == model and #m.efforts > 0 then
      return m.efforts
    end
    shared = shared and vim.tbl_filter(function(e)
      return vim.tbl_contains(m.efforts, e)
    end, shared) or m.efforts
  end
  -- Without a list, what every Codex model takes.
  return shared and #shared > 0 and shared or { "low", "medium", "high" }
end

return {
  name = "Codex",
  cmd = { "codex", "exec", "--sandbox", "read-only", "--json", "--skip-git-repo-check", "--ephemeral", "-" },
  parser = parser,
  model = {
    flags = { "--model", "-m" },
    values = function()
      return vim.tbl_map(function(m)
        return m.id
      end, listed())
    end,
  },
  effort = { flags = { "--effort" }, values = efforts },
}
