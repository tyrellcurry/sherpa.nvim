# sherpa.nvim

Interactive AI pairing for Neovim, one reviewed change at a time.

Sherpa drives a local agent CLI (Claude Code or Codex) in read-only mode. The agent
plans, asks you before meaningful engineering choices, and proposes exactly one
logical change at a time as an inline diff. Nothing touches your buffers or your
disk until you explicitly accept. You can ask questions about any line or selection,
request a revision, edit the proposal yourself and get it reviewed, discard it, or
replan, and the agent keeps the whole conversation and every decision in view.

This is Prototype 1. It lives on the `prototype` branch.

## Requirements

- Neovim 0.10 or newer (developed and tested on 0.12.5). No plugin dependencies.
- One agent CLI on your `PATH`, already logged in:
  - `claude` (Claude Code), the default
  - `codex` (Codex CLI)
- Or no agent at all: the built-in `fake` provider runs a canned demo session.

## Install

### lazy.nvim

Add a spec file, for example `lua/plugins/sherpa.lua`:

```lua
return {
  {
    "tyrellcurry/sherpa.nvim",
    branch = "prototype",
    cmd = "Sherpa",
    keys = { { "<leader>a", mode = { "n", "x" }, desc = "Sherpa" } },
    opts = {},
  },
}
```

Then run `:Lazy sync` and restart Neovim. This spec works with
`defaults = { lazy = true }`: the plugin loads on `:Sherpa` or on the first
`<leader>a` key. `opts = {}` calls `require("sherpa").setup({})`.

To try it without spending tokens, use `opts = { provider = "fake" }`.

### Without a plugin manager

```sh
git clone --branch prototype https://github.com/tyrellcurry/sherpa.nvim \
  ~/.local/share/nvim/site/pack/sherpa/start/sherpa.nvim
```

and add `require("sherpa").setup({})` to your config.

Run `:checkhealth sherpa` to verify the provider and the mappings.

## Quick trial

1. Open Neovim in a project (the working directory is the session root).
2. `<leader>as` (or `:Sherpa start`), type a goal, press Enter.
3. The bottom panel opens: plan and state on the left, live agent activity and the
   conversation on the right. Your cursor stays where it was.
4. If the agent needs a decision it pauses. `<leader>ac` opens the options: press a
   number, or `c` to type your own answer.
5. Review the plan, then `<leader>aa` to accept it (or `<leader>ar` to revise it).
6. The first change appears as an inline diff: removed lines are highlighted, added
   lines are shown as virtual lines below them. The file is not modified yet.
7. Now choose:
   - `<leader>aa` accept: apply this change, then the agent prepares the next one
   - `<leader>aq` ask: about the current line, or about a visual selection
   - `<leader>ar` revise: describe what should be different
   - `<leader>ae` edit: change the proposal yourself, `:w` to submit it for review
   - `<leader>ad` discard, then `<leader>an` to regenerate or `<leader>ap` to replan
8. Repeat until the panel says `done`.

## Commands and mappings

Every action is a `:Sherpa` subcommand. `setup()` also maps them under a prefix
(default `<leader>a`). Keys that are already mapped are left alone and listed by
`:checkhealth sherpa`.

| Key          | Command                 | Action                                                        |
| ------------ | ----------------------- | ------------------------------------------------------------- |
| `<leader>as` | `:Sherpa start [goal]`  | Start a session                                               |
| `<leader>aa` | `:Sherpa accept`        | Accept the plan, or apply the change under review             |
| `<leader>aq` | `:Sherpa ask [text]`    | Ask about the current line, or the selection in visual mode   |
| `<leader>ar` | `:Sherpa revise [text]` | Request a revision of the plan or the change                  |
| `<leader>ae` | `:Sherpa edit`          | Edit the proposal by hand, `:w` submits it for an AI review   |
| `<leader>ad` | `:Sherpa discard`       | Drop the proposal or the plan, nothing is applied             |
| `<leader>ap` | `:Sherpa replan [why]`  | Replan the remaining work, finished steps are kept            |
| `<leader>an` | `:Sherpa next`          | Continue after a pause, a cancel, an error or a stale change  |
| `<leader>ac` | `:Sherpa decide [n]`    | Answer the pending decision                                   |
| `<leader>ax` | `:Sherpa cancel`        | Kill the running agent turn                                   |
| `<leader>af` | `:Sherpa goto`          | Jump to the change under review                               |
| `<leader>ab` | `:Sherpa back`          | Jump back to where you were                                   |
| `<leader>ao` | `:Sherpa follow [on\|off]` | Toggle follow mode                                         |
| `<leader>at` | `:Sherpa panel`         | Toggle the panel                                              |
|              | `:Sherpa stop`          | End the session                                               |
|              | `:Sherpa status`        | Print the session state                                       |

`:Sherpa ask` accepts a range, so `:'<,'>Sherpa ask why is this here?` works too.

In the activity panel, `<CR>` on a line that names a file opens that file in the
editor window and `q` hides the panel. In prompts, `<CR>` sends, `<C-j>` inserts a
newline, and `<Esc>` in normal mode cancels.

## How a session works

- **Plan first.** The agent reads the code and returns a short plan. No change is
  generated until you accept the plan.
- **Decision pauses.** Before a meaningful engineering choice (API shape, data
  model, dependency, behavior outside the goal) the agent returns a question with
  options instead of choosing. Your answer is recorded and sent with every later
  turn.
- **One change at a time.** A change is one file and one logical edit. There is no
  granularity setting and nothing is generated ahead of time: the next change is
  only requested after you act on the current one.
- **Explicit pause before applying.** The inline diff is drawn with extmarks. The
  buffer text is identical to what it was until you accept.
- **Ask.** Questions carry the file, the line or selection, and the change under
  review. Answers go to the activity panel and into the shared conversation, so
  follow-up questions and later changes see them.
- **Manual edit.** `:Sherpa edit` opens the full proposed file in a scratch buffer.
  Edit it with all of Vim, then `:w`. The preview updates to your version and the
  agent reviews it. The review is feedback only: you can accept your version,
  keep editing, ask for a revision, or discard.
- **Follow and explore.** With follow mode on, a new change is shown in your editor
  window only if you have not moved since you asked for it. If you moved, switched
  windows, or are not in normal mode, nothing moves and you get a notification;
  `:Sherpa goto` takes you there when you are ready and `:Sherpa back` returns you
  to the exact previous view. With follow mode off nothing ever moves by itself.

## Safety model

- The agent CLI is started read-only. The default `claude` command only enables
  the `Read`, `Grep` and `Glob` tools, and the default `codex` command uses the
  `read-only` sandbox. Sherpa never passes a flag that grants write access.
- The only code path that modifies a buffer or writes a file is accepting a change.
- A change is rejected before you see it if its path resolves outside the working
  directory (including through `..` or symlinks) or if its search text does not
  match the current buffer exactly once. The agent gets one automatic chance to
  correct it, then the session pauses.
- Stale changes are never applied. If the target buffer differs from the text the
  proposal was built on, the preview is hidden and accept is refused. Undo your
  edit to restore it, or `:Sherpa next` to regenerate against the new text.
- Unsaved work is protected. Proposals are computed against the buffer, not the
  file on disk, and unsaved buffers are sent to the agent as context. If a buffer
  already had unsaved changes when you accept, the change is applied to the buffer
  and the buffer is left unsaved for you to write. Otherwise the buffer is written
  after accepting (`write_on_accept = false` turns that off).
- Accepting is a single undo step.
- Cancelling kills the agent process, and output that arrives late is ignored.

## Configuration

Defaults:

```lua
require("sherpa").setup({
  provider = "claude",            -- "claude", "codex", "fake", or your own entry
  timeout_ms = 300000,            -- per agent turn
  follow = true,                  -- show new changes if you have not moved
  write_on_accept = true,         -- write after accept unless the buffer had unsaved changes
  panel = { height = 14, plan_width = 48 },
  mappings = { prefix = "<leader>a" },   -- false disables all mappings
})
```

### Providers

A provider is a command that receives the prompt on stdin, plus the name of an
output parser:

```lua
require("sherpa").setup({
  provider = "claude",
  providers = {
    claude = {
      format = "claude",   -- "claude" stream-json, "codex" JSONL, or "text"
      cmd = {
        "claude", "-p", "--output-format", "stream-json", "--verbose",
        "--tools", "Read,Grep,Glob", "--permission-mode", "dontAsk",
        "--safe-mode", "--no-session-persistence", "--model", "claude-fable-5-2",
      },
    },
  },
})
```

The default `claude` command uses `--safe-mode`, so your personal Claude Code
hooks, plugins and `CLAUDE.md` files do not affect Sherpa turns. Override `cmd` to
change the model or to drop that flag. If you write your own command, keep it
read-only: Sherpa relies on the CLI for that.

With `format = "text"` the whole stdout of the command is taken as the reply, which
is enough to wrap any other tool that can print one JSON object.

The `fake` provider runs in-process and deterministically. Without a `script` it
plays a canned demo that only ever proposes changes to `sherpa_demo/greet.lua`.
The test suite passes its own scripts.

## Tests

```sh
make test                       # 41 tests, isolated Neovim, no network, no agent
make test FILTER=safety         # only tests whose name contains "safety"
make smoke-claude               # real claude CLI on a temporary fixture (uses tokens)
make smoke-codex                # real codex CLI on a temporary fixture (uses tokens)
```

The test run ignores your Neovim config and uses temporary XDG directories.

## Limitations of this prototype

- One session at a time, one agent turn at a time, and sessions are not saved
  across Neovim restarts.
- A change edits or creates one file. Deleting and renaming files is not supported.
- Every turn is a fresh agent process that receives the shared context again, so
  turns take a few seconds to start and long sessions cost more tokens. The
  conversation sent to the agent is capped at the 30 most recent entries.
- Added lines in the preview are virtual text: no syntax highlighting, and long
  lines are cut at the window edge instead of wrapping.
- Read-only operation is enforced by the agent CLI flags, not by Sherpa itself.
  A custom provider command that grants write tools is not detected.
- The session root is the working directory at the time the session starts.
- Unsaved buffers longer than 400 lines are mentioned to the agent but not sent.
