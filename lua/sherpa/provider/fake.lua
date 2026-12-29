--- Deterministic in-process provider used by tests and by the token-free demo.
--- A script is function(request) -> { messages = { string... }, activity = string,
--- response = table|string, error = string, delay = ms, hang = boolean }.
return {
  name = "Demo",
  run = function(request, callbacks, opts)
    local script = opts.script or require("sherpa.provider.demo")
    local ok, step = pcall(script, request)
    if not ok then
      step = { error = "fake script failed: " .. tostring(step) }
    end
    step = step or {}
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
      if step.error then
        callbacks.on_done(step.error)
      elseif type(step.response) == "table" then
        callbacks.on_done(nil, vim.json.encode(step.response))
      else
        callbacks.on_done(nil, step.response)
      end
    end, step.delay or opts.delay or 0)
  end,
}
