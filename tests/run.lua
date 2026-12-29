-- Minimal test runner: nvim --headless -u NONE -i NONE -c "luafile tests/run.lua" -c cquit
-- Not with -l: Neovim 0.10 draws no screen then, and some tests read it.
-- In the environment, FILTER=text runs only the tests with that text in their name, and
-- SPEC=sidebar only tests/sidebar_spec.lua. SHARD=2/3 runs the second of every three tests.
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.rtp:prepend(root)
vim.cmd("runtime plugin/sherpa.lua")
vim.o.swapfile = false
vim.o.columns = 160
vim.o.lines = 50
package.path = root .. "/tests/?.lua;" .. package.path

-- Never the lists of models that the CLIs of this machine keep.
vim.env.CLAUDE_CONFIG_DIR = vim.fn.tempname()
vim.env.CODEX_HOME = vim.fn.tempname()

local filter = vim.env.FILTER ~= "" and vim.env.FILTER or nil
local shard, shards = (vim.env.SHARD or ""):match("^(%d+)/(%d+)$")
local seen = 0
local passed, failed = 0, {}
local notes = {}
local stock_notify = vim.notify
vim.notify = function(msg, level)
  notes[#notes + 1] = { msg = msg, level = level }
end

_G.T = { root = root, notes = notes, stock_notify = stock_notify }

function T.test(name, fn)
  if filter and not name:find(filter, 1, true) then
    return
  end
  seen = seen + 1
  if shard and seen % tonumber(shards) ~= tonumber(shard) % tonumber(shards) then
    return
  end
  for i = #notes, 1, -1 do
    notes[i] = nil
  end
  -- Headless Neovim keeps an 80x24 layout until the frames are rebuilt.
  vim.o.columns = 160
  vim.o.lines = 50
  vim.cmd("silent tabnew | silent tabonly")
  local ok, err = xpcall(fn, debug.traceback)
  pcall(function()
    local sherpa = require("sherpa")
    if sherpa.session then
      sherpa.session:stop()
      sherpa.session = nil
    end
    require("sherpa.panel").close()
    require("sherpa.panel").width = nil -- a width kept by one test is not for the next
    vim.cmd("silent! %bwipeout!")
    vim.cmd("silent! only")
  end)
  if ok then
    passed = passed + 1
    io.stdout:write("ok   " .. name .. "\n")
  else
    failed[#failed + 1] = name
    io.stdout:write("FAIL " .. name .. "\n" .. tostring(err) .. "\n")
  end
end

function T.eq(expected, actual, msg)
  if not vim.deep_equal(expected, actual) then
    error(
      string.format("%s\nexpected: %s\nactual:   %s", msg or "values differ", vim.inspect(expected), vim.inspect(actual)),
      2
    )
  end
end

function T.ok(v, msg)
  if not v then
    error(msg or "expected a truthy value", 2)
  end
end

function T.wait(cond, msg, timeout)
  local ok = vim.wait(timeout or 3000, cond, 5)
  if not ok then
    error("timed out waiting for: " .. (msg or "condition"), 2)
  end
end

local only = vim.env.SPEC ~= "" and vim.env.SPEC or "*"
for _, spec in ipairs(vim.fn.sort(vim.fn.glob(root .. "/tests/" .. only .. "_spec.lua", false, true))) do
  dofile(spec)
end

io.stdout:write(string.format("\n%d passed, %d failed\n", passed, #failed))
if #failed > 0 then
  os.exit(1)
end
os.exit(0)
