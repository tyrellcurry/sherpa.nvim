<p align="center">
  <img src="assets/sherpa.webp" alt="Pixel art of two hikers with backpacks on a cliff under a windblown tree, looking at a coral sunset over misty mountains" width="820">
</p>

<h1 align="center" style="font-weight: 400">sherpa.nvim <span style="color:#FE6F6F;">▌</span></h1>

<p align="center">
  <strong>Interactive AI pairing for Neovim, one reviewed change at a time.</strong>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Neovim-0.10%2B-57A143?style=flat-square&logo=neovim&logoColor=white" alt="Neovim 0.10 or newer">
  <img src="https://img.shields.io/badge/Made%20with-Lua-2C2D72?style=flat-square&logo=lua&logoColor=white" alt="Made with Lua">
  <img src="https://img.shields.io/badge/Status-prototype-FE6F6F?style=flat-square" alt="Status: prototype">
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#quick-trial">Quick trial</a> ·
  <a href="#commands-and-mappings">Commands</a> ·
  <a href="#the-sidebar">The sidebar</a> ·
  <a href="#how-a-session-works">How it works</a> ·
  <a href="#migration">Migration</a>
</p>

---

Sherpa drives a local agent CLI (Claude Code or Codex) in read-only mode. You talk to it
in a chat next to your code. The agent plans, asks you before meaningful engineering
choices, and proposes exactly one logical change at a time, right in the file, as text that
you can edit. Nothing reaches your disk until you explicitly accept. Ask about any line or
selection, say what should be different, steer the agent while it works, change the proposal
yourself and get your version reviewed. The agent keeps the whole conversation and every
decision in view. When you are done, exit and keep what you accepted, or take it all back out.

Three keys do all of it: `<leader>ss` start, `<leader>sa` go on, `<leader>sq` exit. The rest is
writing in the Message box, which is a window that you move to like any other.

This is Prototype 1. It lives on the `prototype` branch. If you used it before the keys moved to
`<leader>s`, see [Migration](#migration).

## Requirements

**Neovim 0.10 or newer** is all that Sherpa itself needs. It uses nothing but the runtime
that comes with Neovim: no other plugin, no plugin manager, no `git`, no compiler. The test
suite passes on 0.10.0, 0.10.4, 0.11.7, 0.12.5 and 0.13.0 (macOS, arm64).

**An agent CLI** is needed for real work, one of these, on your `PATH` and already logged in.
It is the only program that Sherpa ever starts, and the only thing that uses the network:

- `claude` (Claude Code), the default
- `codex` (Codex CLI)
- or your own command, see [Providers](#providers)

You choose between them, the model and the effort in Sherpa itself, see
[Agent settings](#agent-settings). Without any, `provider = "fake"` runs a canned demo session
inside Neovim. It needs no CLI, no account and no network.

**Optional**, and never required: a plugin manager, `termguicolors` (there are colors for
256-color terminals too), a notification plugin (without one, messages are kept to one row
of the command line and Chat has the full text), and the completion plugins that Sherpa
switches off in its own prompts if you have them.

## Install

### lazy.nvim

Add a spec file, for example `lua/plugins/sherpa.lua`:

```lua
return {
  {
    "tyrellcurry/sherpa.nvim",
    branch = "prototype",
    cmd = "Sherpa",
    keys = { { "<leader>ss", "<Cmd>Sherpa start<CR>", desc = "Sherpa" } },
    opts = {},
  },
}
```

Then run `:Lazy sync` and restart Neovim. This spec works with
`defaults = { lazy = true }`: the plugin loads on `:Sherpa` or on `<leader>ss`. The other two
keys need no entry, because Sherpa maps them itself while a session is open. `opts = {}` calls
`require("sherpa").setup({})`.

To try it without spending tokens, use `opts = { provider = "fake" }`.

### Without a plugin manager

Neovim loads plugins from its package directory by itself. Put Sherpa there:

```sh
git clone --branch prototype https://github.com/tyrellcurry/sherpa.nvim \
  "${XDG_DATA_HOME:-$HOME/.local/share}/nvim/site/pack/sherpa/start/sherpa.nvim"
```

and add one line to `~/.config/nvim/init.lua`, which may be the only line in it:

```lua
require("sherpa").setup({})   -- or { provider = "fake" } for the demo
```

- `setup()` maps `<leader>ss` and takes your options. Without it `:Sherpa` starts a session with
  the defaults.
- The leader key of Neovim is a backslash unless you set `vim.g.mapleader`, so
  `<leader>ss` is `\ss`. Set the leader before the line above if you want another one.
- For `:help sherpa`, run this once:
  `:exe "helptags" stdpath("data") .. "/site/pack/sherpa/start/sherpa.nvim/doc"`
- Update with `git pull` in that directory. Delete the directory to uninstall.
- To load it only when you ask for it, clone into `pack/sherpa/opt/` instead of `start/` and
  put `vim.cmd.packadd("sherpa.nvim")` before `setup()`.

Run `:checkhealth sherpa` to verify the provider and the mappings.

## Quick trial

1. Open Neovim in a project (the working directory is the session root).
2. `<leader>ss`. The sidebar opens on the right: Chat, the Message box below it, and the
   Overview at the bottom. You are in the Message box, ready to type. No agent runs yet.
   `<Tab>` chooses the agent, the model and the effort if you do not want the defaults of your
   CLI.
3. Type a goal and press Enter. The agent works on a plan, and a moving bar under the last
   message says what it is doing. The Message box stays where it is, empty and in Normal mode:
   press `i` to write more, or `<C-w>h` to go to your code.
4. If the agent needs a decision it pauses. `<leader>sa` opens the options: press a number, or
   `c` to type your own answer. You can also just say it in the chat.
5. Review the plan, then `<leader>sa` to accept it. To ask about it, or to say what should be
   different, write in the Message box.
6. The first change is now in the file, not on the disk: green lines are added, red ones are
   removed. Then:
   - `<leader>sa` accepts it, and the agent prepares the next one
   - write in the Message box to ask about it, or for something different. To ask about certain
     lines, select them and type `:Sherpa chat`
   - or edit the text like any other. Your lines turn orange, `<leader>sa` sends them to the
     agent for a review, and once more accepts your version
7. Repeat until every task has its changes. The agent then does the Final Review by itself, and
   the sidebar says `done` when it passes.
8. `<leader>sq` ends the session. It asks first: Cancel, Save & Exit to keep what you accepted,
   or Nuke to take the accepted changes back out. Either way the sidebar closes and you are back
   in your code.

The Overview always says what `<leader>sa` does right now.

## Commands and mappings

There are three default keys, under one prefix. Every action is also a `:Sherpa` subcommand.

| Key          | Command                | Action                                                          |
| ------------ | ---------------------- | --------------------------------------------------------------- |
| `<leader>ss` | `:Sherpa start [goal]` | Start a session                                                 |
| `<leader>sa` | `:Sherpa accept`       | Do what the Overview says is next: accept the plan or the change, send your edits for review, answer a decision, or continue after a pause |
| `<leader>sq` | `:Sherpa exit`         | End the session, after a dialog (Cancel, Save & Exit, Nuke)     |

Only `<leader>ss` is mapped all the time. The other two exist while a session is open and are gone
after it. In a session that is open `<leader>ss` leaves the focus where it is, and only shows the
sidebar again if you hid it. A key that you have mapped yourself is never replaced or removed: the
sidebar then shows the command instead of the key, and `:checkhealth sherpa` lists it, also
when only one buffer has such a mapping. `mappings = { prefix = "<leader>x" }` moves all three, and
`mappings = false` maps nothing.

Commands without a default key:

| Command                         | Action                                                    |
| ------------------------------- | --------------------------------------------------------- |
| `:[range]Sherpa chat [text]`    | Go to the Message box to write about the current line or the range, or send the text at once |
| `:Sherpa next_chunk`            | Go to the next chunk of the change under review           |
| `:Sherpa prev_chunk`            | Go to the previous chunk                                  |
| `:Sherpa discard`               | Drop the change or the plan, nothing is applied           |
| `:Sherpa cancel`                | Kill the running agent turn                               |
| `:Sherpa revise [text]`         | Have the plan or the change revised, without the agent deciding whether you asked a question |
| `:Sherpa decide [n]`            | Answer the pending decision                               |
| `:Sherpa next`                  | Continue after a pause                                    |
| `:Sherpa replan [why]`          | Replan the remaining work, finished steps are kept        |
| `:Sherpa goto`                  | Jump to the change under review                           |
| `:Sherpa back`                  | Jump back to where you were                               |
| `:Sherpa follow [on\|off]`      | Toggle follow mode                                        |
| `:Sherpa activity`              | Move into the Chat panel, or back to the code            |
| `:Sherpa panel`                 | Show or hide the sidebar                                  |
| `:Sherpa exit keep`             | End the session without the dialog, keep accepted changes |
| `:Sherpa exit nuke`             | End the session without the dialog, revert accepted changes |
| `:Sherpa stop`                  | End the session at once, accepted changes stay as they are |
| `:Sherpa`                       | Start a session, or show or hide the sidebar of the running one |
| `:Sherpa status`                | Print the session state                                   |

Map any of these yourself if you want a key for it, for example
`vim.keymap.set("n", "]s", "<Cmd>Sherpa next_chunk<CR>")`.

### The Message box

The box is between Chat and the Overview for as long as the session is open: after you send, while
the agent works, and while you review. It grows with its text up to eight rows and then scrolls.

```
 ╭─ Message ──────────────────────────────────────────╮
 │ Ask or change it                                   │
 │                                                    │
 │                                                    │
 ╰────────────────────────────────────────────────────╯
```

It is an ordinary window with an ordinary buffer. Move there with your window keys and press `i`.
Normal, Insert and Visual mode, motions, registers, undo and your own mappings work as in any
other buffer. `<Esc>` only goes to Normal mode. A few keys are its own:

| Key                  | Mode           | Action                                             |
| -------------------- | -------------- | -------------------------------------------------- |
| `<CR>`               | Insert, Normal | Send. You stay in the box, in Normal mode          |
| `<C-j>`              | Insert         | New line                                           |
| `<C-p>`, `<C-n>`     | Insert         | Earlier and later messages of this session         |
| `<Tab>`              | Insert, Normal | Agent settings, only before the first message      |

Your draft and the cursor in it stay as they are when you go to another window, when a reply
arrives, and when you hide the sidebar. Only sending it, or the end of the session, empties the
box. If you close its window with `:q`, `:Sherpa chat` brings it back with the draft.

What you write in the box has no lines of your code attached. To attach some, select them and type
`:Sherpa chat`, so that the command line has `:'<,'>Sherpa chat`. Without a selection it is about
the line with the cursor. The title of the box then says so, for example `calc.lua:3-5`, and a
selection stays with the draft until you select something else. `:'<,'>Sherpa chat why is this
here?` sends the question at once. For a key of your own:

```lua
vim.keymap.set({ "n", "x" }, "<leader>sv", ":Sherpa chat<CR>", { desc = "Sherpa: ask about this" })
```

In dialogs the title and the keys are in the line of the border, in the colors your theme has
for them and on the background of the dialog. Define `SherpaFloatBorder`,
`SherpaFloatTitle` or `SherpaFloatKey` to choose others. Completion menus and ghost text are
switched off in the Message box and in Sherpa prompts (blink.cmp, nvim-cmp, mini.completion,
Copilot and built-in completion). Your completion setup is untouched everywhere else.

### Agent settings

`<Tab>` in the Message box of a new session opens a small dialog: provider, model and effort. `j`
and `k` move, Enter changes a row, and `<Esc>` is "save and exit": it goes back to your draft,
with the cursor where it was. What you choose counts at once. After the first message the agent
of a session does not change, so there is no key and no command for it any more. The title of the
Overview shows what is used.

- **CLI default** passes no flag at all: the model and the effort are what your CLI is logged in
  and configured with. That is what Sherpa starts with.
- For Claude Code the models are the aliases `opus`, `sonnet`, `haiku` and `fable`, which stand
  for the latest version of each. For Codex they come from the list that the CLI keeps in
  `$CODEX_HOME` (`~/.codex`), with the efforts that each model takes. `Other model ID…` takes
  any other one.
- A provider whose CLI is not on your `PATH` is marked. You can still write your goal, and
  nothing is lost when it cannot be sent yet.
- **Set as default** is off until you turn it on. Then every new session in every project
  starts with this selection. Otherwise it is for this session only. The default is in
  `stdpath("state")/sherpa/settings.json` (`~/.local/state/nvim/sherpa/settings.json`), wins over
  `setup()`, and holds nothing but those three names. Turn the row off again, or delete the file,
  to go back to your options. Sherpa never reads or stores a login or a key.

## The sidebar

The sidebar is three ordinary windows in a full height split on the right. From the
top down:

- **Chat**: the conversation between `You` and the `Agent`: goals, plans, questions,
  answers, decisions, proposals and errors. What you type is logged as you typed it, and
  every other decision or command is one short `You` entry, such as "Accepted the plan."
  or "Cancelled the agent." Moving around is not logged. Each task starts with a header
  and a thin rule. It scrolls, and it has the height that the other two leave.
- **Message**: the box you write in, see [The Message box](#the-message-box). Blank rows
  keep its border apart from Chat and from the Overview.
- **Overview**: the lower 40 percent, whatever is in it. All guidance on what to do next
  is here and not in Chat:
  - **Planned Tasks**: the whole scope as short numbered tasks, with `✓` for done, `▶`
    for the current one and `○` for the rest, and the step you are on.
  - **Commands**: the keys that apply right now, and exactly what each one does.
  - **Status**: always at the bottom, in a rule like the ones of the titles, for example `Status
    ● planning (22s)` while the agent works or `Status  ■ waiting for you: review the plan` when
    it is your turn. A file that changed on disk, a refused Nuke, a question of the agent and
    explore mode are noted right above it.

There is one blank row under the titles of Chat and the Overview and one below Chat. Text
scrolls away below them and never touches a border. When the empty line between two
messages would end up next to one of them, Chat scrolls on by a row, so that the gap does
not double.

While the agent works, a bar moves under the last message, with what it is doing now:

```
─ Chat ─────────────────────────────────────────────────

 You
   Goal: Move the migration banner found in Insights
   below the view heading

 Agent
   Got it. Planning how to move the migration banner.

   ||||||||||||  Reading project files
```

A group of lit ticks runs across the muted ones for as long as the turn takes. It is not a
percentage. The text comes from the events of the agent CLI: reading, searching, running a
command, or drafting the reply, and between those what the turn is for, such as
"Working on the plan" or "Reviewing changes". It has no file names or commands in it, and
stays for about a second at least so that you can read it.

The bar is not part of the log: nothing is added to it, and it goes away when the turn
ends, fails or is cancelled, and when the session ends. If you scrolled back, your view
does not move for it. Define `SherpaLoading` and `SherpaLoadingMuted` to choose its
colors; they are `Title` and `NonText` of your theme.

While a proposed plan waits for you, the list starts with task 0:

```
─ Overview ─ Claude Code · CLI defaults ────────────────

  Planned Tasks
  ○ 0. Plan, waiting for your approval
  ○ 1. Move migration banner
  ○ 2. Update tests
  ○ 3. Final Review

  Commands
  <leader>sa accept the plan  i write  <CR> send
  <leader>sq exit

─ Status  ■ waiting for you: review the plan ───────────
```

Every action and every turn ends with one short Agent message that says what came of
it, and whether that is only proposed or already in your file:

```
 Agent
   Proposed, not applied yet: Drop the old banner slot
   (src/insights/Insights.tsx:4)
   The banner no longer renders above the heading.

 Agent
   Applied and saved: Drop the old banner slot
   (src/insights/Insights.tsx)

 Agent
   Final Review passed: The banner sits below the
   heading on every insights page.
   Not verified: the test suite; the page in a browser.
   3 changes applied in 2 files.
```

Chat is dialogue only. File reads, searches, commands and other tool calls are left out for
every provider, by the type of the event and not by its text. So is a message that only
announces them ("Let me check the tests."). Everything else the agent says is shown in full,
also when it names files or code, but not twice in one turn. What the agent is busy with, and
for how long, is in Status.

Code the agent puts in backticks is drawn as code: `` `lua/banner.lua` `` in the accent
color of your theme on a faint fill, and fenced blocks on a fill of their own with
their indentation kept. Only the code text is filled, also when it wraps: no
indentation, empty lines or blank ends of rows. The same goes for a selection: the
indentation of a message and the breaks of a wrapped line are only drawn, so they are neither
highlighted nor yanked. The backticks themselves are hidden. Backticks without a
partner and escaped ones stay as they are, and so does everything you type. The agent
still gets the raw text in later turns. Define `SherpaCode` or `SherpaCodeBlock` to
choose the look yourself.

A new goal is acknowledged at once, for example "Got it. Planning how to move the
migration banner." Sherpa writes that line itself from the wording of the goal,
without an agent call, and says only "Got it. Working on a plan." when the goal has no
short form that is sure to read well. The agent always gets the goal exactly as you typed it.

Task 0 goes away as soon as you accept the plan. Chat
has the plan summary as a message and does not repeat the tasks.

The section you are in has its border in an accent color of your colorscheme. For Chat and the
Overview that is a heavy title rule, rule of Status and left edge, and for the Message box the
whole box. It goes back to the normal separator color when you leave. Sherpa uses the first of
`Title`, `Special`, `Function`, `DiagnosticInfo`, `Identifier` and `Statement` that looks
different from your separators and your text, and picks again when you switch themes. Define the
highlight groups `SherpaBorderFocus` or `SherpaBorder` to choose yourself. Only options of the
sidebar windows are set; your colorscheme groups, your global options and your code windows are
not touched.

Focus and scrolling work the way windows always do: `<C-w>l` from the code, `<C-w>j` and `<C-w>k`
between Chat, the Message box and the Overview, your own window mappings, the mouse, or `:Sherpa
activity` for Chat. In Normal mode `<C-j>` and `<C-k>` also go to the section below and above,
unless you have mapped these keys yourself, and then yours are used. Long replies wrap at words
and, for long paths, after a slash. `q` in Chat or the Overview, or `:Sherpa activity` in Chat,
takes you back to where you came from. `<CR>` on the line that says where a change is waiting
opens that file on the code side.

Chat and the Overview are read-only text that you can move through, select and yank as usual. `j`,
`k`, `<Down>` and `<Up>` go by one displayed row, also inside a line that wraps and with a
selection, and counts such as `5j` count displayed rows. Everything else is plain Neovim:
`v`, `V`, `<C-v>`, `y`, `yy`, `/` and the rest. A wrapped line is still one line of text,
so a yank has the reply as it was written, without breaks or padding in it, and searching
a path works. After an operator `j` and `k` take whole lines, so `yj` yanks two whole
lines and not two rows.

Every new Agent message is shown when it arrives, wherever Chat is scrolled to and also when
your cursor is in it: the whole message if it fits, or else its end. The focus stays where it
is. After that you can scroll back and read on; the loading bar and the clock in Status never
move your view. While you select, yank, search or type a command in Chat, a new message
waits until you are done, and the title shows `new below (G)`.

Other entries, such as your own and warnings, are followed only while the cursor is on the last
line. If you scrolled back they are added without moving your view, with the same note in the
title; go to the end to follow again. The list in the Overview also waits with its changes
until a selection there is over.

Resize the sidebar like any window (`<C-w><`, `<C-w>>`, the mouse). The text adapts to the width,
and the width is remembered when you hide and show the sidebar. The heights are set again
whenever the size changes: 40 percent for the Overview, the rows of its text for the Message box,
and the rest for Chat. Your place in the log and the focused window stay as they were. The
content adapts to the Overview and not the other way round. When it does not fit, the list shows
only the tasks around the current one, then the blank rows and the headings go, so the current
task, the commands and Status stay visible. A plan that waits for your approval is always listed
whole: a long one scrolls, with the commands and Status pinned below it. A very short terminal
gives the Overview a few more rows, and drops the space around Status, the blank row under the
title and the bottom border of the Message box.
`panel = { position = "bottom" }` brings back the older layout under the code.

## How a session works

- **Plan first.** The agent reads the code and returns a short plan that shows the full
  scope. No change is generated until you accept the plan.
- **Grouped tasks.** There is one task per distinct area, such as "Move migration
  banner", and not one per file, edit or assertion. All test work is one "Update tests"
  task. Work that the code already has is not planned again. The agent is told to group
  this way, and Sherpa itself merges separate test tasks and repeated ones.
- **Final Review.** Sherpa ends every plan and every replan with exactly one Final
  Review. It starts when all tasks have their changes, also when none were needed. The
  agent gets the goal, the plan, your decisions and the diff of every applied change, and
  reads the files again. The outcome also says what was not verified, because the agent
  cannot run your tests or your app. Only a review that passes makes the session `done`.
  If it finds issues the session pauses: `<leader>sa` gets a proposal that fixes them,
  which you review like any other change, and then the review runs again.
- **Decision pauses.** Before a meaningful engineering choice (API shape, data
  model, dependency, behavior outside the goal) the agent returns a question with
  options instead of choosing. Your answer is recorded and sent with every later
  turn.
- **One change at a time.** A change is one file and one logical edit, with its own
  approval. A task may take several of them. There is no
  granularity setting and nothing is generated ahead of time: the next change is
  only requested after you act on the current one.
- **Editable proposals.** A change is put into the real buffer of its file, so syntax, LSP, your
  mappings, motions and undo work as always. Added lines are green with a `+`, removed lines
  are drawn above them in red with a `-`, and whatever you change yourself is orange, as you
  type. A badge in a corner without text says what `<leader>sa` does. There is no edit mode:
  the file on disk and its undo history have nothing of it until you accept.
- **Your edits.** They are noticed by themselves. `<leader>sa` first sends your version to the agent
  for a review, which is feedback only, and then accepts it. If you edit it further after the
  review, it needs another one. Undo back to the proposal and there is nothing to review.
- **Chat.** The Message box takes anything, at any time. A question is only answered. A clear
  request gets a new version of the change or of the plan, which is only proposed: nothing in
  the chat ever applies anything. If a request can be read in more than one way the agent asks
  back. You can answer a decision in words or by its number. Asking to drop something is
  confirmed by you first. A new version never replaces one that you edited while the agent was
  working on it.
- **Steering.** A message while the agent works stops it. It then does that work with your
  message in mind. If you only asked something, it answers and starts the work over by itself.
  Whatever the stopped turn still sends is ignored.
- **A new plan in the middle.** When you ask for more or for something else, the agent proposes
  a plan for the rest. Tasks that are done stay done. Discard it, and the plan and the change
  before it are back, with your edits.
- **Jump between chunks.** `:Sherpa next_chunk` and `prev_chunk` go through the chunks of the
  change, around the ends of the file. They scroll until the whole chunk is in view and say
  which one it is. From the sidebar they take you to the code. `<C-o>` goes back.
- **Exit.** `<leader>sq` opens a dialog with the number of accepted changes, a warning for work
  that would be lost, and three choices: Cancel, Save & Exit and Nuke. It starts on Cancel.
  `j`/`k` or Up/Down move the highlighted row, `<CR>` confirms it and `<Esc>` cancels. There are
  no shortcuts for the choices, and leaving the dialog in any other way cancels too. The row has
  the selection color of your theme (`PmenuSel` or `Visual`), or reversed colors if those are
  too close to the background. Define `SherpaSelection` to choose it yourself. Save & Exit ends
  the session and keeps every accepted change. Nuke ends it and takes the accepted changes back
  out. Both close the sidebar, its copies in other splits and tabs, and any open Sherpa prompt,
  and put the cursor back in the code window you came from. Cancel and a refused Nuke leave
  everything as it is. After the end, `:Sherpa` starts a new session and `:Sherpa panel` shows
  the log of the last one.
- **Follow and explore.** With follow mode on, a new change is shown in your code window if you
  have not moved there since you asked for it. The sidebar does not count: from Chat or the
  Overview the file comes up in the code window and the focus stays where it is. A dashboard or
  an empty window is always replaced. If you moved in your code, went to another file, or are
  typing in it, nothing moves and you get a notification; `<leader>sa` first shows you the
  change when you are ready, never applies it unseen, and `:Sherpa back` returns you to the
  exact previous view. With follow mode off nothing ever moves by itself.

## Safety model

- The agent CLI is started read-only. The default `claude` command only enables
  the `Read`, `Grep` and `Glob` tools, and the default `codex` command uses the
  `read-only` sandbox. Sherpa never passes a flag that grants write access.
- A file is only changed for good by accepting a change, or by Nuke taking accepted
  changes back out.
- A change is rejected before you see it if its path resolves outside the working
  directory (including through `..` or symlinks) or if its search text does not
  match the current buffer exactly once. The agent gets one automatic chance to
  correct it, then the session pauses.
- A file that changed on disk is never overwritten. `<leader>sa` then puts the change, with your
  edits, on top of the new text, still only as a proposal. Where the two overlap the agent makes
  a new one, and your version stays in Chat.
- Unsaved work is protected. Proposals are computed against the buffer, not the
  file on disk, and unsaved buffers are sent to the agent as context. If a buffer
  already had unsaved changes when you accept, the change is applied to the buffer
  and the buffer is left unsaved for you to write. Otherwise the buffer is written
  after accepting (`write_on_accept = false` turns that off).
- Accepting is a single undo step, on top of the undo history that the file had.
- Cancelling kills the agent process, and output that arrives late is ignored.
  Exiting does the same before anything else.

### Unaccepted text in a buffer

A change under review is in a real buffer, so it is fenced in:

- Writing that buffer is refused (`:w`, `:wa`, `:x`, a part of it, an autosave), with a message
  that says what to do instead. A copy in another file is yours to make.
- However the review ends, by discarding, replanning, stopping, exiting or quitting, the text of
  the file is restored exactly. That includes text that was unsaved before, the modified flag and
  the undo history, so undo cannot bring unaccepted text back.
- Quitting Neovim does not trip over a change that you did not touch. With edits of yours in it
  Neovim refuses, like with any unsaved buffer, and `:qa!` drops them.
- Discarding edits of yours asks first.
- After `:e!` or `:bdelete!` in the buffer the change with your edits is still there. `<leader>sa`
  puts it back.
- A reply of the agent never changes the text of a file while you type in it. It waits until you
  leave Insert mode.

### Exit and Nuke

- Save & Exit keeps accepted changes. Buffers that only hold accepted changes are saved.
  A buffer that also holds unsaved edits of yours is never written for you; a
  notification and the log name it.
- Once a session has ended, nothing it still had in flight can open the sidebar
  again, start a turn or write to the log of the next session.
- Nuke only uses the snapshots Sherpa took at each accept (the buffer text before
  and after). It never runs `git reset`, `git checkout` or any other git command,
  and it does not restore whole files from an old copy.
- Each accepted change is taken out with a three way merge against the current
  text, newest first, so repeated accepts in one file are all undone and edits you
  made elsewhere in the file stay, saved or unsaved, from before the session or
  during it.
- A file the session created is deleted only if nothing else was added to it, and
  directories it created are removed only if they are empty. A window that showed the file goes
  back to what it had before.
- Everything is checked first. If any file cannot be separated cleanly (you edited
  a line a session change also touches or sits next to, a file is gone, the
  file on disk and its buffer disagree) the whole Nuke is refused, nothing at
  all is changed, the reasons are listed, and the session keeps running. Fix them
  by hand, or use Save & Exit.

## Configuration

Defaults:

```lua
require("sherpa").setup({
  provider = "claude",            -- "claude", "codex", "fake", or your own entry
  model = nil,                    -- for example "opus". Without one your CLI decides
  effort = nil,                   -- for example "high". Without one your CLI decides
  timeout_ms = 300000,            -- per agent turn
  follow = true,                  -- show new changes if you have not moved in your code
  write_on_accept = true,         -- write after accept unless the buffer had unsaved changes
  panel = {
    position = "right",           -- "right" sidebar, or "bottom"
    width = 56,                   -- sidebar width, at most half the screen
    height = 14, plan_width = 48, -- only used by position = "bottom"
  },
  mappings = { prefix = "<leader>s" },   -- false disables all mappings
})
```

`provider`, `model` and `effort` are what a new session starts with, unless you have set a
default in the [agent settings](#agent-settings).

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
        "--include-partial-messages", "--tools", "Read,Grep,Glob", "--permission-mode", "dontAsk",
        "--safe-mode", "--no-session-persistence",
      },
    },
  },
})
```

The default `claude` command uses `--safe-mode`, so your personal Claude Code
hooks, plugins and `CLAUDE.md` files do not affect Sherpa turns. Override `cmd` to
drop that flag or to run a wrapper. If you write your own command, keep it
read-only: Sherpa relies on the CLI for that.

A model or an effort that is selected goes to the command as `--model` and `--effort`, in the
place of the ones that it has. Nothing else of your command is changed.

With `format = "text"` the whole stdout of the command is taken as the reply, which
is enough to wrap any other tool that can print one JSON object.

The `fake` provider runs in-process and deterministically. Without a `script` it
plays a canned demo that only ever proposes changes to `sherpa_demo/greet.lua`.
The test suite passes its own scripts.

## Tests

```sh
make test                       # 197 tests, isolated Neovim, no network, no agent
make test-vanilla               # only the check that Sherpa works as the only plugin
make test FILTER=safety         # only tests whose name contains "safety"
SPEC=sidebar make test          # only tests/sidebar_spec.lua
SPEC=reader SHARD=1/4 make test # the first of every four tests in it, to run parts side by side
make test NVIM=/path/to/nvim    # with another version of Neovim
make smoke-claude               # real claude CLI on a temporary fixture (uses tokens)
make smoke-codex                # real codex CLI on a temporary fixture (uses tokens)
```

The test run ignores your Neovim config and uses temporary XDG directories. It needs `make`,
a POSIX shell and Neovim, and no test framework.

`make test-vanilla` is part of `make test`. It copies Sherpa into the package directory of an
empty temporary home, starts a stock Neovim there in a terminal, and types real keys: the
default leader, the settings, a goal, a decision, the plan, questions, a revision, an edit by
hand, refused writes and quits, accept, Final Review, exit, Nuke and `:qa`. It checks the files
on disk at each step. That Neovim gets none of your environment, an empty `PATH` and the `fake`
provider, so no agent CLI can be started. The check fails if any package, script or Lua module
is loaded or available that is neither Neovim's own nor Sherpa's, if another process was
started, or if a message stops at a hit-enter prompt.

## Limitations of this prototype

- One session at a time, one agent turn at a time, and sessions are not saved
  across Neovim restarts.
- A change edits or creates one file. Deleting and renaming files is not supported.
- Every turn is a fresh agent process that receives the shared context again, so
  turns take a few seconds to start and long sessions cost more tokens. The
  conversation sent to the agent is capped at the 30 most recent entries.
- `:noautocmd write` skips everything that could refuse it, so it does write a change that is not
  accepted. Sherpa notices and says that the file changed on disk. A plugin that autosaves that way
  needs its `noautocmd` option turned off.
- A crash of Neovim leaves the text of a change under review in the swap file, like any text of a
  modified buffer.
- Undo during a review stops at the change as it was proposed. The older history of the file is back
  when the review ends.
- While a change is under review, whatever you type in its file is part of the change.
- Language servers and other plugins see the text of the change before it is accepted.
- Nuke is deliberately conservative. An edit of yours that touches or sits directly
  next to a line a session change wrote counts as a conflict and blocks it.
- Nuke does not go through the undo history. Afterwards, undo in a restored buffer
  can step back into the reverted text.
- Buffers that are not plain UTF-8 text (a BOM, another encoding) may be reported
  as changed on disk, which makes Nuke refuse.
- The focus border of Chat and the Overview has no right side, because the sidebar ends at the
  screen edge.
- The Message box and the rows around it take at least seven rows from Chat, so Chat is short in
  a small terminal. With fewer than 18 lines the box has no bottom border.
- The border of the Message box is drawn over its window, so text in it wraps before the border and
  not at the edge of the window.
- Which agent messages only announce a tool call is judged by their English wording. If
  in doubt the message is shown.
- What the loading bar says depends on what the CLI reports. Codex does not say when it
  starts to write its reply, and a custom `claude` command needs
  `--include-partial-messages` for that.
- A second window that shows the Overview has no Status row and no blank row that stays.
- Neovim always shows the line with the cursor to its end. When `j` enters a long paragraph
  at the bottom of Chat, the cursor moves by one row but the whole paragraph scrolls in.
- A paragraph that is taller than Chat has no blank row above it while its first row is at
  the top, because Neovim cannot leave one there.
- Status, and the commands under a long plan, are pinned and cannot be selected.
- Chat is wrapped for the sidebar window. In a second window that shows it at another
  width, long lines can have gaps in them.
- That tasks are grouped by area is up to the agent. Sherpa only merges test tasks and
  tasks with the same name, by their English titles.
- The Final Review reads the code. It does not run anything, so run your tests yourself.
- Backticks are the only markup drawn in Chat, and fenced code has no syntax colors.
  Yanking from Chat copies the text without the backticks.
- The badge on a change goes to the bottom, gets shorter, or is left out when the lines in the
  corners of the window are long. The Overview always says the same.
- Whether a message is a question, a request or an answer is up to the agent. Nothing depends on
  it but what is proposed next.
- The model list of Codex is the one its CLI saved last. Whether your account can use a model
  only shows when it is used. Choosing an effort for Codex needs a CLI with `codex exec --effort`
  (0.180.0 has it).
- Read-only operation is enforced by the agent CLI flags, not by Sherpa itself.
  A custom provider command that grants write tools is not detected.
- The session root is the working directory at the time the session starts.
- Unsaved buffers longer than 400 lines are mentioned to the agent but not sent.

## Migration

From the version with `<leader>a` mappings and edit mode:

1. **lazy.nvim: change the `keys` entry.** `keys = { { "<leader>a", mode = { "n", "x" } } }`
   loads the plugin on a prefix that has no mappings any more. `<leader>ss` is then not a
   mapping but the `s` command of Neovim, which changes your text. Use:

   ```lua
   keys = { { "<leader>ss", "<Cmd>Sherpa start<CR>", desc = "Sherpa" } },
   ```

   Without lazy loading nothing has to change.
2. **The keys moved.** To keep the old prefix use `mappings = { prefix = "<leader>a" }`, with
   `<leader>as` in the `keys` entry.

   | Before                      | Now                                                    |
   | --------------------------- | ------------------------------------------------------ |
   | `<leader>as`                | `<leader>ss`                                           |
   | `<leader>aa`                | `<leader>sa`                                           |
   | `<leader>aq`                | write in the Message box, or `:Sherpa chat` for lines  |
   | `<leader>ax`                | `<leader>sq`                                           |
   | `<leader>ae`                | not needed, edit the change where it is                |
   | `<leader>ad`                | `:Sherpa discard`, or say so in the chat               |
   | `<leader>ac`                | `:Sherpa cancel`, or send a message to steer           |
   | `<leader>an`, `<leader>ap`  | `:Sherpa next_chunk`, `:Sherpa prev_chunk`             |

3. **The default model.** Sherpa no longer passes `--model claude-fable-5-2`. Your CLI decides,
   unless you set `model` in `setup()` or choose one in the agent settings. A `cmd` of your own
   keeps its flags.
4. **Commands.** `:Sherpa ask` still works and is the same as `:Sherpa chat`. `:Sherpa edit`
   only goes to the change. `:Sherpa start` without a goal opens the Message box instead of a
   prompt.
5. **Lua.** `session:edit()`, `session:ask()` and the modules `sherpa.diff` and `sherpa.edit`
   are gone.

From the version with `<leader>sc`:

- That key is not mapped any more, so it falls through to what Neovim or you have there. The
  Message box is always open: go to its window and press `i`. For a selection use `:Sherpa chat`, or
  map a key to it as shown in [The Message box](#the-message-box).
- `<Esc>` no longer closes the box, and after sending you stay in it.
- `<leader>ss` in an open session no longer moves the focus.
- The Comms panel is called Chat. All commands have kept their names.
