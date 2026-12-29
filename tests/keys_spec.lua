local H = require("helpers")
local sherpa = require("sherpa")
local sherpa_keys = require("sherpa.keys")
local panel = require("sherpa.panel")
local api = vim.api

local function keys(k)
  api.nvim_feedkeys(api.nvim_replace_termcodes(k, true, false, true), "x", false)
end

local ON = { mappings = { prefix = "<leader>s" } }

--- "mode key" of every default mapping that is there, by the command that it runs.
local function ours()
  local out = {}
  for _, mode in ipairs({ "n", "x", "i", "o", "s", "t" }) do
    for _, m in ipairs(api.nvim_get_keymap(mode)) do
      if (m.rhs or ""):find("Sherpa", 1, true) then
        out[#out + 1] = mode .. " " .. m.lhs .. " " .. m.rhs:match("Sherpa (%w+)")
      end
    end
  end
  table.sort(out)
  return out
end

T.test("keys: the defaults, and only the one that starts is there without a session", function()
  H.fixture()
  vim.g.mapleader = " "
  T.eq("<leader>s", require("sherpa.config").defaults.mappings.prefix)
  H.script({ plan = { H.plan } }, ON)
  T.eq({ "n  ss start", "x  ss start" }, ours())
  sherpa.start()
  local all = { "n  sa accept", "n  sc settings", "n  sh panel", "n  sq exit", "n  ss start", "x  ss start" }
  T.eq(all, ours())
  H.session():send("fix calc")
  T.eq({ "n  sa accept", "n  sc settings", "n  sh panel", "n  sq exit", "n  ss start", "n  sx cancel", "x  ss start" }, ours(), "one more while the agent works")
  H.idle()
  T.wait(function()
    return #ours() == 6
  end, "it to go when the agent is done")
  T.eq(all, ours())
  sherpa.exit("keep")
  T.eq({ "n  ss start", "x  ss start" }, ours())
  sherpa.setup({ mappings = false })
  T.eq({}, ours())
  sherpa.start()
  T.eq({}, ours())
end)

T.test("keys: a mapping of the user is never replaced or removed, whenever it was made", function()
  H.fixture()
  vim.g.mapleader = " "
  local ran = {}
  vim.keymap.set("n", "<leader>sa", function()
    ran[#ran + 1] = "sa"
  end, { desc = "mine" })
  H.script({ plan = { H.plan }, step = { H.fix } }, ON)
  local taken = sherpa_keys.conflicts()
  T.eq({ "n <leader>sa" }, taken, "known before a session is open")
  sherpa.start("fix calc")
  local s = H.idle()
  keys(" sa")
  T.eq({ { "sa" }, "plan_review" }, { ran, s.state })
  T.eq({ "n <leader>sa" }, sherpa_keys.skipped)
  T.ok(H.foot():find(":Sherpa accept", 1, true), "the command is shown for it")
  -- Mapped by the user while the session is open.
  vim.keymap.set("n", "<leader>sq", "<Nop>", { desc = "later" })
  s:refresh()
  T.ok(H.foot():find(":Sherpa exit", 1, true))
  s:stop()
  T.eq({ "mine", "later" }, { vim.fn.maparg("<leader>sa", "n", false, true).desc, vim.fn.maparg("<leader>sq", "n", false, true).desc })
  local text = H.health()
  T.ok(text:find("already mapped: n <leader>sa, n <leader>sq", 1, true), text)
  vim.keymap.del("n", "<leader>sa")
  vim.keymap.del("n", "<leader>sq")
end)

T.test("keys: a mapping of the user for the same command counts, and stays after the session", function()
  H.fixture()
  vim.g.mapleader = " "
  vim.keymap.set("n", "<leader>ss", "<Cmd>Sherpa start<CR>", { desc = "from lazy.nvim" })
  H.script({ plan = { H.plan } }, ON)
  T.eq({}, (sherpa_keys.conflicts()))
  sherpa.start("fix calc")
  H.idle():stop()
  T.eq("from lazy.nvim", vim.fn.maparg("<leader>ss", "n", false, true).desc)
  vim.keymap.del("n", "<leader>ss")
end)

T.test("keys: a buffer that has one of its own is reported", function()
  local dir = H.fixture()
  vim.g.mapleader = " "
  vim.cmd.edit("calc.lua")
  vim.keymap.set("n", "<leader>sa", "<Nop>", { buffer = true })
  H.script({ plan = { H.plan } }, ON)
  local taken, shadowed = sherpa_keys.conflicts()
  T.eq({ {}, 1 }, { taken, #shadowed })
  T.ok(shadowed[1]:find("n <leader>sa in ", 1, true))
  local _ = dir
end)

T.test("keys: the start key starts a session, and goes to the Message box in one that is open", function()
  H.fixture()
  vim.g.mapleader = " "
  vim.cmd.edit("calc.lua")
  local win = api.nvim_get_current_win()
  local calls = H.script({ plan = { H.plan } }, ON)
  keys(" ss")
  local s = H.session()
  T.eq({ "new", 0, panel.input_win }, { s.state, #calls, api.nvim_get_current_win() }, "the Message box, and no agent")
  for _, state in ipairs({ "new", "plan_review" }) do
    for _, w in ipairs({ win, panel.log_win, panel.input_win, panel.plan_win }) do
      api.nvim_set_current_win(w)
      keys(" ss")
      T.eq({ s, state, panel.input_win }, { H.session(), s.state, api.nvim_get_current_win() }, "the box, in the same session")
    end
    if state == "new" then
      api.nvim_set_current_win(panel.input_win)
      keys("ifix calc<CR>")
      H.idle()
    end
  end
  api.nvim_set_current_win(win)
  sherpa.panel()
  keys(" ss")
  T.eq({ true, panel.input_win }, { panel.is_open(), api.nvim_get_current_win() }, "a hidden sidebar comes back")
  T.eq({ 1, {} }, { #calls, T.notes }, "nothing is said, and no agent runs")
  vim.cmd("silent! Sherpa start something else")
  T.eq({ s, "fix calc" }, { H.session(), s.goal })
end)

T.test("keys: chat has no key, and the command takes the line or the selection", function()
  H.fixture()
  vim.g.mapleader = " "
  local calls = H.script({ plan = { H.plan }, ask = { { type = "answer", text = "ok" } } }, ON)
  vim.cmd.edit("calc.lua")
  local win = api.nvim_get_current_win()
  sherpa.start("fix calc")
  H.idle()
  T.eq("", vim.fn.maparg("<leader>sc", "x"))
  api.nvim_win_set_cursor(0, { 3, 0 })
  keys("Vjj:Sherpa chat<CR>")
  T.eq(panel.input_win, api.nvim_get_current_win())
  T.ok(H.title(panel.input_win):find("Message - Lines 3-5", 1, true))
  keys("iexplain<CR>")
  H.call(calls, 2)
  T.ok(calls[2].prompt:find("calc.lua lines 3 to 5:", 1, true))
  T.eq(nil, H.title(panel.input_win):find("Line", 1, true), "only that message is about it")
  api.nvim_set_current_win(win)
  api.nvim_win_set_cursor(0, { 4, 0 })
  keys(":Sherpa chat<CR>")
  keys("iand this?<CR>")
  H.call(calls, 3)
  T.ok(calls[3].prompt:find("calc.lua line 4:\n  return a - b", 1, true))
end)

T.test("keys: one key does everything that needs a yes, from the plan to the end", function()
  H.fixture()
  vim.g.mapleader = " "
  vim.cmd.edit("calc.lua")
  local calls = H.script({
    plan = { H.plan },
    step = { H.fix, { type = "done" } },
    review = { { type = "review", verdict = "approve", feedback = "Fine." } },
  }, ON)
  sherpa.start("fix calc")
  local s = H.idle()
  keys(" sa")
  H.idle()
  H.edit(s, 4, 4, { "  return b + a" })
  keys(" sa")
  H.idle()
  T.eq("review", calls[#calls].kind)
  keys(" sa")
  H.idle()
  T.eq({ "done", "  return b + a" }, { s.state, H.read("calc.lua")[4] })
  keys(" sa")
  T.eq("done", s.state, "and nothing when there is nothing left")
end)
