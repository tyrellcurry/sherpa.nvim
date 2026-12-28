--- Canned script behind `provider = "fake"`: a full session without an agent or tokens.
--- It only ever proposes changes to sherpa_demo/greet.lua in the working directory.
local FILE = "sherpa_demo/greet.lua"

return function(request)
  local s = request.session
  local kind = request.kind
  local delay = 400
  local feedback = request.extra.feedback
  if kind == "ask" and request.extra.revises == "change" and not request.extra.question:find("?", 1, true) then
    kind, feedback = "revise", request.extra.question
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
        summary = "Build a tiny greeting module in `" .. FILE .. "`.",
        steps = { { title = "Create greeting module", detail = "New file with greet, then farewell next to it" } },
      },
    }
  end

  if kind == "step" or kind == "revise" then
    local bang = (s.decisions[1] and s.decisions[1].answer:find("Enthusiastic")) and "!" or ""
    local note = kind == "revise" and "-- Revised as requested: " .. feedback:gsub("\n", " ") .. "\n" or ""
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
