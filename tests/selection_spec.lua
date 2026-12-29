-- What is selected in the code, as what the next message is about: in the title of the Message
-- box while it is selected, and in what the agent gets. With real keys, see tui.lua.
local tui = require("tui")

local CHILD = [[
vim.o.swapfile = false
vim.o.mouse = "a"
vim.g.mapleader = " "
local d = vim.fn.tempname() vim.fn.mkdir(d, "p") vim.cmd.cd(d)
LINES = {}
for i = 1, 300 do LINES[i] = "line " .. i .. " of the file" end
vim.fn.writefile(LINES, "code.txt")
vim.fn.writefile({ "another", "file" }, "other.txt")
vim.cmd.edit("code.txt")
SENT = {}
OPTS = { provider = "fake", providers = { fake = { script = function(req)
  SENT[#SENT + 1] = req.extra.context or false
  PROMPT = req.prompt
  if req.kind == "plan" then
    return { response = { type = "plan", summary = "A plan.", steps = { { title = "Fix it" } } } }
  end
  return { response = { type = "answer", text = "Because." } }
end } } }
P, C = require("sherpa.panel"), require("sherpa.chat")
--- The title of the Message box as it is drawn, without its border.
function TITLE()
  local bar = vim.api.nvim_eval_statusline(vim.wo[P.input_win].winbar, { winid = P.input_win, use_winbar = true }).str
  return vim.trim((bar:gsub("[╭╮─]", "")))
end
function AT()
  local names = { [P.log_win or 0] = "chat", [P.input_win or 0] = "message", [P.plan_win or 0] = "overview" }
  return { names[vim.api.nvim_get_current_win()] or vim.fn.expand("%:t"), vim.api.nvim_get_mode().mode }
end
--- What a key must not change: the file and every register that s or d would write to.
function KEPT()
  local regs = {}
  for r in ('"0123-a'):gmatch(".") do regs[r] = vim.fn.getreg(r) end
  local buf = vim.fn.bufnr("code.txt")
  return { vim.deep_equal(LINES, vim.api.nvim_buf_get_lines(buf, 0, -1, false)), vim.bo[buf].modified, regs }
end
vim.fn.setreg('"', "mine")
]]
local PLAIN = CHILD .. [[
vim.cmd("runtime plugin/sherpa.lua")
require("sherpa").setup(OPTS)
]]
--- A session with an accepted goal, and the cursor in the code.
local OPEN = PLAIN .. [[
vim.schedule(function() require("sherpa").start("goal") end)
]]

local function title(t, want, why)
  local got
  vim.wait(1000, function()
    got = t.lua("return TITLE()")
    return got == want
  end, 10)
  T.eq(want, got, why)
end

local function open(fn)
  tui.with(OPEN, 120, 36, function(t)
    t.see("the plan", function(rows)
      return tui.find(rows, "Plan proposed: A plan.")
    end)
    T.eq({ "code.txt", "n" }, t.lua("return AT()"))
    fn(t)
  end)
end

--- Send what is in the box, and check that the agent gets exactly the lines of the title.
local function sends(t, first, last, why)
  local n = t.lua("return #SENT")
  t.keys("<CR>")
  T.wait(function()
    return t.lua("return #SENT") == n + 1 and t.lua("return require('sherpa').session.busy == nil")
  end, "the answer")
  local got = t.lua("local c = SENT[#SENT] return c and { c.file, c.start_line, c.end_line, c.lines } or false")
  if not first then
    return T.eq(false, got, why)
  end
  T.eq({ "code.txt", first, last, vim.list_slice(t.lua("return LINES"), first, last) }, got, why)
  T.ok(t.lua("return PROMPT"):find(table.concat(got[4], "\n"), 1, true), "the lines are in the prompt")
  title(t, "Message", "after sending")
end

local SELECT = {
  { "12GVjj", 12, 14, "V" },
  { "14GVkk", 12, 14, "V", "backwards" },
  { "12G4lvjh", 12, 13, "v" },
  { "13G4lvk", 12, 13, "v", "backwards" },
  { "12G2lv3l", 12, 12, "v", "in one line" },
  { "12G4l<C-v>jjh", 12, 14, "\22" },
  { "14G4l<C-v>kkl", 12, 14, "\22", "backwards" },
  { "12GV", 12, 12, "V", "one line" },
  { "12GVjjo", 12, 14, "V", "from the other end" },
}

local function lines(first, last)
  return "Message - " .. (first == last and "Line " .. first or "Lines " .. first .. "-" .. last)
end

T.test("selection: the title says which lines are selected, as they are selected", function()
  open(function(t)
    title(t, "Message", "nothing is selected")
    for _, s in ipairs(SELECT) do
      t.keys(s[1])
      title(t, lines(s[2], s[3]), s[1])
      T.eq({ "code.txt", s[4] }, t.lua("return AT()"), "the selection goes on")
      t.keys("<Esc>")
      title(t, "Message", "abandoned " .. s[1])
    end
    t.keys("12GV")
    title(t, "Message - Line 12")
    t.see("it at the left of the border", function(rows)
      return tui.find(rows, "╭─ Message - Line 12 ──")
    end)
    t.keys("jjjjjj")
    title(t, "Message - Lines 12-18")
    t.keys("kk")
    title(t, "Message - Lines 12-16")
    t.keys("/line 20 <CR>")
    title(t, "Message - Lines 12-20", "a search goes on with it")
    t.keys("<Esc>")
    -- The agent puts a change into the file above it. Before Neovim 0.12 only the end of the
    -- selection moves along with its line.
    t.keys("12GVj")
    title(t, "Message - Lines 12-13")
    t.lua("vim.api.nvim_buf_set_lines(0, 0, 0, false, { 'new', 'new' })")
    local from, to = unpack(t.lua("return { vim.fn.line('v'), vim.fn.line('.') }"))
    T.eq(15, to)
    title(t, lines(from, to), "lines that come in above")
    T.eq(t.lua("return vim.api.nvim_buf_get_lines(0, ...)", from - 1, to, false), t.lua("return C.context.lines"))
    t.keys("<Esc>u")
    -- Whatever ends it, it is not what the message is about.
    for _, key in ipairs({ "y", "<Esc>", "V", ":<C-u><Esc>" }) do
      t.keys("12GVj")
      title(t, "Message - Lines 12-13")
      t.keys(key)
      title(t, "Message", "after " .. key)
      T.eq({ "code.txt", "n" }, t.lua("return AT()"))
    end
    t.keys("gv")
    title(t, "Message - Lines 12-13", "gv")
    t.keys("d")
    title(t, "Message")
    t.keys("u")
  end)
end)

T.test("selection: the start key takes it to the box, and deletes and yanks nothing", function()
  open(function(t)
    for _, s in ipairs(SELECT) do
      local kept, sent = t.lua("return KEPT()"), t.lua("return #SENT")
      t.keys(s[1] .. " ss")
      T.eq({ "message", "i" }, t.lua("return AT()"), s[1])
      title(t, lines(s[2], s[3]), s[1])
      t.keys("why?<Esc>")
      T.eq({ kept, sent, "why?" }, t.lua("return { KEPT(), #SENT, C.text() }"), "nothing is changed or sent by " .. s[1])
      sends(t, s[2], s[3], s[1])
      t.keys("<C-w>h")
      T.eq({ "code.txt", "n" }, t.lua("return AT()"))
    end
    t.keys("gv")
    T.eq("V", t.lua("return AT()")[2], "the selection can be made again")
    t.keys("<Esc>")
  end)
end)

T.test("selection: window keys and the mouse take it along, <Esc> does not", function()
  open(function(t)
    -- A mapping can leave Visual mode by itself first.
    t.lua([[vim.keymap.set("x", "gz", "<Esc><C-w>l")]])
    for _, go in ipairs({ "<C-w>l", "<C-w>b", "<C-w>w", "gz" }) do
      t.keys("12GVj" .. go)
      T.ok(t.lua("return AT()")[1] ~= "code.txt", go)
      title(t, "Message - Lines 12-13", go)
      t.lua("vim.api.nvim_set_current_win(P.input_win)")
      t.keys("iwhy?<Esc>")
      sends(t, 12, 13, go)
      t.keys("<C-w>h")
    end
    -- A click, with the selection still there.
    t.keys("12GVj")
    local pos = t.lua("return vim.api.nvim_win_get_position(P.input_win)")
    t.keys(string.format("\27[<0;%d;%dM\27[<0;%d;%dm", pos[2] + 10, pos[1] + 3, pos[2] + 10, pos[1] + 3))
    T.eq({ "message", "n" }, t.lua("return AT()"))
    title(t, "Message - Lines 12-13", "a click")
    -- Back with nothing written: it was not needed.
    t.keys("<C-w>h")
    title(t, "Message", "back in the code")
    -- Typed at once, so that nothing scheduled can run between the keys.
    for _, k in ipairs({ "12GVj<Esc> ss", "12GVjy ss", "12GVj<Esc><C-w>b<C-w>k" }) do
      t.keys(k)
      T.eq("message", t.lua("return AT()")[1], k)
      title(t, "Message", k)
      t.keys("<C-w>h")
    end
  end)
end)

T.test("selection: a draft keeps its lines until others are taken to it, they are dropped or it is sent", function()
  open(function(t)
    t.keys("12GVj ssdraft one<Esc><C-w>h")
    title(t, "Message - Lines 12-13", "back in the code, with a draft")
    t.keys("20GVj")
    title(t, "Message - Lines 20-21", "what would be sent about now")
    t.keys("y")
    title(t, "Message - Lines 12-13", "yanked, so the draft is about what it was about")
    t.keys(" ss")
    T.eq({ "message", "n" }, t.lua("return AT()"), "the start key without a selection is as it was")
    title(t, "Message - Lines 12-13")
    t.keys("<C-w>h30GVj ss")
    T.eq({ "draft one", { "message", "i" } }, t.lua("return { C.text(), AT() }"), "the draft stays")
    title(t, "Message - Lines 30-31")
    t.keys(" goes on")
    T.eq("draft one goes on", t.lua("return C.text()"), "and is written at its end")
    t.see("the key that drops them", function(rows)
      return tui.find(rows, "<CR> send | <C-j> new line | <C-x> drop lines ──")
    end)
    t.keys("<C-x>")
    title(t, "Message", "dropped")
    T.eq({ "draft one goes on", { "message", "i" } }, t.lua("return { C.text(), AT() }"))
    T.eq("", t.lua("return vim.fn.maparg('<C-x>', 'i')"), "and the key is Neovim's again")
    t.see("no such key", function(rows)
      return tui.find(rows, "<CR> send | <C-j> new line ──")
    end)
    t.keys("<Esc>")
    sends(t, nil, nil, "no lines")
    t.keys("<C-w>h12GV sswhy<Esc>:Sherpa detach<CR>")
    title(t, "Message", "the command")
    sends(t, nil, nil, "no lines either")
  end)
end)

T.test("selection: nothing is taken from the sidebar or from what is not a file", function()
  open(function(t)
    t.keys("12GVj ssone two<C-j>three<Esc>")
    local draft = t.lua("return C.text()")
    -- In the box itself, in Chat and in the Overview.
    for _, go in ipairs({ "", "<C-w>k", "<C-w>j" }) do
      for _, select in ipairs({ "ggVG", "ggvj", "gg<C-v>j" }) do
        t.keys(go .. select)
        title(t, "Message - Lines 12-13", go .. select)
        t.keys(" ss")
        T.eq({ { "message", "n" }, draft }, t.lua("return { AT(), C.text() }"), go .. select)
        title(t, "Message - Lines 12-13", go .. select)
      end
    end
    t.keys("<C-w>h")
    local kept = t.lua("return KEPT()")
    t.keys(":help<CR>")
    t.keys("Vj ss")
    T.eq({ { "message", "n" }, draft, kept }, t.lua("return { AT(), C.text(), KEPT() }"), "a help page")
    title(t, "Message - Lines 12-13")
  end)
end)

T.test("selection: the title is about the lines that are sent, also when it is long or narrow", function()
  open(function(t)
    t.keys("51GVG ss")
    title(t, "Message - Lines 51-250", "no more than max_selection_lines")
    t.keys("why?<Esc>")
    sends(t, 51, 250)
    t.keys(":vertical resize 24<CR>")
    t.keys("<C-w>h120GV10j")
    title(t, "Lines 120-130", "never cut")
    t.keys("<Esc>:3,5fold<CR>3GV")
    title(t, "Lines 3-5", "a closed fold is selected as a whole")
    t.keys(" sswhy?<Esc>")
    sends(t, 3, 5)
  end)
end)

T.test("selection: ranges, other commands and a mapping of the user", function()
  open(function(t)
    t.keys("12GVj:Sherpa chat<CR>")
    title(t, "Message - Lines 12-13", ":'<,'>Sherpa chat")
    t.keys("why?<Esc>")
    sends(t, 12, 13)
    t.keys("<C-w>h12GVj:Sherpa start<CR>")
    T.eq({ "message", "i" }, t.lua("return AT()"))
    title(t, "Message - Lines 12-13", ":'<,'>Sherpa start")
    t.keys("<Esc><C-w>h:4,6Sherpa chat and this?<CR>")
    T.wait(function()
      return t.lua("return SENT[#SENT] and SENT[#SENT].start_line") == 4
    end, "a range that is sent at once")
    T.eq(6, t.lua("return SENT[#SENT].end_line"))
    t.lua([[vim.keymap.set("x", "<F2>", "<Cmd>Sherpa chat<CR>") vim.keymap.set("x", "<leader>ss", "<Esc>", { desc = "mine" }) require("sherpa").setup(OPTS)]])
    t.keys("12GVj")
    t.lua("vim.api.nvim_input('<F2>')")
    title(t, "Message - Lines 12-13", "<Cmd> in Visual mode")
    t.keys("<Esc><C-w>h20GV ss")
    T.eq({ "code.txt", "n" }, t.lua("return AT()"), "a mapping of the user stays")
    T.eq("mine", t.lua("return vim.fn.maparg('<leader>ss', 'x', false, true).desc"))
  end)
end)

T.test("selection: the first key of all starts a session about it", function()
  for _, s in ipairs({ SELECT[1], SELECT[4], SELECT[7] }) do
    tui.with(PLAIN, 120, 36, function(t)
      local kept = t.lua("return KEPT()")
      t.keys(s[1] .. " ss")
      T.eq({ "message", "i" }, t.lua("return AT()"))
      title(t, lines(s[2], s[3]), s[1])
      T.eq({ kept, 0 }, t.lua("return { KEPT(), #SENT }"), "nothing is changed, and nothing is sent")
      t.keys("Fix this")
      sends(t, s[2], s[3], "the goal is about it")
      t.see("it in Chat", function(rows)
        return tui.find(rows, "[about code.txt lines " .. s[2] .. " to " .. s[3] .. "]")
      end)
    end)
  end
end)

T.test("selection: a message that cannot be sent keeps its lines, and the end of the session drops them", function()
  tui.with(PLAIN .. "OPTS.providers.fake = nil OPTS.provider = 'claude' OPTS.providers.claude = { cmd = { 'sherpa-no-claude' } } require('sherpa').setup(OPTS)", 120, 36, function(t)
    t.keys("12GVj ssFix it<CR>")
    t.keys("<Esc>") -- a warning drops the keys that are typed ahead
    T.eq({ "Fix it", "new" }, t.lua("return { C.text(), require('sherpa').session.state }"))
    title(t, "Message - Lines 12-13")
    t.keys(":Sherpa stop<CR>")
    T.eq({ vim.NIL, "code.txt" }, t.lua("return { C.context or vim.NIL, AT()[1] }"))
    t.keys("20GVj<Esc> ss")
    title(t, "Message", "the next session")
    T.eq("", t.lua("return vim.v.errmsg"))
  end)
end)
