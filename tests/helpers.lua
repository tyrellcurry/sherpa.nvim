local H = {}

local CALC = { "local M = {}", "", "function M.add(a, b)", "  return a - b", "end", "", "return M" }

--- Fresh fixture directory with calc.lua, made the working directory.
function H.fixture()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  vim.fn.writefile(CALC, dir .. "/calc.lua")
  vim.cmd.cd(dir)
  return vim.uv.fs_realpath(dir)
end

function H.read(path)
  return vim.fn.readfile(path)
end

H.plan = {
  type = "plan",
  summary = "Fix add and document it.",
  steps = { { title = "Fix add", detail = "use +" }, { title = "Document add", detail = "comment" } },
}

H.fix = {
  type = "change",
  step = 1,
  step_complete = true,
  title = "Fix add",
  explanation = "add subtracted",
  file = "calc.lua",
  edits = { { search = "  return a - b\n", replace = "  return a + b\n" } },
}

H.doc = {
  type = "change",
  step = 2,
  step_complete = true,
  title = "Document add",
  explanation = "comment",
  file = "calc.lua",
  edits = { { search = "function M.add(a, b)\n", replace = "-- Adds two numbers.\nfunction M.add(a, b)\n" } },
}

H.pass = { type = "final_review", verdict = "pass", summary = "add works.", unverified = { "tests were not run" } }

--- Configure the fake provider. `responses` maps request kind to a list consumed in
--- order (the last entry repeats) or to a function(request). The final review passes
--- unless it is scripted. Returns the call record.
function H.script(responses, opts)
  local calls = {}
  local idx = {}
  require("sherpa").setup(vim.tbl_deep_extend("force", {
    provider = "fake",
    mappings = false,
    providers = {
      fake = {
        format = "fake",
        script = function(req)
          calls[#calls + 1] = { kind = req.kind, prompt = req.prompt, extra = req.extra }
          local r = responses[req.kind] or (req.kind == "final" and { H.pass })
          if type(r) == "function" then
            return r(req)
          end
          if not r then
            return { error = "no scripted response for " .. req.kind }
          end
          idx[req.kind] = math.min((idx[req.kind] or 0) + 1, #r)
          local step = r[idx[req.kind]]
          if step.type then
            return { response = step }
          end
          return step
        end,
      },
    },
  }, opts or {}))
  return calls
end

function H.session()
  return require("sherpa").session
end

function H.idle()
  T.wait(function()
    local s = H.session()
    return s and not s.busy
  end, "agent to finish")
  return H.session()
end

--- Start a session and walk to the first change under review.
function H.to_change(responses, opts)
  local calls = H.script(responses, opts)
  require("sherpa").start("fix calc")
  local s = H.idle()
  T.eq("plan_review", s.state)
  s:accept()
  H.idle()
  return s, calls
end

--- How many things are drawn in a buffer for the change under review.
function H.marks(buf)
  return #vim.api.nvim_buf_get_extmarks(buf, require("sherpa.live").ns, 0, -1, {})
end

--- Change the proposal like the user does, and wait until that was noticed. Lines count from 1.
function H.edit(s, first, last, lines)
  vim.api.nvim_buf_set_lines(s.live.buf, first - 1, last, false, lines)
  vim.wait(20, function()
    return false
  end, 5)
end

--- What :checkhealth says about Sherpa. Newer versions of Neovim fill it in later.
function H.health()
  vim.cmd("silent checkhealth sherpa")
  local text
  T.wait(function()
    text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
    return text:find("mappings", 1, true)
  end, "checkhealth")
  return text
end

--- The id of what the accept key does now.
function H.next(s)
  local act = s:action()
  return act and act.id
end

--- Wait for the nth agent call to have started and finished.
function H.call(calls, n)
  T.wait(function()
    return #calls >= n
  end, "agent call " .. n)
  return H.idle()
end

function H.log()
  return table.concat(require("sherpa.panel").log_lines(), "\n")
end

--- Every line of the log buffer, by its line number.
function H.log_buffer()
  return vim.api.nvim_buf_get_lines(require("sherpa.panel").log_buf, 0, -1, false)
end

--- The title row of a window as it is drawn, without the fill at the end.
function H.title(win)
  local bar = vim.api.nvim_eval_statusline(vim.wo[win].winbar, { winid = win, use_winbar = true, fillchar = " " })
  return vim.trim(bar.str)
end

--- Where a pinned window is in the section `win`. Before Neovim 0.12 it is placed on the screen.
function H.pin(pinned, win)
  local c = vim.api.nvim_win_get_config(pinned)
  if c.relative == "editor" then
    local pos = vim.api.nvim_win_get_position(win)
    c.relative, c.win, c.row, c.col = "win", win, c.row - pos[1] - 1, c.col - pos[2]
  end
  return c
end

--- What is pinned to the bottom of the Overview, as one line: the commands and Status.
function H.foot()
  return (table.concat(require("sherpa.panel").foot_lines(), " "):gsub("%s+", " "))
end

--- The Status row at the bottom of the Overview.
function H.status()
  for _, l in ipairs(require("sherpa.panel").foot_lines()) do
    if l:find("^ Status  ") then
      return vim.trim(l)
    end
  end
end

--- A row of a border without its lines.
local function bare(row)
  for _, c in ipairs({ "╭", "╮", "╰", "╯", "─" }) do
    row = row:gsub(c, "")
  end
  return vim.trim(row)
end

--- The open dialog: its text, and the title and the keys in its border.
function H.dialog()
  local win = vim.api.nvim_get_current_win()
  if not vim.b[vim.api.nvim_win_get_buf(win)].sherpa_dialog then
    return nil
  end
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local buf = vim.api.nvim_win_get_buf(w)
    if vim.b[buf].sherpa_frame then
      local rows = vim.tbl_filter(function(l)
        return l ~= ""
      end, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
      local top = 1
      while not rows[top]:find("╭", 1, true) do
        top = top + 1
      end
      return {
        win = win,
        frame = w,
        rows = rows,
        lines = vim.api.nvim_buf_get_lines(0, 0, -1, false),
        title = bare(rows[top]),
        keys = bare(rows[#rows]),
      }
    end
  end
end

--- Every window in any tab that shows a Sherpa buffer.
function H.sherpa_wins()
  return vim.tbl_filter(function(w)
    return vim.b[vim.api.nvim_win_get_buf(w)].sherpa == true
  end, vim.api.nvim_list_wins())
end

return H
