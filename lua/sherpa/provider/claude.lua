--- Claude Code.
local activity = require("sherpa.activity")
local messages = require("sherpa.provider.messages")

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
  -- The aliases always stand for the latest version of a model, so there is no list to update.
  model = { flags = { "--model" }, values = { "opus", "sonnet", "haiku", "fable" } },
  effort = { flags = { "--effort" }, values = { "low", "medium", "high", "xhigh", "max" } },
}
