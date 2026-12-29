--- Runs the command of a provider: the prompt goes to its stdin, and a parser reads its stdout.
local util = require("sherpa.util")

local M = {}

--- @param parser table { line = fun(line, emit, act), finish = fun(emit): text, err }. Only what
--- the agent says is passed on, as emit(text). Tool calls, tool results, reasoning and progress
--- are dropped by the parser, except that act(what) tells which kind of thing the agent does
--- now, see activity.lua, and act(nil) that it is over.
--- @param callbacks table see init.lua, which also has the timeout
--- @return { cancel: fun(), pid: integer }|nil
function M.run(parser, cmd, request, callbacks, opts)
  if type(cmd) ~= "table" or vim.fn.executable(cmd[1]) ~= 1 then
    return callbacks.on_done("agent command not found: " .. tostring(type(cmd) == "table" and cmd[1] or cmd))
  end

  local emit = callbacks.on_message
  local doing
  local function act(what)
    if what ~= doing then
      doing = what
      callbacks.on_activity(what)
    end
  end

  local obj
  local function kill()
    pcall(function()
      obj:kill("sigterm")
    end)
  end
  --- A parser that throws would do it again for every line, in a place where nobody sees it.
  local function guard(fn, ...)
    local ok, a, b = pcall(fn, ...)
    if not ok then
      callbacks.on_done("the output of the agent could not be read: " .. tostring(a))
      kill()
    end
    return ok, a, b
  end

  local pending, stderr = "", {}
  local function feed(data)
    pending = pending .. data
    while true do
      local nl = pending:find("\n", 1, true)
      if not nl then
        break
      end
      local line = pending:sub(1, nl - 1)
      pending = pending:sub(nl + 1)
      if line ~= "" and not guard(parser.line, line, emit, act) then
        pending = ""
      end
    end
  end

  local ok, err = pcall(function()
    obj = vim.system(cmd, {
      cwd = request.cwd,
      stdin = true,
      text = true,
      env = opts.env,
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
      if pending ~= "" and not guard(parser.line, pending, emit, act) then
        return
      end
      local read, text, perr = guard(parser.finish, emit)
      if not read then
        return
      elseif perr then
        callbacks.on_done(perr)
      elseif res.code ~= 0 and not (type(text) == "string" and vim.trim(text) ~= "") then
        local msg = vim.trim(table.concat(stderr))
        callbacks.on_done(string.format("agent exited with code %d%s", res.code, msg ~= "" and (": " .. util.truncate(msg, 400)) or ""))
      else
        callbacks.on_done(nil, text)
      end
    end)
  end)
  if not ok then
    return callbacks.on_done("failed to start agent: " .. tostring(err))
  end

  pcall(function()
    obj:write(request.prompt)
    obj:write(nil)
  end)
  return { pid = obj.pid, cancel = kill }
end

return M
