local M = {}

M.defaults = {
  -- Name of the provider used to talk to the agent, and which model and effort it
  -- uses. Without them the CLI decides. All three can be changed in a session too.
  provider = "claude",
  model = nil,
  effort = nil,
  -- Changes to the providers that adapters bring, by name, and others that use the adapter in
  -- `format`. See provider/registry.lua. Every one of them must run read-only.
  providers = {},
  timeout_ms = 300000,
  -- Jump to a new proposal when you have not moved since asking for it.
  follow = true,
  -- Write the buffer after accepting, unless it already had unsaved changes.
  write_on_accept = true,
  -- "right" is a full height sidebar. "bottom" is the older layout, which uses
  -- height and plan_width instead of width.
  panel = { position = "right", width = 56, height = 14, plan_width = 48 },
  context = { max_transcript = 30, max_entry_chars = 2000, max_unsaved_lines = 400, max_selection_lines = 200 },
  -- Set to false to define no mappings. Existing mappings are never replaced.
  mappings = { prefix = "<leader>s" },
}

M.options = vim.deepcopy(M.defaults)

function M.setup(opts)
  M.options = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts or {})
  return M.options
end

return M
