--- Rules for the planned tasks, whatever the agent sends: every task once, all test work
--- in one task, and exactly one Final Review at the end that belongs to the editor.
local M = {}

M.TESTS = "Update tests"
M.REVIEW = "Final Review"

local TEST_VERBS = {}
for v in ("add update write extend expand adjust create cover"):gmatch("%S+") do
  TEST_VERBS[v] = true
end

-- The editor has its own row for these.
local OWN = { plan = true, ["approve plan"] = true, review = true, ["code review"] = true }

--- What tells a title from another one. An article does not.
local function normal(title)
  local name = title:lower():gsub("[`\"'.:]", ""):gsub("%f[%w]the%s+", ""):gsub("%f[%w]an?%s+", "")
  return (vim.trim(name:gsub("%s+", " ")))
end

--- "Assert the banner order", "Add parser tests". Work on the test setup itself, such as
--- "Speed up the tests", keeps its own name.
local function is_tests(name)
  local verb = name:match("^%S+") or ""
  if verb == "assert" or verb == "test" or verb == "tests" then
    return true
  end
  return TEST_VERBS[verb] and (name:find("%f[%w]tests%f[%W]") or name:find(" test$") or name:find(" tests? coverage$")) ~= nil
end

--- A step of the agent as a task: its title, its detail and its name. Nothing for one that the
--- editor has its own row for.
--- @return string|nil title, string|nil detail, string|nil name
local function read(st)
  local title = vim.trim((st.title:gsub("%s+", " ")))
  title = title:gsub("^%d+[.)] ", ""):gsub("^[Ss]tep %d+[:.)] ", "") -- from the numbered list it is shown
  local detail = type(st.detail) == "string" and vim.trim(st.detail) or ""
  local name = normal(title)
  if name == "" or OWN[name] or name:find("^final review") then
    return nil
  elseif is_tests(name) then
    if name:gsub(" %(%d+%)$", "") ~= normal(M.TESTS) then
      detail = title .. (detail ~= "" and (": " .. detail) or "")
    end
    return M.TESTS, detail, normal(M.TESTS)
  end
  return title, detail, name
end

--- @param steps table validated steps of a plan response
--- @param finished table|nil tasks to keep from the plan before. One that is planned again
--- is open again.
--- @return table list of { title, detail, status, review = true|nil }
function M.build(steps, finished)
  local out, seen = {}, {}
  for _, st in ipairs(steps) do
    local title, detail, name = read(st)
    if name then
      local known = seen[name]
      if known then
        known.detail = vim.trim(known.detail .. "\n" .. detail)
        if title == M.TESTS then
          -- After the code of every task it was split over.
          table.remove(out, vim.fn.index(out, known) + 1)
          out[#out + 1] = known
        end
      else
        seen[name] = { title = title, detail = detail, status = "pending" }
        out[#out + 1] = seen[name]
      end
    end
  end
  local kept = vim.tbl_filter(function(st)
    return not seen[normal(st.title)]
  end, finished or {})
  out = vim.list_extend(kept, out)
  out[#out + 1] = {
    title = M.REVIEW,
    detail = "check everything that was applied against the goal, read-only",
    status = "pending",
    review = true,
  }
  return out
end

local function flat(text)
  return (vim.trim(text):gsub("%s+", " "))
end

--- Add to the detail of a task what it does not say yet.
--- @return boolean whether there was anything
local function extend(st, detail)
  local have, new = flat(st.detail or ""), flat(detail)
  if new == "" or have:find(new, 1, true) then
    return false
  elseif new:find(have, 1, true) then
    st.detail = detail
  else
    st.detail = st.detail .. "\n" .. detail
  end
  return true
end

--- The task that has this name, also as a second one of it.
--- @param open boolean only one that is not started
local function find(steps, name, open)
  for i, st in ipairs(steps) do
    if not st.review and (st.name == name or normal(st.title) == name) and (not open or st.status == "pending") then
      return i, st
    end
  end
end

--- Put what the user asked for into a plan that is accepted. The agent may send only that, or
--- the whole plan again. What is done or started stays as it is, and so does every task that it
--- does not mention: only `obj.remove` takes one out.
--- @param steps table the tasks of the plan. The ones that stay are the same tables after it.
--- @param obj table { steps, remove }, see protocol.lua. A step has `more` when it is work on top
--- of a task that is started already, and `before` when it has a place.
--- @param at integer the task the session is on
--- @param begun fun(i: integer): boolean whether a change of that task is applied already
--- @return table steps
--- @return table report the titles that were { added, changed, removed, started, kept }: `started`
--- got nothing because it is started, and `kept` was not removed because of that
function M.update(steps, obj, at, begun)
  local out = vim.list_slice(steps)
  local report = { added = {}, changed = {}, removed = {}, started = {}, kept = {} }
  local here, applied = steps[at], {}
  for i, st in ipairs(steps) do
    applied[st] = begun(i)
  end
  local remove = {}
  for _, title in ipairs(obj.remove or {}) do
    local _, _, name = read({ title = title })
    if name then
      remove[#remove + 1] = name
    end
  end

  for _, new in ipairs(obj.steps or {}) do
    local title, detail, name = read(new)
    local _, open = find(out, name, true)
    local _, any = find(out, name)
    if not name then
      -- The Final Review is there already.
    elseif open then
      if vim.tbl_contains(remove, name) and not applied[open] then
        open.detail = detail -- taken out and sent again is another version of it
        table.insert(report.changed, open.title)
        remove = vim.tbl_filter(function(n)
          return n ~= name
        end, remove)
      elseif extend(open, detail) then
        table.insert(report.changed, open.title)
      end
    elseif any and not new.more then
      if not flat(any.detail or ""):find(flat(detail), 1, true) then
        table.insert(report.started, any.title)
      end
    else
      local st = { title = title, detail = detail, status = "pending" }
      if any then
        local n = 1
        for _, other in ipairs(out) do
          n = n + ((other.name == name or normal(other.title) == name) and 1 or 0)
        end
        st.title, st.name = string.format("%s (%d)", title, n), name
      end
      -- Before the Final Review, and before the tests unless the session is there already.
      local to = #out
      local tests = find(out, normal(M.TESTS), true)
      if tests and tests == to - 1 and out[tests] ~= here and name ~= normal(M.TESTS) then
        to = tests
      end
      local _, _, before = read({ title = type(new.before) == "string" and new.before or "" })
      to = before and find(out, before, true) or to
      for i, other in ipairs(out) do
        if not other.review and (other.status ~= "pending" or applied[other]) then
          to = math.max(to, i + 1) -- nothing goes before work that is started
        end
      end
      table.insert(out, to, st)
      table.insert(report.added, st.title)
    end
  end

  for _, name in ipairs(remove) do
    local i, st = find(out, name, true)
    local _, any = find(out, name)
    if st and not applied[st] then
      table.remove(out, i)
      table.insert(report.removed, st.title)
    elseif any then
      table.insert(report.kept, any.title)
    end
  end
  return out, report
end

--- The titles of the tasks that are still to do and that `new`, the steps of another plan, does
--- not have.
function M.missing(steps, new)
  local names = {}
  for _, st in ipairs(new) do
    local _, _, name = read(st)
    names[name or ""] = true
  end
  local out = {}
  for _, st in ipairs(steps) do
    if st.status ~= "done" and not st.review and not names[st.name or normal(st.title)] then
      out[#out + 1] = st.title
    end
  end
  return out
end

--- The first task that still needs a change, without the Final Review.
function M.open_step(plan)
  for i, st in ipairs(plan and plan.steps or {}) do
    if st.status ~= "done" and not st.review then
      return i, st
    end
  end
end

return M
