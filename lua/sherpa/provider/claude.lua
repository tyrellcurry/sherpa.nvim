--- Claude Code.
local activity = require("sherpa.activity")
local messages = require("sherpa.provider.messages")
local util = require("sherpa.util")

local function str(v)
  return type(v) == "string" and v or nil
end

--- `claude -p --output-format stream-json --verbose --include-partial-messages`. Without
--- the last flag there are no stream events, and nothing tells when the reply is written.
local function parser()
  local final, last_text, err
  local partial -- the start of the text that is being streamed
  local said = messages()
  return {
    line = function(line, emit, act)
      local ok, ev = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
      if not ok or type(ev) ~= "table" then
        return
      end
      if ev.type == "stream_event" and type(ev.event) == "table" then
        local block, delta = ev.event.content_block, ev.event.delta
        if ev.event.type == "content_block_start" and type(block) == "table" then
          partial = block.type == "text" and "" or nil
          if block.type == "tool_use" then
            act(activity.of_tool(block.name))
          else
            act(nil)
          end
        elseif partial and type(delta) == "table" and str(delta.text) then
          partial = partial .. delta.text
          local what = activity.of_text(partial)
          if what then
            act(what)
          end
          if what or #partial > 200 then
            partial = nil
          end
        end
      elseif ev.type == "user" then
        act(nil) -- the results of its tool calls
      elseif ev.type == "assistant" and type(ev.message) == "table" and type(ev.message.content) == "table" then
        for _, c in ipairs(ev.message.content) do
          if c.type == "text" and str(c.text) then
            last_text = c.text
            said.add(c.text, emit)
          elseif c.type == "tool_use" then
            said.release(emit)
            act(activity.of_tool(c.name))
          end
        end
      elseif ev.type == "result" then
        if ev.is_error then
          err = str(ev.result) or str(ev.error) or "agent reported an error"
        else
          final = str(ev.result)
        end
      end
    end,
    finish = function(emit)
      if err then
        said.failed(err, emit)
      end
      return final or last_text, err
    end,
  }
end

local EFFORTS = { "low", "medium", "high", "xhigh", "max" }

-- Offered when the CLI has kept no list, for example before its first session.
local KNOWN = {
  "claude-opus-5-6",
  "claude-opus-5-5",
  "claude-sonnet-5-6",
  "claude-sonnet-5-5",
  "claude-fable-5-2",
  "claude-fable-5-1",
  "claude-haiku-5-5",
}

-- An alias is not always the newest version: that depends on the version of the CLI and on the
-- login, and the CLI can go on with an older model when the newest one is refused.
local ALIASES = { "opus", "sonnet", "haiku", "fable" }

--- The efforts in one entry of the list. What the login may use is in `thinking`, what the
--- model can do in `runtime`.
local function efforts_of(m)
  local out = {}
  local thinking, runtime = m.thinking, m.runtime
  if type(thinking) == "table" and type(thinking.effort_options) == "table" then
    for _, e in ipairs(thinking.effort_options) do
      out[#out + 1] = type(e) == "table" and util.is_arg(e.id) and e.id or nil
    end
    return out
  elseif type(runtime) == "table" and type(runtime.effort_levels) == "table" then
    return vim.tbl_filter(util.is_arg, runtime.effort_levels)
  end
  -- Haiku 4.5 says that it takes none. An entry that says nothing is not known.
  return type(thinking) == "table" and thinking.type == "none" and out or EFFORTS
end

--- The models that the CLI has listed for the login it was last used with, from the file it
--- keeps them in. Reading it starts nothing. It has no login in it.
--- @return table[] { id, efforts }
local function listed(opts)
  local dir = opts and type(opts.env) == "table" and opts.env.CLAUDE_CONFIG_DIR or vim.env.CLAUDE_CONFIG_DIR
  if type(dir) ~= "string" or dir == "" then
    dir = vim.fs.normalize("~/.claude")
  end
  local newest, models = -1, {}
  -- One file for each login. Those of the desktop app end in -ccd.json.
  for name in vim.fs.dir(dir .. "/cache/model-catalog") do
    local fd = name:find("%-cc%.json$") and io.open(dir .. "/cache/model-catalog/" .. name, "r")
    if fd then
      local ok, data = pcall(vim.json.decode, fd:read("*a") or "", { luanil = { object = true, array = true } })
      fd:close()
      local list = ok and vim.tbl_get(type(data) == "table" and data or {}, "catalog", "config", "models")
      local at = ok and type(data) == "table" and tonumber(data.fetchedAt) or 0
      local out = {}
      for _, m in ipairs(type(list) == "table" and list or {}) do
        if type(m) == "table" and util.is_arg(m.id) then
          out[#out + 1] = { id = m.id, efforts = efforts_of(m) }
        end
      end
      if #out > 0 and at > newest then
        newest, models = at, out
      end
    end
  end
  return models
end

--- Versions first, then the aliases, which say what they are.
local function models(opts)
  local out = vim.tbl_map(function(m)
    return m.id
  end, listed(opts))
  out = #out > 0 and out or vim.list_slice(KNOWN)
  for _, alias in ipairs(ALIASES) do
    out[#out + 1] = { id = alias, note = "alias, the CLI picks the version" }
  end
  return out
end

local function efforts(model, opts)
  for _, m in ipairs(listed(opts)) do
    if m.id == model then
      return m.efforts
    end
  end
  return EFFORTS
end

return {
  name = "Claude Code",
  cmd = {
    "claude",
    "-p",
    "--output-format",
    "stream-json",
    "--verbose",
    "--include-partial-messages",
    "--tools",
    "Read,Grep,Glob",
    "--permission-mode",
    "dontAsk",
    "--safe-mode",
    "--no-session-persistence",
  },
  parser = parser,
  model = { flags = { "--model" }, values = models },
  effort = { flags = { "--effort" }, values = efforts },
}
