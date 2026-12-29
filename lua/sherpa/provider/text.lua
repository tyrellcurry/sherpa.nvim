--- Plain text: the whole stdout is the reply. It has no command, so it is only the `format` of
--- a provider that the user configures.
return {
  parser = function()
    local lines = {}
    return {
      line = function(line)
        lines[#lines + 1] = line
      end,
      finish = function()
        return table.concat(lines, "\n")
      end,
    }
  end,
}
