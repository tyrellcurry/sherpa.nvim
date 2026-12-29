--- Runs the agent turns, and is what other plugins register their adapters with. See
--- |sherpa-adapter|: only `register` and `messages` are meant for them.
local config = require("sherpa.config")
local registry = require("sherpa.provider.registry")
local settings = require("sherpa.settings")

local M = {}

M.register = registry.register
M.messages = require("sherpa.provider.messages")

--- Run one agent turn.
--- request: { kind, prompt, cwd, session, extra }. The session has the provider, the model and
--- the effort to use in `agent`. The adapter gets the last two as `model` and `effort`.
--- callbacks: on_message(text) for what the agent says before its reply, never for
--- tool calls or progress, on_activity(what) for the kind of thing it does now, see
--- activity.lua, or nil when that is over, and on_done(err, text)
---
--- An adapter can call them at any time, also at once or in a callback of vim.uv. This is
--- where what the session relies on is made sure: they come after this returned, in order,
--- on_done once at most and nothing after it, nothing at all after cancel(), and a turn that
--- takes too long fails.
--- @return { cancel: fun(), pid: integer|nil }
function M.run(request, callbacks)
  local sel = request.session.agent
  local opts, adapter = registry.get(sel.provider)
  local cancelled, over, handle, timer = false, false, nil, nil

  local function later(fn, ...)
    local args, n = { ... }, select("#", ...)
    vim.schedule(function()
      if not cancelled then
        fn(unpack(args, 1, n))
      end
    end)
  end
  local function close()
    over = true
    if timer then
      timer:stop()
      timer:close()
      timer = nil
    end
  end
  local function kill()
    if type(handle) == "table" and handle.cancel then
      pcall(handle.cancel)
    end
  end

  local safe = {
    on_message = function(text)
      if not over and type(text) == "string" then
        later(callbacks.on_message, text)
      end
    end,
    on_activity = function(what)
      if not over then
        later(callbacks.on_activity, what)
      end
    end,
    on_done = function(err, text)
      if not over then
        close()
        later(callbacks.on_done, err and tostring(err) or nil, text)
      end
    end,
  }

  local result = {
    cancel = function()
      if not cancelled then
        cancelled = true
        if not over then
          close()
          kill()
        end
      end
    end,
  }
  if not opts then
    safe.on_done("unknown provider: " .. tostring(sel.provider))
    return result
  elseif not adapter then
    safe.on_done("unknown provider format: " .. tostring(opts.format))
    return result
  end

  request = vim.tbl_extend("force", request, {
    model = settings.valid(sel.model) and sel.model or nil,
    effort = settings.valid(sel.effort) and sel.effort or nil,
  })
  timer = assert(vim.uv.new_timer())
  timer:start(opts.timeout_ms or config.options.timeout_ms, 0, vim.schedule_wrap(function()
    if not over then
      safe.on_done("agent timed out")
      kill()
    end
  end))
  local ok, res = pcall(function()
    if adapter.run then
      return adapter.run(request, safe, opts)
    end
    return require("sherpa.provider.cli").run(adapter.parser(), settings.command(sel, request, opts), request, safe, opts)
  end)
  if ok then
    handle = res
    result.pid = type(res) == "table" and res.pid or nil
  else
    safe.on_done("the agent could not be started: " .. tostring(res))
  end
  return result
end

return M
