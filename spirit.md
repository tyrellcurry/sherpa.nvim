# The spirit of Sherpa

This is where I keep what Sherpa is for and how it should feel to use. It is a living document.
I'll change it as I learn from real sessions, and the README intro and pitch will come out of it
later.

## What it is for

Sure, you can have 8 agents going, all with subagents, in multiple worktrees, working across 5
different repos. Sherpa is not intended for that workflow and never will be. That's a deliberate
choice about how I want to work.

Sherpa is for people who have a passion for diving into the code. They want to be part of the
process, dig into things, understand each change, and be involved in every line that gets written.

It takes you through one planned task at a time. You're in the pilot's seat, driving the entire
flow and spot checking every change. You ask about the patterns and the codebase, why it chose x
over y, and whether something could be more efficient.

The hope is that you keep your skills, stay sharp, and enjoy coding the way you did before the
vibe coding takeover.

## How it should feel

The thinking comes first. The agent lays out a plan and brings the real engineering choices to
you. When you ask why, you get an answer that you can check against the code in front of you. You
can disagree with it, and your call stands.

Then you get your hands on it. A proposed change shows up in the file itself, in your own Neovim
buffer, as text you can edit. Your motions, undo and mappings all work on it. You move through the
code yourself, so you learn where things live and how they connect.

The ambition is to keep pace while staying hands-on. The speed comes from typing less. The agent
drafts the lines, and you spend that time reading and deciding. Whether a change is right, and
whether it belongs in the codebase at all, is for the driver to judge.

## What a good moment looks like

This is a made-up example of the kind of moment I'm building for.

The task is to make sending an invoice survive a flaky network. The agent proposes a loop around
the HTTP call that tries three times and waits a bit longer after each failure. It reads fine, and
it would probably pass review.

But I have a feeling I've seen retries somewhere else in this project. I select the loop and ask,
"Does our HTTP client already retry?" The agent reads the client and says yes, it makes three
attempts by default, so with this loop around it one invoice could mean up to nine HTTP attempts. I
jump to the client to see for myself. It also takes the number of attempts as an option.

So I go back to the proposal, delete the loop, and pass `attempts = 5` to the call that was already
there. I ask whether sending the same invoice twice is safe, and the agent shows me where the
request gets its idempotency key. I send my version back for review, read it once more, and accept
it.

The change went from a dozen new lines to one edited line. I also know how our client handles
failure now, and I'll remember it the next time I'm in that part of the code.

## The small things

A lot of this depends on small comforts:

- The conversation sits next to the code, so asking about something doesn't pull you away from it.
- You can ask about the exact lines you have selected.
- Asking a question leaves the proposal as it is.
- The design goal is that a change is only saved once you accept it. Sherpa refuses normal writes
  before that, though a `:noautocmd` write can still get past it.
- When you're done, you can keep what you accepted or take it all back out.

Together they make it cheap to be curious. You can ask the basic question, try your own version, or
change your mind.

## Session notes

Real moments go here, newest first. They are the raw material for the README intro and the pitch,
so only write down what actually happened. A rough note is fine, and so is a session that went
badly. Skip any field that has nothing to say. This repo is public, so leave out private code and
names.

Copy this for each one:

```markdown
### YYYY-MM-DD: a few words about the moment

- **Moment:** What was I working on, and what happened?
- **Friction:** What slowed me down, confused me or got in the way?
- **Improvement:** What got better, in the code or in Sherpa itself?
- **Why it mattered:** What did I understand, decide or enjoy because of it?
- **Evidence:** A commit, a diff, a screenshot, or the exact words from the chat.
```

No notes yet.
