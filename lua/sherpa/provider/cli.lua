local config = require("sherpa.config")
local util = require("sherpa.util")

local M = {}

local function str(v)
  return type(v) == "string" and v or nil
end

local function describe_tool(name, input, cwd)
  input = type(input) == "table" and input or {}
  local path = str(input.file_path) or str(input.path)
  local shown = path and util.rel(cwd, util.realpath(path)) or nil
  if name == "Read" then
    return { text = "Read " .. (shown or "?"), file = path }
  elseif name == "Grep" then
    return { text = string.format("Grep %s%s", str(input.pattern) or "?", shown and (" in " .. shown) or "") }
  elseif name == "Glob" then
    return { text = "Glob " .. (str(input.pattern) or "?") }
  end
  return { text = tostring(name) }
end

local function looks_like_payload(text)
  local t = vim.trim(text)
  return t:sub(1, 1) == "{" or t:sub(1, 3) == "```"
end

local function first_line(text)
  return util.truncate(vim.split(vim.trim(text), "\n", { plain = true })[1], 160)
end

M.parsers = {}

--- `claude -p --output-format stream-json --verbose`
function M.parsers.claude(cwd)
  local final, last_text, err
  return {
    line = function(line, emit)
      local ok, ev = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
      if not ok or type(ev) ~= "table" then
        return
      end
      if ev.type == "assistant" and type(ev.message) == "table" and type(ev.message.content) == "table" then
        for _, c in ipairs(ev.message.content) do
          if c.type == "tool_use" then
            emit(describe_tool(c.name, c.input, cwd))
          elseif c.type == "text" and str(c.text) then
            last_text = c.text
            if not looks_like_payload(c.text) then
              emit({ text = first_line(c.text) })
            end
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
    finish = function()
      return final or last_text, err
    end,
  }
end

--- `codex exec --json`
function M.parsers.codex()
  local last_text, err
  return {
    line = function(line, emit)
      local ok, ev = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
      if not ok or type(ev) ~= "table" then
        return
      end
      local item = type(ev.item) == "table" and ev.item or nil
      if ev.type == "item.started" and item and item.type == "command_execution" then
        emit({ text = "$ " .. util.truncate(str(item.command) or "?", 160) })
      elseif ev.type == "item.completed" and item and item.type == "agent_message" and str(item.text) then
        last_text = item.text
        if not looks_like_payload(item.text) then
          emit({ text = first_line(item.text) })
        end
      elseif ev.type == "error" or ev.type == "turn.failed" then
        err = str(ev.message) or (type(ev.error) == "table" and str(ev.error.message)) or "agent reported an error"
      end
    end,
    finish = function()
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

  local parser = make(request.cwd)
  local pending, stderr = "", {}
  local function emit(activity)
    vim.schedule(function()
      if not state.done then
        callbacks.on_activity(activity)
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
        parser.line(line, emit)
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
      parser.line(pending, emit)
    end
    local text, perr = parser.finish()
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
