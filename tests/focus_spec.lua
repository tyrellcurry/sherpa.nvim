-- The start key in a session that is open: from any window it goes to the Message box, and
-- that is all it does. With real keys, see tui.lua, also when lazy.nvim loads Sherpa on it.
local tui = require("tui")

local CODE = [[
vim.o.swapfile = false
vim.g.mapleader = " "
local d = vim.fn.tempname() vim.fn.mkdir(d, "p") vim.cmd.cd(d)
vim.fn.writefile({ "local M = {}", "", "function M.add(a, b)", "  return a - b", "end", "", "return M" }, "calc.lua")
vim.cmd.edit("calc.lua")
OPTS = { provider = "fake", providers = { fake = { script = function(req)
  CALLS = (CALLS or 0) + 1
  if req.kind == "plan" then
    return { response = { type = "plan", summary = "A plan.", steps = { { title = "Fix add" } } } }
  end
  return { delay = 400, response = { type = "answer", text = "Because of the sign." } }
end } } }
--- What must not change: the session, how often the agent was called, the draft with its
--- cursor and what it is about, and the messages of Neovim.
function KEPT()
  local chat, s = require("sherpa.chat"), require("sherpa").session
  FIRST = FIRST or s
  local text = vim.api.nvim_buf_get_lines(chat.buf, 0, -1, false)
  local P = require("sherpa.panel")
  local cursor = P.input_win and vim.api.nvim_win_get_cursor(P.input_win)
  return { s == FIRST, s.state, CALLS or 0, text, chat.context and chat.where(chat.context) or "", cursor or P.message.cursor, vim.fn.execute("messages"), P.log_lines() }
end
function AT()
  local P = require("sherpa.panel")
  local names = { [P.log_win or 0] = "chat", [P.input_win or 0] = "message", [P.plan_win or 0] = "overview" }
  return { names[vim.api.nvim_get_current_win()] or vim.fn.expand("%:t"), vim.api.nvim_get_mode().mode }
end
]]

local PLAIN = CODE .. [[
vim.cmd("runtime plugin/sherpa.lua")
require("sherpa").setup(OPTS)
]]

--- The hint is there in every window but the Message box.
local function hinted(t, yes, from)
  t.see((yes and "the key" or "no key") .. " for the Message box, " .. from, function(rows)
    return (tui.find(rows, "ss Focus chat") ~= nil) == yes and tui.find(rows, "sh Hide/Show Sherpa") and tui.find(rows, "sc Configure") and tui.find(rows, "sq Exit")
  end)
end

--- Press the start key in a window, and check that the Message box has the focus, that it can be
--- written in, and that nothing else changed.
local function to_message(t, from)
  if from ~= "another tab" then
    hinted(t, from ~= "message", "from " .. from)
  end
  local before = t.lua("return KEPT()")
  t.keys(" ss")
  T.eq({ "message", "n" }, t.lua("return AT()"), "from " .. from)
  T.eq({ true, true }, t.lua("return { vim.b.sherpa_chat, vim.bo.modifiable }"), "the textbox, from " .. from)
  T.eq(before, t.lua("return KEPT()"), "nothing else changes, from " .. from)
  hinted(t, false, "after it, from " .. from)
end

--- The first press, and then every window, before the goal and after it.
local function everywhere(t)
  t.keys(" ss")
  T.eq({ "message", "i" }, t.lua("return AT()"), "the first one starts a session, in the Message box")
  t.see("the greeting", function(rows)
    return tui.find(rows, "What are we working on today?") and tui.find(rows, "│ Your goal ")
  end)
  t.keys("one<C-j>two<Esc>")
  for round = 1, 2 do
    for _, from in ipairs({ { "<C-w>h", "calc.lua" }, { "", "message" }, { "<C-w>j", "overview" }, { "<C-w>k", "chat" } }) do
      t.keys(from[1])
      T.eq({ from[2], "n" }, t.lua("return AT()"))
      to_message(t, from[2])
    end
    -- What is typed next goes on where the cursor was left.
    t.keys("0ix<Esc>u")
    T.eq(round == 1 and { "one", "two" } or { "why this" }, t.lua("return KEPT()[4]"), "with undo")
    if round == 1 then
      t.keys("<CR>")
      t.see("the plan", function(rows)
        return tui.find(rows, "Plan proposed: A plan.")
      end)
      -- A draft about a selection, with the cursor in the middle of it.
      t.keys("<C-w>h3GVj:Sherpa chat<CR>why this<Esc>b")
      T.eq({ "Lines 3-4", { 1, 4 } }, t.lua("return { KEPT()[5], KEPT()[6] }"))
    end
  end
end

T.test("focus: the start key goes to the Message box from every window, and changes nothing else", function()
  tui.with(PLAIN, 120, 36, function(t)
    everywhere(t)
    t.keys("$b")
    T.eq({ 1, 4 }, t.lua("return KEPT()[6]"))
    -- Chat stays scrolled to where it is.
    t.lua("for i = 1, 30 do require('sherpa').session:log('agent', 'message ' .. i) end")
    t.keys("<C-w>kgg5j")
    local VIEW = "return vim.api.nvim_win_call(require('sherpa.panel').log_win, vim.fn.winsaveview)"
    local view = t.lua(VIEW)
    to_message(t, "chat")
    T.eq(view, t.lua(VIEW))

    -- Hidden, in another tab, and with the Message box closed.
    t.keys("<C-w>h:Sherpa panel<CR>")
    T.eq("calc.lua", t.lua("return AT()")[1])
    local before = t.lua("return KEPT()")
    t.keys(" ss")
    T.eq({ { "message", "n" }, before }, t.lua("return { AT(), KEPT() }"), "with the sidebar hidden")
    t.keys(":tabnew<CR>")
    to_message(t, "another tab")
    T.eq(1, t.lua("return vim.fn.tabpagenr()"))
    t.keys(":close<CR>")
    vim.wait(40)
    t.keys("<C-w>h")
    to_message(t, "the code, with the Message box closed")
    T.eq({ { "why this" }, { 1, 4 } }, t.lua("return { KEPT()[4], KEPT()[6] }"))

    -- A file that was opened in the window of Chat goes to the code.
    t.keys("<C-w>k:edit other.lua<CR>")
    vim.wait(40)
    T.eq({ "other.lua", "other.lua" }, t.lua("return { AT()[1], vim.fn.expand('%:t') }"))
    to_message(t, "a file that was opened in the window of Chat")
    T.ok(t.lua("return #vim.fn.win_findbuf(vim.fn.bufnr('other.lua'))") == 1, "the file is still open")
  end)
end)

T.test("focus: also while the agent works, and from Insert mode", function()
  tui.with(PLAIN, 120, 36, function(t)
    t.keys(" ssFix add<CR>")
    t.see("the plan", function(rows)
      return tui.find(rows, "Plan proposed: A plan.")
    end)
    t.keys("iwhy?<CR>")
    t.see("the loading bar", function(rows)
      return tui.find(rows, "||||")
    end)
    local calls = t.lua("return CALLS")
    t.keys("<C-w>h ss")
    T.eq({ { "message", "n" }, calls }, t.lua("return { AT(), CALLS }"), "the turn goes on")
    t.see("its answer", function(rows)
      return tui.find(rows, "Because of the sign.")
    end)
    -- With a key of the user for Insert mode, which <leader>ss is not.
    t.lua("vim.keymap.set('i', '<F2>', '<Cmd>Sherpa start<CR>')")
    local function f2()
      t.lua("vim.api.nvim_input('<F2>')")
      vim.wait(60)
    end
    t.keys("ia draft<Esc>b<C-w>hi")
    f2()
    T.eq({ { "message", "n" }, { 1, 2 } }, t.lua("return { AT(), KEPT()[6] }"), "the cursor of the draft stays")
    t.keys("A goes on")
    f2()
    t.keys("!")
    T.eq({ "message", "i" }, t.lua("return AT()"), "in the box already")
    T.eq({ "a draft goes on!" }, t.lua("return KEPT()[4]"))
    -- A goal in an open session is still refused.
    t.keys("<Esc>:Sherpa start another<CR>")
    T.ok(t.lua("return vim.fn.execute('messages')"):find("a session is already running", 1, true))
  end)
end)

--- What lazy.nvim does for an entry in `keys`: a mapping that takes itself away, sets the one
--- of the entry if it has one, loads the plugin and types the key again.
local STAND_IN = [[
vim.opt.rtp:remove(ROOT)
for _, mode in ipairs({ "n", "x" }) do
  vim.keymap.set(mode, "<leader>ss", function()
    for _, m in ipairs({ "n", "x" }) do
      vim.keymap.del(m, "<leader>ss")
      if RHS then
        vim.keymap.set(m, "<leader>ss", RHS, { desc = "Sherpa" })
      end
    end
    vim.opt.rtp:append(ROOT)
    vim.cmd("runtime plugin/sherpa.lua")
    require("sherpa").setup(OPTS)
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Ignore><leader>ss", true, true, true), "i", false)
  end, { expr = true, desc = "Sherpa" })
end
]]
local LAZY = [[
vim.opt.rtp:remove(ROOT)
vim.opt.rtp:prepend(LAZY)
vim.go.loadplugins = true -- it does nothing without this, and -u NONE turns it off
local tmp = vim.fn.tempname()
require("lazy").setup({ { dir = ROOT, name = "sherpa.nvim", opts = OPTS, keys = { { "<leader>ss", RHS, mode = { "n", "x" }, desc = "Sherpa" } } } }, {
  root = tmp .. "/plugins", lockfile = tmp .. "/lock.json", state = tmp .. "/state.json", defaults = { lazy = true },
  install = { missing = false }, checker = { enabled = false }, change_detection = { enabled = false }, rocks = { enabled = false },
})
]]

-- LAZY_NVIM is the path of a checkout of lazy.nvim. Without it only the stand-in is used:
-- the tests need no other plugin.
local function managed(fn)
  local managers = { ["a stand-in"] = STAND_IN, ["lazy.nvim"] = (vim.env.LAZY_NVIM or "") ~= "" and LAZY or nil }
  for name, manager in pairs(managers) do
    for _, rhs in ipairs({ "'<Cmd>Sherpa start<CR>'", "nil" }) do
      local child = string.format("ROOT, LAZY, RHS = %q, %q, %s\n", T.root, vim.env.LAZY_NVIM or "", rhs) .. CODE .. manager
      tui.with(child, 120, 36, function(t)
        T.eq(vim.NIL, t.lua("return package.loaded.sherpa"), name .. ": not loaded before the key")
        T.ok(t.lua("return vim.fn.maparg('<leader>ss', 'n') ~= ''"), name .. ": the key is there")
        T.eq(name == "lazy.nvim", t.lua("return package.loaded.lazy ~= nil"))
        fn(t, name)
      end)
    end
  end
end

T.test("focus: a plugin manager that loads Sherpa on the start key", function()
  managed(function(t, name)
    everywhere(t)
    T.ok(t.lua("return vim.fn.maparg('<leader>ss', 'n')"):find("Sherpa start", 1, true), name)
    t.keys(" sq")
    t.keys("j<CR>")
    T.eq(vim.NIL, t.lua("FIRST = nil return require('sherpa.panel').log_win"), "the session is over")
    t.keys(" ss")
    T.eq({ "message", "i" }, t.lua("return AT()"), name .. ": and the key starts the next one")
  end)
end)

T.test("focus: a plugin manager that loads Sherpa on the start key, with a selection", function()
  managed(function(t, name)
    local TEXT = "return { vim.api.nvim_buf_get_lines(vim.fn.bufnr('calc.lua'), 0, -1, false), vim.fn.getreg('\"') }"
    local before = t.lua(TEXT)
    t.keys("5GVkk ss")
    T.eq({ "message", "i" }, t.lua("return AT()"), name)
    t.see("what is selected", function(rows)
      return tui.find(rows, "╭─ Message - Lines 3-5 ──")
    end)
    T.eq({ before, 0 }, t.lua("return { (function() " .. TEXT .. " end)(), CALLS or 0 }"), name .. ": nothing is changed or sent")
    t.keys("Fix it<CR>")
    t.see("the plan for it", function(rows)
      return tui.find(rows, "[about calc.lua lines 3 to 5]") and tui.find(rows, "Plan proposed: A plan.") and tui.find(rows, "╭─ Message ──")
    end)
    -- The other key, that was not pressed, is there too.
    t.keys("<Esc><C-w>h ss")
    T.eq({ "message", "n" }, t.lua("return AT()"), name)
    t.keys("<C-w>h4GV ss")
    T.eq({ "message", "i" }, t.lua("return AT()"), name)
    t.see("the next selection", function(rows)
      return tui.find(rows, "╭─ Message - Line 4 ──")
    end)
  end)
end)

T.test("focus: the key that hides the sidebar is with the commands in every state, also when the user mapped it", function()
  local OWN = "vim.g.mapleader = ' ' vim.keymap.set({ 'n', 'x' }, '<leader>sh', '<Cmd>Sherpa panel<CR>', { desc = 'mine' })\n"
  for _, size in ipairs({ { 120, 36 }, { 80, 24 } }) do
    tui.with(OWN .. PLAIN, size[1], size[2], function(t)
      -- "Hide" alone does not say what. With five commands a narrow sidebar has the shorter label.
      local LABEL = "sh Hide/Show Sherpa"
      local FIVE = size[1] > 80 and LABEL or "sh Hide Sherpa"
      --- It is there, Status is at the bottom, and it does what it says.
      local function works(when, status, label)
        t.see("the key, " .. when, function(rows)
          local at, last = tui.find(rows, label), tui.find(rows, "Status  " .. status)
          return at and last and at < last and tui.find(rows, "<leader>") and tui.find(rows, "sq Exit")
        end)
        t.keys(" sh")
        T.eq(false, t.lua("return require('sherpa.panel').is_open()"), when)
        t.keys(" sh")
        t.see("the sidebar again, " .. when, function(rows)
          return tui.find(rows, LABEL) or tui.find(rows, FIVE) -- from the code, so with "ss" as well
        end)
      end
      t.keys(" ss")
      t.see("only the key for Normal mode", function(rows)
        return tui.find(rows, "<Esc> Normal mode") and not tui.find(rows, "sh Hide")
      end)
      t.keys("<Esc>")
      works("in a new session, in the Message box", "■", LABEL)
      t.keys(" ssiFix add<CR>")
      t.see("the plan", function(rows)
        return tui.find(rows, "sa Accept plan")
      end)
      works("with a plan to review", "■", LABEL)
      t.keys(" ssiwhy?<CR>")
      t.see("the work", function(rows)
        return tui.find(rows, "sx Cancel agent | sh Hide/Show Sherpa")
      end)
      t.keys("<C-w>h")
      works("while the agent works", "●", FIVE)
      T.eq("mine", t.lua("return vim.fn.maparg('<leader>sh', 'n', false, true).desc"))
    end)
  end
end)
