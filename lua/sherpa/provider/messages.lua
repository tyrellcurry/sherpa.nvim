local protocol = require("sherpa.protocol")

--- True for text that carries the JSON reply, which the session shows in its own way.
local function is_reply(text)
  local obj = protocol.parse(text)
  return (obj and type(obj.type) == "string") or vim.trim(text):sub(1, 1) == "{"
end

--- For parsers: tells what the agent says along the way from its reply. The last text of a
--- turn is the reply, so a text is held back until the turn goes on after it.
return function()
  local held
  local M = {}
  --- The turn goes on, so what was held back is not the reply.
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
