--- Canned script behind `provider = "fake"`: a full session without an agent or tokens.
--- It only ever proposes changes in sherpa_demo/ in the working directory.
local tasks = require("sherpa.tasks")

local FILE = "sherpa_demo/greet.lua"
local TESTS = "sherpa_demo/greet_spec.lua"

--- What a chat message is about. A real agent understands it, this only looks at a few words.
--- @return string kind, string|nil feedback
local function read_message(extra)
  local text, can = extra.question, extra.types
  if text:find("?", 1, true) then
    return "ask"
  elseif can.plan_update and text:lower():find("%f[%w]tests?%f[%W]") then
    return "tests"
  elseif can.replan and text:lower():find("start over", 1, true) then
    return "start over"
  elseif can.discard and (text:lower():find("discard", 1, true) or text:lower():find("drop", 1, true)) then
    return "discard"
  elseif can.discard == "change" then
    return "revise", text
  elseif can.discard == "plan" then
    return "plan", text
  elseif extra.interrupted and extra.interrupted.kind ~= "review" then
    return extra.interrupted.kind, text
  end
  return "ask"
end

return function(request)
  local s = request.session
  local kind = request.kind
  local delay = 400
  local feedback = request.extra.feedback
  if kind == "ask" then
    kind, feedback = read_message(request.extra)
  end
  if kind == "discard" then
    return { delay = delay, response = { type = "discard" } }
  end

  if kind == "tests" then
    return {
      delay = delay,
      response = { type = "plan_update", summary = "Nothing covers the module yet.", steps = { { title = "Update tests", detail = "Cover greet in `" .. TESTS .. "`" } } },
    }
  elseif kind == "start over" then
    return {
      delay = delay,
      response = {
        type = "replan",
        asked = true,
        reason = "You asked to start over",
        summary = "The same module, step by step.",
        steps = { { title = "Write greet", detail = "One function" }, { title = "Write farewell", detail = "Next to it" } },
      },
    }
  end

  if kind == "plan" or kind == "replan" then
    if #s.decisions == 0 then
      return {
        delay = delay,
        response = {
          type = "decision",
          question = "Which greeting style should the demo module use?",
          options = {
            { label = "Plain", detail = 'Returns "Hello, <name>"' },
            { label = "Enthusiastic", detail = 'Returns "Hello, <name>!"' },
          },
          recommended = 1,
        },
      }
    end
    return {
      delay = delay,
      response = {
        type = "plan",
        summary = "Build a tiny greeting module in `" .. FILE .. "`." .. (feedback and " Noted: " .. feedback or ""),
        steps = { { title = "Create greeting module", detail = "New file with greet, then farewell next to it" } },
      },
    }
  end

  if kind == "step" or kind == "revise" then
    local bang = (s.decisions[1] and s.decisions[1].answer:find("Enthusiastic")) and "!" or ""
    local note = feedback and "-- As requested: " .. feedback:gsub("\n", " ") .. "\n" or ""
    local n = #s.accepted
    if n == 0 then
      return {
        delay = delay,
        response = {
          type = "change",
          step = 1,
          step_complete = false,
          title = "Create the greet module",
          explanation = "A new module with one function.",
          file = FILE,
          create = true,
          content = note
            .. "local M = {}\n\nfunction M.greet(name)\n  return \"Hello, \" .. name .. \""
            .. bang
            .. "\"\nend\n\nreturn M\n",
        },
      }
    elseif n == 1 then
      return {
        delay = delay,
        response = {
          type = "change",
          step = 1,
          step_complete = true,
          title = "Add a farewell function",
          explanation = "Adds `M.farewell` right before the module is returned.",
          file = FILE,
          edits = {
            {
              search = "return M\n",
              replace = note
                .. "function M.farewell(name)\n  return \"Goodbye, \" .. name .. \""
                .. bang
                .. "\"\nend\n\nreturn M\n",
            },
          },
        },
      }
    end
    local at, step = tasks.open_step(s.plan)
    if step and step.title == tasks.TESTS and not vim.uv.fs_stat(s.root .. "/" .. TESTS) then
      return {
        delay = delay,
        response = {
          type = "change",
          step = at,
          step_complete = true,
          title = "Cover the greeting",
          explanation = "One check of `greet`. Run it with `nvim -l`.",
          file = TESTS,
          create = true,
          content = note .. 'local M = dofile("' .. FILE .. '")\n\nassert(M.greet("you") == "Hello, you' .. bang .. '")\n',
        },
      }
    end
    return { delay = delay, response = { type = "done", summary = "The greeting module is complete." } }
  end

  if kind == "final" then
    return {
      delay = delay,
      response = {
        type = "final_review",
        verdict = "pass",
        summary = "`greet` and `farewell` match the chosen style.",
        unverified = { "running the module" },
      },
    }
  end

  if kind == "ask" then
    local ctx = request.extra.context
    local where = ctx and string.format(" (about %s line %d)", ctx.file or "buffer", ctx.start_line) or ""
    return {
      delay = delay,
      response = {
        type = "answer",
        text = "Demo answer" .. where .. ": a real agent would answer \"" .. request.extra.question .. "\" here.",
      },
    }
  end

  if kind == "review" then
    return {
      delay = delay,
      response = {
        type = "review",
        verdict = "approve",
        feedback = "Demo review: your edit looks consistent with the plan. Accept it when you are happy.",
      },
    }
  end
end
