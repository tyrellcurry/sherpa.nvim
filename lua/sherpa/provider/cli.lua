local activity = require("sherpa.activity")
local config = require("sherpa.config")
local protocol = require("sherpa.protocol")
local util = require("sherpa.util")

local M = {}

local function str(v)
  return type(v) == "string" and v or nil
end

--- True for text that carries the JSON reply, which the session shows in its own way.
local function is_reply(text)
  local obj = protocol.parse(text)
  return (obj and type(obj.type) == "string") or vim.trim(text):sub(1, 1) == "{"
end

--- Tells what the agent says along the way from its reply. The last text of a turn is
--- the reply, so a text is held back until the turn goes on after it.
local function messages()
  local held
  local M = {}
  function M.release(emit)
    if held and not is_reply(held) then
      emit(vim.trim(held))
    end
    held = nil
  end
  function M.add(text, emit)
    M.release(emit)
    held = text
  end
  --- The turn failed: there is no reply, unless the text is the error itself.
  function M.failed(err, emit)
    if held and vim.trim(held) == vim.trim(err) then
      held = nil
    end
    M.release(emit)
  end
  return M
end

-- A parser reads the event stream of one CLI. Only what the agent says is passed on,
-- as emit(text). Tool calls, tool results, reasoning and progress are other event types
-- and are dropped here, except that act(what) tells which kind of thing the agent does
-- now, see activity.lua, and act(nil) that it is over.
M.parsers = {}

--- `claude -p --output-format stream-json --verbose --include-partial-messages`. Without
--- the last flag there are no stream events, and nothing tells when the reply is written.
function M.parsers.claude()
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

--- `codex exec --json`
function M.parsers.codex()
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

--- Plain text: the whole stdout is the reply.
function M.parsers.text()
  local lines = {}
  return {
    line = function(line)
      lines[#lines + 1] = line
    end,
    finish = function()
      return table.concat(lines, "\n")
    end,
  }
end

function M.run(pconf, request, callbacks)
  local make = M.parsers[pconf.format or "text"]
  local cmd = type(pconf.cmd) == "function" and pconf.cmd(request) or pconf.cmd
  local state = { done = false }

  local function finish(err, text)
    if state.done then
      return
    end
    state.done = true
    if state.timer then
      state.timer:stop()
      state.timer:close()
    end
    vim.schedule(function()
      callbacks.on_done(err, text)
    end)
  end

  if not make then
    finish("unknown provider format: " .. tostring(pconf.format))
    return { cancel = function() end }
  end
  if type(cmd) ~= "table" or vim.fn.executable(cmd[1]) ~= 1 then
    finish("agent command not found: " .. tostring(type(cmd) == "table" and cmd[1] or cmd))
    return { cancel = function() end }
  end

  local parser = make()
  local pending, stderr = "", {}
  -- Not gated on state.done: the process can be gone before its last message is
  -- delivered, and on_done is scheduled after it.
  local function emit(text)
    vim.schedule(function()
      if not state.cancelled then
        callbacks.on_message(text)
      end
    end)
  end
  local doing
  local function act(what)
    if what == doing then
      return
    end
    doing = what
    vim.schedule(function()
      if not state.cancelled then
        callbacks.on_activity(what)
      end
    end)
  end
  local function feed(data)
    pending = pending .. data
    while true do
      local nl = pending:find("\n", 1, true)
      if not nl then
        break
      end
      local line = pending:sub(1, nl - 1)
      pending = pending:sub(nl + 1)
      if line ~= "" then
        parser.line(line, emit, act)
      end
    end
  end

  local ok, obj = pcall(vim.system, cmd, {
    cwd = request.cwd,
    stdin = true,
    text = true,
    env = pconf.env,
    stdout = function(_, data)
      if data then
        feed(data)
      end
    end,
    stderr = function(_, data)
      if data then
        stderr[#stderr + 1] = data
      end
    end,
  }, function(res)
    if pending ~= "" then
      parser.line(pending, emit, act)
    end
    local text, perr = parser.finish(emit)
    if state.cancelled then
      return
    end
    if perr then
      finish(perr)
    elseif res.code ~= 0 and not (text and vim.trim(text) ~= "") then
      local msg = vim.trim(table.concat(stderr))
      finish(string.format("agent exited with code %d%s", res.code, msg ~= "" and (": " .. util.truncate(msg, 400)) or ""))
    else
      finish(nil, text)
    end
  end)
  if not ok then
    finish("failed to start agent: " .. tostring(obj))
    return { cancel = function() end }
  end

  pcall(function()
    obj:write(request.prompt)
    obj:write(nil)
  end)

  local function kill()
    pcall(function()
      obj:kill("sigterm")
    end)
  end

  state.timer = vim.uv.new_timer()
  state.timer:start(pconf.timeout_ms or config.options.timeout_ms, 0, function()
    kill()
    finish("agent timed out")
  end)

  return {
    pid = obj.pid,
    cancel = function()
      state.cancelled = true
      kill()
      if not state.done then
        state.done = true
        state.timer:stop()
        state.timer:close()
      end
    end,
  }
end

return M
