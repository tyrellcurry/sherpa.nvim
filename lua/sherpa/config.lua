local M = {}

M.defaults = {
  -- Name of the entry in `providers` used to talk to the agent, and which model and effort it
  -- uses. Without them the CLI decides. All three can be chosen before the first message too.
  provider = "claude",
  model = nil,
  effort = nil,
  providers = {
    -- Every CLI provider gets the prompt on stdin and must run read-only.
    claude = {
      format = "claude",
      cmd = {
        "claude",
        "-p",
        "--output-format",
        "stream-json",
        "--verbose",
        "--include-partial-messages",
        "--tools",
        "Read,Grep,Glob",
        "--permission-mode",
        "dontAsk",
        "--safe-mode",
        "--no-session-persistence",
      },
    },
    codex = {
      format = "codex",
      cmd = { "codex", "exec", "--sandbox", "read-only", "--json", "--skip-git-repo-check", "--ephemeral", "-" },
    },
    -- In-process deterministic provider. `script` is function(request) -> step.
    fake = { format = "fake" },
  },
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
