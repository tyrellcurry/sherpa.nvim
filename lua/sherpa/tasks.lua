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

local function normal(title)
  return (vim.trim(title:lower():gsub("[`\"'.:]", ""):gsub("%s+", " ")))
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

--- @param steps table validated steps of a plan response
--- @param finished table|nil tasks to keep from the plan before. One that is planned again
--- is open again.
--- @return table list of { title, detail, status, review = true|nil }
function M.build(steps, finished)
  local out, seen = {}, {}
  for _, st in ipairs(steps) do
    local title = vim.trim((st.title:gsub("%s+", " ")))
    local detail = type(st.detail) == "string" and st.detail or ""
    local name = normal(title)
    if not OWN[name] and not name:find("^final review") then
      if is_tests(name) then
        if name ~= normal(M.TESTS) then
          detail = title .. (detail ~= "" and (": " .. detail) or "")
        end
        title, name = M.TESTS, normal(M.TESTS)
      end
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

--- The first task that still needs a change, without the Final Review.
function M.open_step(plan)
  for i, st in ipairs(plan and plan.steps or {}) do
    if st.status ~= "done" and not st.review then
      return i, st
    end
  end
end

return M
