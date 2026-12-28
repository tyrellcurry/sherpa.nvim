local config = require("sherpa.config")
local settings = require("sherpa.settings")

local M = {}

--- Run one agent turn.
--- request: { kind, prompt, cwd, session, extra }. The session has the provider, the model and
--- the effort to use in `agent`.
--- callbacks: on_message(text) for what the agent says before its reply, never for
--- tool calls or progress, on_activity(what) for the kind of thing it does now, see
--- activity.lua, or nil when that is over, and on_done(err, text)
--- @return { cancel: fun() }
function M.run(request, callbacks)
  local sel = request.session.agent
  local name = sel.provider
  local pconf = config.options.providers[name]
  if not pconf then
    vim.schedule(function()
      callbacks.on_done("unknown provider: " .. tostring(name))
    end)
    return { cancel = function() end }
  end
  if pconf.format == "fake" then
    return require("sherpa.provider.fake").run(pconf, request, callbacks)
  end
  pconf = vim.tbl_extend("force", pconf, { cmd = settings.command(sel, request) })
  return require("sherpa.provider.cli").run(pconf, request, callbacks)
end

return M
