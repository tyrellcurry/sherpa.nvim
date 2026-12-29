--- Parrot, an agent that nobody has. Its CLI prints one event per line, a word and a text with
--- a tab between them, and takes its model and its effort under names of its own.
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

local DOING = { file = "read", grep = "search" }

return {
  name = "Parrot",
  -- What keeps it read-only is here. Sherpa adds nothing but the two flags below.
  cmd = { root .. "/bin/parrot", "--look-only", "-" },
  model = { flags = { "--voice", "-v" }, values = { "grey", "macaw" } },
  effort = {
    flags = { "--pitch" },
    values = function(model)
      return model == "macaw" and { "low", "loud" } or { "low" }
    end,
  },
  parser = function()
    local reply, err
    return {
      line = function(line, emit, act)
        local event, text = line:match("^(%l+)\t(.*)$")
        if event == "squawk" then
          act(nil)
          emit(text)
        elseif event == "peck" then
          act(DOING[text] or "tool")
        elseif event == "egg" then
          reply = text
        elseif event == "fall" then
          err = text
        end
      end,
      finish = function()
        return reply, err
      end,
    }
  end,
}
