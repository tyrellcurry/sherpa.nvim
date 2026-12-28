--- Deterministic in-process provider used by tests and by the token-free demo.
--- A script is function(request) -> { messages = { string... }, activity = string,
--- response = table|string, error = string, delay = ms, hang = boolean }.
local M = {}

function M.run(pconf, request, callbacks)
  local script = pconf.script or require("sherpa.provider.demo")
  local cancelled = false
  local ok, step = pcall(script, request)
  if not ok then
    step = { error = "fake script failed: " .. tostring(step) }
  end
  step = step or {}
  local delay = step.delay or pconf.delay or 0

  vim.schedule(function()
    if cancelled then
      return
    end
    for _, text in ipairs(step.messages or {}) do
      callbacks.on_message(text)
    end
    if step.activity then
      callbacks.on_activity(step.activity)
    end
    if step.hang then
      return
    end
    vim.defer_fn(function()
      if cancelled then
        return
      end
      if step.error then
        callbacks.on_done(step.error)
      elseif type(step.response) == "table" then
        callbacks.on_done(nil, vim.json.encode(step.response))
      else
        callbacks.on_done(nil, step.response)
      end
    end, delay)
  end)

  return {
    cancel = function()
      cancelled = true
    end,
  }
end

return M
