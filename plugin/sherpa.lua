if vim.g.loaded_sherpa then
  return
end
vim.g.loaded_sherpa = true

vim.api.nvim_create_user_command("Sherpa", function(opts)
  require("sherpa").command(opts)
end, {
  nargs = "*",
  range = true,
  desc = "Sherpa AI pairing",
  complete = function(arglead, cmdline)
    return require("sherpa").complete(arglead, cmdline)
  end,
})

local group = vim.api.nvim_create_augroup("Sherpa", { clear = true })

-- Never leave an agent process behind.
vim.api.nvim_create_autocmd("VimLeavePre", {
  group = group,
  callback = function()
    local sherpa = package.loaded["sherpa"]
    if sherpa and sherpa.session then
      sherpa.session:cancel(true)
    end
  end,
})

-- Colorschemes clear highlight links, and the border accent is picked from them.
vim.api.nvim_create_autocmd("ColorScheme", {
  group = group,
  callback = function()
    if package.loaded["sherpa"] then
      require("sherpa").setup_highlights()
    end
    if package.loaded["sherpa.panel"] then
      require("sherpa.panel").paint()
    end
  end,
})
