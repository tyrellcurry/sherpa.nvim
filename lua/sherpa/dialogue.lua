--- Wording rules for the Comms panel: the acknowledgement of a new goal, and which
--- interim agent messages are only narration. Tool calls never get here, the provider
--- parsers drop them by event type.
local M = {}

local function set(words)
  local out = {}
  for w in words:gmatch("%S+") do
    out[w] = true
  end
  return out
end

-- Acknowledgement ----------------------------------------------------------------

-- How a goal that starts with this verb is named: "the banner move". An empty noun
-- names the thing itself ("the settings page"), false keeps the verb ("to hide ...").
local VERBS = {
  move = "move",
  rename = "rename",
  refactor = "refactor",
  fix = "fix",
  update = "update",
  change = "change",
  upgrade = "upgrade",
  rewrite = "rewrite",
  redesign = "redesign",
  migrate = "migration",
  remove = "removal",
  delete = "removal",
  replace = "replacement",
  convert = "conversion",
  cleanup = "cleanup",
  add = "",
  create = "",
  build = "",
  implement = "",
  introduce = "",
  write = "",
  hide = false,
  show = false,
  support = false,
  improve = false,
  simplify = false,
  optimize = false,
  extract = false,
  split = false,
  merge = false,
  enable = false,
  disable = false,
  document = false,
  test = false,
}

local POLITE = {
  "^please%s+",
  "^can you%s+",
  "^could you%s+",
  "^i want you to%s+",
  "^i want to%s+",
  "^i need to%s+",
  "^i'd like to%s+",
  "^we need to%s+",
  "^we should%s+",
  "^help me%s+",
  "^let's%s+",
}

local DETERMINERS = set("the a an my our your this these")
-- The object ends before any of these.
local ENDS = set([[to from in into on onto at for with without by so that which when where while because if
  as using via within inside under above below after before instead behind through across between up down over
  off out back away]])
-- An object with one of these is not a plain name, so the goal is not summarized.
local UNCLEAR = set([[it that those them everything all every each some any something things stuff of and or
  not no is are was were be the a an why how what who]])

local MAX_WORDS, MAX_CHARS = 5, 40

--- "the migration banner move", "to hide the tool output", or nil when the goal has
--- no short name that is sure to read well.
local function goal_phrase(goal)
  local text = vim.split(vim.trim(goal), "\n", { plain = true })[1]
  local again = true
  while again do
    again = false
    for _, p in ipairs(POLITE) do
      local _, e = text:lower():find(p)
      if e then
        text, again = text:sub(e + 1), true
      end
    end
  end
  text = text:gsub("^[Cc]lean up%s", "cleanup "):gsub("^[Aa]dd support for%s", "support ")

  local verb, rest = text:match("^(%a+)%s+(.+)$")
  verb = verb and verb:lower()
  local noun = VERBS[verb]
  if noun == nil then
    return nil
  end

  local det
  local words = {}
  for word in rest:gmatch("%S+") do
    local bare = word:gsub("[.!?;:]+$", "")
    local lower = bare:lower()
    if #words == 0 and not det and DETERMINERS[lower] then
      det = lower
    elseif ENDS[lower] then
      break
    elseif UNCLEAR[lower] or not bare:find("^[%w_`\128-\255][%w_`%.%-/()\128-\255]*$") then
      return nil
    else
      words[#words + 1] = bare
      if bare ~= word then
        break -- the sentence ends here
      end
    end
  end
  local object, last = table.concat(words, " "), (words[#words] or ""):lower()
  if #words == 0 or #words > MAX_WORDS or #object > MAX_CHARS or last:find("ly$") then
    return nil
  end

  if noun == "" then
    return "for the " .. object
  elseif noun and last ~= noun and not last:find("s$") then
    return "for the " .. object .. " " .. noun
  elseif verb == "cleanup" then
    verb = "clean up"
  end
  if det == "my" or det == "our" or det == "your" then
    det = "the"
  end
  return "to " .. verb .. " " .. (det and det .. " " or "") .. object
end

--- The editor's own reply to a new goal. It is never sent to the agent.
function M.acknowledge(goal)
  local phrase = goal_phrase(goal)
  return "Got it. Working on a plan" .. (phrase and " " .. phrase or "") .. "."
end

-- Narration ------------------------------------------------------------------------

local LEAD_INS = set("ok okay alright great good perfect now next first then so")
local INTENTS = { "^i'll%s+", "^i will%s+", "^i'm going to%s+", "^i am going to%s+", "^let me%s+", "^let's%s+", "^i need to%s+" }
local FILLERS = set("now first then next also quickly just")
local INSPECT = set([[read look check inspect search find explore open review examine scan see verify list grep glob
  locate trace view browse gather draft]])
local INSPECTING = set([[reading looking checking inspecting searching finding exploring opening reviewing examining
  scanning verifying listing locating tracing viewing browsing gathering drafting thinking]])
-- Words that make a sentence say something besides what the agent does next.
local SUBSTANCE = set([[but because since however note is are was were isn't aren't has have had fails failed fail
  cannot can't could would should must means shows returns breaks broke missing error instead unless]])

--- "I'll read calc.lua next", "Checking the tests": an announcement and nothing else.
local function announces(sentence)
  local words = {}
  local text = sentence:lower():gsub("’", "'"):gsub("[.:!…]+$", "")
  if text:find("[?:;]") then
    return false
  end
  for w in text:gmatch("%S+") do
    words[#words + 1] = (w:gsub(",$", ""))
  end
  if #words > 20 then
    return false
  end
  for _, w in ipairs(words) do
    if SUBSTANCE[w] then
      return false
    end
  end
  while LEAD_INS[words[1]] do
    table.remove(words, 1)
  end
  local rest = table.concat(words, " ")
  if INSPECTING[words[1]] then
    return true
  end
  for _, p in ipairs(INTENTS) do
    local _, e = rest:find(p)
    if e then
      local verb
      for w in rest:sub(e + 1):gmatch("%S+") do
        if not FILLERS[w] then
          verb = w
          break
        end
      end
      return INSPECT[verb] == true
    end
  end
  return false
end

--- True when every sentence only announces reading or searching. Anything else is
--- kept, also when it names files: a finding must not get lost for its wording.
function M.is_routine(text)
  local flat = vim.trim(text):gsub("%s+", " ")
  if flat == "" then
    return true
  end
  for sentence in (flat:gsub("([.!?…])%s", "%1\n")):gmatch("[^\n]+") do
    if not announces(sentence) then
      return false
    end
  end
  return true
end

return M
