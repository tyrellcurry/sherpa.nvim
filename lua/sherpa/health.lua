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

  local name = config.options.provider
  local p = config.options.providers[name]
  if not p then
    h.error("provider '" .. tostring(name) .. "' is not defined in providers")
  elseif p.format == "fake" then
    h.ok("provider: fake (in-process demo, no agent is called)")
  else
    local cmd = type(p.cmd) == "table" and p.cmd[1] or nil
    if cmd and vim.fn.executable(cmd) == 1 then
      h.ok(string.format("provider: %s (%s)", name, vim.fn.exepath(cmd)))
    elseif cmd then
      h.error(string.format("provider %s: command '%s' is not executable", name, cmd))
    else
      h.info("provider " .. name .. " builds its command with a function")
    end
  end

  local skipped = require("sherpa").skipped_mappings
  if #skipped > 0 then
    h.warn("default mappings skipped because the keys are already mapped: " .. table.concat(skipped, ", "))
  elseif config.options.mappings then
    h.ok("mappings under " .. tostring(config.options.mappings.prefix))
  else
    h.info("default mappings are disabled")
  end
end

return M
