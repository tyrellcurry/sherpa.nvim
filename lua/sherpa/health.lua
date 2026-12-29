local M = {}

function M.check()
  local h = vim.health
  local config = require("sherpa.config")
  h.start("sherpa.nvim")
  if vim.fn.has("nvim-0.10") == 1 then
    h.ok("Neovim " .. tostring(vim.version()))
  else
    h.error("Neovim 0.10 or newer is required")
  end

  local settings = require("sherpa.settings")
  local saved, why = settings.saved()
  if why then
    h.warn("the saved default is not used: " .. why)
  end
  local sel = settings.resolve()
  local p, adapter = require("sherpa.provider.registry").get(sel.provider)
  if not p then
    h.error("provider '" .. tostring(sel.provider) .. "' is not registered, and not defined in providers")
  elseif not adapter then
    h.error(string.format("provider %s: no adapter is registered for its format '%s'", sel.provider, p.format))
  elseif p.format == "fake" then
    h.ok("provider: fake (in-process demo, no agent is called)")
  else
    local cmd = type(p.cmd) == "table" and p.cmd[1] or nil
    if adapter.run and not cmd then
      h.ok("provider: " .. sel.provider .. " (runs without a command)")
    elseif not cmd then
      h.info("provider " .. sel.provider .. " builds its command with a function")
    elseif settings.missing(sel.provider) then
      h.error(string.format("provider %s: command '%s' is not executable", sel.provider, cmd))
    else
      h.ok(string.format("provider: %s (%s)", sel.provider, vim.fn.exepath(cmd)))
    end
    h.info("new sessions use " .. settings.describe(sel) .. (saved and ", the default saved in " .. settings.path() or ", from setup()"))
  end

  local keys = require("sherpa.keys")
  local taken, shadowed = keys.conflicts()
  if #taken > 0 then
    h.warn("default mappings skipped because the keys are already mapped: " .. table.concat(taken, ", "))
  elseif config.options.mappings then
    h.ok("mappings under " .. tostring(config.options.mappings.prefix))
  else
    h.info("default mappings are disabled")
  end
  if #shadowed > 0 then
    h.warn("some buffers have a mapping of their own on a Sherpa key: " .. table.concat(shadowed, ", "))
  end
end

return M
