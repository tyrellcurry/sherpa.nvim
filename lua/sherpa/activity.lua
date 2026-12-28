--- What the agent is doing right now, in a few words for the loading bar in Comms. The
--- words only come from events the agent sent and from what the turn is for: no file
--- names, no commands and no guesses about how far it is.
local M = {}

-- What a turn is for. True from its start to its end.
local TURN = {
  plan = "Working on the plan",
  replan = "Working on the new plan",
  step = "Working on the next change",
  revise = "Revising the change",
  ask = "Working on the answer",
  review = "Reviewing your edit",
  final = "Reviewing changes",
}

local DOING = {
  read = "Reading project files",
  search = "Searching the project",
  web = "Searching the web",
  run = "Running a command",
  tool = "Using a tool",
  -- The reply is being written, by its type.
  ["reply:plan"] = "Drafting plan",
  ["reply:change"] = "Drafting change",
  ["reply:decision"] = "Writing a question",
  ["reply:answer"] = "Writing the answer",
  ["reply:review"] = "Writing feedback",
  ["reply:final_review"] = "Writing the review",
}

local TOOLS = {
  Read = "read",
  Grep = "search",
  Glob = "search",
  LS = "search",
  WebSearch = "web",
  WebFetch = "web",
  Bash = "run",
}

local COMMANDS = {}
for what, names in pairs({ read = "cat sed head tail nl bat", search = "rg grep find fd ls tree" }) do
  for name in names:gmatch("%S+") do
    COMMANDS[name] = what
  end
end

M.HOLD_MS = 900 -- how long a description stays at least, so that it can be read

function M.of_tool(name)
  return TOOLS[name] or "tool"
end

--- A shell command, by its first word: "/bin/zsh -lc 'rg add'" is a search.
function M.of_command(command)
  local inner = command:match("^%S*sh%s+%-l?c%s+['\"]?(.*)$") or command
  return COMMANDS[(inner:match("^%s*(%S+)") or ""):match("[^/]*$")] or "run"
end

--- The start of a text that is being streamed: "reply:plan" once it is known to be the
--- JSON reply and of which type, nil before that and for anything else.
function M.of_text(text)
  local kind = text:match('^%s*`*%a*%s*{%s*"type"%s*:%s*"([%w_]+)"')
  return kind and "reply:" .. kind or nil
end

--- The description of one turn. It changes at most every HOLD_MS. An activity that was
--- over sooner is still shown for that long, and only the latest two wait for their turn.
function M.new(kind)
  return { kind = kind, text = TURN[kind] or "Working", since = -math.huge, queue = {} }
end

--- @param what string|nil an activity, or nil when the last one is over
function M.push(a, what)
  local turn = TURN[a.kind] or "Working"
  local text = DOING[what] or turn
  if a.queue[#a.queue] == turn then
    table.remove(a.queue) -- a pause that something else follows is not worth a mention
  end
  if text == (a.queue[#a.queue] or a.text) then
    return
  end
  a.queue[#a.queue + 1] = text
  if #a.queue > 2 then
    table.remove(a.queue, 1)
  end
end

--- @param now integer milliseconds
function M.current(a, now)
  if a.queue[1] and now - a.since >= M.HOLD_MS then
    a.text, a.since = table.remove(a.queue, 1), now
  end
  return a.text
end

return M
