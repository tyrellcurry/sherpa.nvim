-- Sherpa as the only plugin of a stock Neovim: installed as a native package, in an empty
-- home, with no config but the documented setup() line and no program on the PATH. A real
-- terminal gets real keys, see tui.lua. RPC is only used to look at the result.
local tui = require("tui")
local uv = vim.uv

--- Write a throwaway home with Sherpa installed the way the README says.
--- @param init string|nil the init.lua, or none at all
local function sandbox(init)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  dir = uv.fs_realpath(dir)
  local box = {
    dir = dir,
    home = dir .. "/home",
    project = dir .. "/project",
    plugin = dir .. "/home/.local/share/nvim/site/pack/sherpa/start/sherpa.nvim",
  }
  for _, d in ipairs({ box.project, box.home .. "/.config/nvim", box.plugin, dir .. "/empty", dir .. "/tmp" }) do
    vim.fn.mkdir(d, "p")
  end
  -- What a clone has, without the history.
  for path, kind in vim.fs.dir(T.root, { depth = 10, skip = function(d) return d ~= ".git" end }) do
    local to = box.plugin .. "/" .. path
    if path == ".git" or path == "doc/tags" then
      to = nil
    elseif kind == "directory" then
      vim.fn.mkdir(to, "p")
    else
      assert(uv.fs_copyfile(T.root .. "/" .. path, to))
    end
  end
  if init then
    vim.fn.writefile({ init }, box.home .. "/.config/nvim/init.lua")
  end
  return box
end

--- Run `fn` with a Neovim in the sandbox. It is started like a user does, with `file`.
local function with(box, file, columns, lines, fn)
  tui.with(function(socket)
    return {
      "/usr/bin/env",
      "-i", -- nothing of this environment gets in: no PATH, no credentials, no NVIM_APPNAME
      "HOME=" .. box.home,
      "XDG_CONFIG_HOME=" .. box.home .. "/.config",
      "XDG_DATA_HOME=" .. box.home .. "/.local/share",
      "XDG_STATE_HOME=" .. box.home .. "/.local/state",
      "XDG_CACHE_HOME=" .. box.home .. "/.cache",
      "XDG_CONFIG_DIRS=" .. box.dir .. "/empty", -- nor what is installed for the whole system
      "XDG_DATA_DIRS=" .. box.dir .. "/empty",
      "TMPDIR=" .. box.dir .. "/tmp",
      "PATH=" .. box.dir .. "/empty",
      "TERM=xterm-256color",
      vim.v.progpath,
      "--listen",
      socket,
      file,
    }, box.project
  end, columns, lines, fn)
end

--- Modules without a file: Lua itself and what is compiled into Neovim.
local BUILTIN = {}
for name in ("_G bit coroutine debug ffi io jit lpeg luv math mpack os package string string.buffer table vim"):gmatch("%S+") do
  BUILTIN[name] = true
end

--- Everything that is loaded, or could be loaded, is stock Neovim or Sherpa.
local function alone(t, box, when)
  local found = t.lua([[
    local out = { paths = vim.api.nvim_list_runtime_paths(), runtime = vim.env.VIMRUNTIME }
    out.packages = vim.fn.globpath(vim.o.packpath, "pack/*/*/*", false, true)
    out.scripts = vim.tbl_map(function(s) return s.name end, vim.fn.getscriptinfo())
    out.available = vim.api.nvim_get_runtime_file("lua/*", true)
    out.modules, out.builtin = {}, {}
    for name in pairs(package.loaded) do
      local path = name:gsub("%.", "/")
      local files = vim.api.nvim_get_runtime_file("lua/" .. path .. ".lua", false)
      vim.list_extend(files, vim.api.nvim_get_runtime_file("lua/" .. path .. "/init.lua", false))
      vim.list_extend(out.modules, files)
      if #files == 0 then
        out.builtin[#out.builtin + 1] = name
      end
    end
    out.children = vim.api.nvim_get_proc_children(vim.uv.os_getpid())
    return out
  ]])
  -- The parsers that come with Neovim are in lib/nvim next to share/nvim/runtime.
  local real = uv.fs_realpath(found.runtime)
  local stock = { found.runtime, real, vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(real))) .. "/lib/nvim" }
  local function check(what, paths, others)
    for _, path in ipairs(paths) do
      local full = vim.fn.fnamemodify((path:gsub("^~", box.home)), ":p"):gsub("/$", "")
      full = uv.fs_realpath(full) or full
      local ok = false
      for _, root in ipairs(vim.list_extend({ box.plugin }, vim.list_extend(vim.deepcopy(stock), others or {}))) do
        root = uv.fs_realpath(root) or root
        ok = ok or full == root or vim.startswith(full, root .. "/")
      end
      T.ok(ok, string.format("%s: %s is neither Neovim nor Sherpa: %s", when, what, path))
    end
  end
  local config = box.home .. "/.config/nvim"
  check("runtime path", found.paths, { config, box.home .. "/.local/share/nvim/site" })
  check("package", found.packages)
  check("script", found.scripts, { config .. "/init.lua" })
  check("module that can be loaded", found.available)
  check("loaded module", found.modules)
  for _, name in ipairs(found.builtin) do
    T.ok(BUILTIN[name] or name:find("^vim%.") or name:find("^jit%.") or name:find("^table%."), when .. ": a module from elsewhere: " .. name)
  end
  T.ok(vim.tbl_contains(found.packages, box.plugin), when .. ": Sherpa is a package:\n" .. table.concat(found.packages, "\n"))
  T.eq({}, found.children, when .. ": no other process was started")
end

--- The files under a directory with their text, by relative path.
local function tree(dir)
  local out = {}
  for path, kind in vim.fs.dir(dir, { depth = 10 }) do
    out[path] = kind == "file" and table.concat(vim.fn.readfile(dir .. "/" .. path), "\n") or kind
  end
  return out
end

--- Wait for a text on the screen. In the sidebar it may be wrapped.
local function sees(t, text)
  t.see(text, function(rows)
    return t.screen():find(text, 1, true) or table.concat(rows, " "):gsub("%s+", " "):find(text, 1, true)
  end)
end

local function healthy(t, when)
  T.eq("", t.lua("return vim.v.errmsg"), when .. ": no error")
end

--- Quit with a command, and check that nothing is left behind.
local function quit(t, box)
  t.send(":qa<CR>")
  T.eq(0, t.exit_code(), "a clean exit")
  T.eq({}, vim.fn.glob(box.home .. "/.local/state/nvim/swap/*", false, true), "no swap file is left")
end

local GREET = {
  "local M = {}",
  "",
  "function M.greet(name)",
  '  return "Hello, " .. name .. "!"',
  "end",
  "",
}
local FAREWELL = {
  "function M.farewell(name)",
  '  return "Goodbye, " .. name .. "!"',
  "end",
  "",
}
local function text(...)
  local out = {}
  for _, part in ipairs({ ... }) do
    vim.list_extend(out, part)
  end
  return table.concat(out, "\n")
end

T.test("vanilla: Sherpa needs no other module, and guards the ones it knows about", function()
  for path, kind in vim.fs.dir(T.root, { depth = 10 }) do
    if kind == "file" and path:find("%.lua$") and (vim.startswith(path, "lua/") or vim.startswith(path, "plugin/")) then
      local src = table.concat(vim.fn.readfile(T.root .. "/" .. path), "\n")
      for name in src:gmatch("require%s*%(?%s*[\"']([^\"']+)") do
        T.ok(
          name:find("^sherpa") or src:find('package.loaded["' .. name .. '"] and', 1, true),
          path .. " requires " .. name .. " without a check that it is there"
        )
      end
    end
  end
end)

T.test("vanilla: another plugin or module would be noticed", function()
  local box = sandbox()
  with(box, "main.lua", 80, 24, function(t)
    alone(t, box, "before")
    t.lua("package.loaded.plenary = {}")
    local ok, err = pcall(alone, t, box, "now")
    T.ok(not ok and err:find("a module from elsewhere: plenary", 1, true), err)
    vim.fn.mkdir(box.home .. "/.local/share/nvim/site/pack/other/start/other.nvim/lua", "p")
    ok, err = pcall(alone, t, box, "now")
    T.ok(not ok and err:find("package is neither Neovim nor Sherpa: .*other%.nvim"), err)
  end)
end)

T.test("vanilla: a whole session with the default keys, as the only plugin", function()
  local box = sandbox('require("sherpa").setup({ provider = "fake" })')
  vim.fn.writefile({ "local answer = 41", "return answer" }, box.project .. "/main.lua")
  local file = box.project .. "/sherpa_demo/greet.lua"
  local function saved()
    return uv.fs_stat(file) and table.concat(vim.fn.readfile(file), "\n") or nil
  end

  with(box, "main.lua", 120, 40, function(t)
    -- Startup.
    sees(t, "local answer = 41")
    healthy(t, "at the start")
    T.eq("", t.lua("return vim.fn.execute('messages')"), "nothing is said at the start")
    alone(t, box, "at the start")
    T.eq(vim.NIL, t.lua("return vim.g.mapleader"), "the leader is the default one")
    T.eq(vim.NIL, t.lua("return package.loaded['sherpa.panel']"), "the interface is not loaded yet")
    t.keys(":Sherpa status<CR>")
    sees(t, "Agent: no session")

    -- Chat opens at once with a message box, and nothing runs before the goal is sent.
    t.keys("\\ss")
    sees(t, "What are we working on today? Let's make a plan.")
    sees(t, "│ Your goal ")
    sees(t, "<Esc> Normal mode")
    T.ok(not t.screen():find("<Tab>", 1, true), t.screen())
    sees(t, "╰─ <CR> send | <C-j> new line ──")
    sees(t, "─ Overview ─ Demo ──")
    T.eq("i", t.lua("return vim.api.nvim_get_mode().mode"))
    t.keys("Add a greeting<Esc>")
    sees(t, "sh Hide/Show Sherpa | sc Configure")
    sees(t, "sq Exit")
    t.keys("\\sc")
    sees(t, "Agent settings")
    sees(t, "[ ] Set as default")
    t.keys("<Esc>")
    T.wait(function()
      return t.lua("return vim.b.sherpa_chat == true and vim.api.nvim_get_mode().mode == 'n'")
    end, "the message box again")
    t.keys("a module<CR>")
    sees(t, "Goal: Add a greeting module")
    sees(t, "decision needed")
    T.eq({ true, "n" }, t.lua("return { vim.b.sherpa_chat, vim.api.nvim_get_mode().mode }"), "the cursor stays in the box, in Normal mode")
    sees(t, "╭─ Message ──")
    t.keys("\\sa")
    sees(t, "Which greeting style should the demo module use?")
    t.keys("2")
    sees(t, "Decision: ")

    -- The plan, in the Overview, and a question about it.
    sees(t, "○ 0. Plan, waiting for your approval")
    sees(t, "○ 1. Create greeting module")
    sees(t, "○ 2. Final Review")
    sees(t, "sa Accept plan")
    sees(t, "Ask or change plan. Press 'i' to write")
    t.keys("iWhy one module?<Tab>\127")
    T.ok(not t.screen():find("Agent settings", 1, true), "<Tab> is an ordinary key")
    t.keys("<CR>")
    sees(t, 'would answer "Why one module?" here.')
    sees(t, "review the plan")

    -- Into Chat and the Overview with stock keys, and back.
    t.keys("<C-w>k")
    sees(t, "━ Chat ━━")
    sees(t, "sh Hide/Show Sherpa | sc Configure | sq Exit")
    t.keys("\\ss")
    sees(t, "─ Chat ──")
    T.eq({ true, "n" }, t.lua("return { vim.b.sherpa_chat, vim.api.nvim_get_mode().mode }"), "the box from Chat")
    T.ok(not t.screen():find("Focus chat", 1, true), "and no key to go where the cursor is")
    t.keys("<C-w>k")
    t.keys("ggVjy")
    T.ok(t.lua("return vim.fn.getreg('\"')"):find("What are we working on today", 1, true), "Chat can be yanked")
    t.keys("G") -- at the end it follows what comes in
    t.keys("<C-w>j<C-w>j")
    sees(t, "━ Overview ━ Demo ━━")
    t.keys("q")
    sees(t, "─ Overview ─ Demo ──")
    T.eq("main.lua", t.lua("return vim.fn.expand('%:t')"), "q goes back to the code")

    -- The first change: text in the buffer that is not on disk, revised, then accepted.
    t.keys("\\sa")
    sees(t, "waiting for you: review the change")
    sees(t, '+   return "Hello, " .. name .. "!"')
    sees(t, " CHANGE  <leader>sa Accept change")
    T.eq(nil, saved(), "it is not written")
    t.keys("<C-w>l<C-w>b<C-w>k")
    t.keys("iSay who asked<CR>")
    sees(t, "-- As requested: Say who asked")
    T.eq(nil, saved(), "nor is a revised one")
    t.keys("\\sa")
    sees(t, "Applied and saved: Create the greet module")
    T.eq(text({ "-- As requested: Say who asked" }, GREET, { "return M" }), saved(), "accepting writes it")

    -- The second one: jump to it, ask about a selection, edit it by hand, have that reviewed.
    sees(t, "waiting for you: review the change")
    sees(t, "Proposed, not applied yet: Add a farewell function")
    local before = saved()
    t.keys("<C-w>hgg:Sherpa next_chunk<CR>")
    sees(t, "Agent: chunk 1 of 1 in sherpa_demo/greet.lua")
    t.keys("ggVj:Sherpa chat<CR>")
    sees(t, "Message - Lines 1-2")
    t.keys("What is this?<CR>")
    sees(t, "[about sherpa_demo/greet.lua lines 1 to 2]")
    sees(t, 'a real agent would answer "What is this?" here.')
    t.keys("<C-w>hG?Goodbye<CR>ciwFarewell<Esc>")
    sees(t, " YOUR EDIT  <leader>sa Review edits")
    t.keys(":w<CR>")
    sees(t, "Agent: not written, the change is not accepted.")
    T.eq(before, saved())
    t.keys("\\sa")
    sees(t, "Demo review: your edit looks consistent")
    sees(t, '+   return "Farewell, "')
    sees(t, "sa Accept edits")
    T.eq(before, saved(), "nor does a review write anything")
    t.keys("\\sa")
    sees(t, "Applied and saved: Add a farewell function")
    local after = text({ "-- As requested: Say who asked" }, GREET, FAREWELL, { "return M" }):gsub("Goodbye", "Farewell")
    T.eq(after, saved(), "accepting writes the edited version")
    sees(t, "Final Review passed")
    T.eq("Hello, you!", dofile(file).greet("you"))
    T.eq("Farewell, you!", dofile(file).farewell("you"))
    healthy(t, "after the session")
    alone(t, box, "after the session")

    -- Out: Cancel changes nothing, Save & Exit leaves the code and no trace of the sidebar.
    t.keys("\\sq")
    sees(t, "Exit this Agent session?")
    t.keys("<Esc>")
    sees(t, "─ Overview ─ Demo ──")
    t.keys("\\sq")
    t.keys("j<CR>")
    sees(t, "Session ended. 2 accepted change(s) were kept.")
    T.eq({ 1, false }, t.lua("return { #vim.api.nvim_list_wins(), vim.bo.modified }"))
    T.ok(not t.screen():find("Chat", 1, true), "the sidebar is gone")
    T.eq({ true, "", "", "", "" }, t.lua([[
      local function map(k) return vim.fn.maparg("<leader>s" .. k, "n") end
      return { map("s") ~= "", map("a"), map("c"), map("x"), map("q") }
    ]]), "and so are the keys of the session")
    T.eq(after, saved())

    -- The checks that the README points to.
    t.keys(":helptags " .. box.plugin .. "/doc<CR>")
    t.keys(":help :Sherpa<CR>")
    sees(t, "Sherpa start [goal]")
    t.keys(":checkhealth sherpa<CR>")
    sees(t, "provider: fake (in-process demo, no agent is called)")
    sees(t, "mappings under <leader>s")
    T.ok(not t.screen():find("ERROR", 1, true), t.screen())
    quit(t, box)
  end)
  T.eq({
    ["main.lua"] = "local answer = 41\nreturn answer",
    ["sherpa_demo"] = "directory",
    ["sherpa_demo/greet.lua"] = saved(),
  }, tree(box.project), "the project has the accepted file and nothing else")
end)

T.test("vanilla: a selection starts a session, and later goes with a message", function()
  local box = sandbox('require("sherpa").setup({ provider = "fake" })')
  local before = { "local answer = 41", "answer = answer + 1", "return answer" }
  vim.fn.writefile(before, box.project .. "/main.lua")
  with(box, "main.lua", 120, 40, function(t)
    sees(t, "local answer = 41")
    t.keys("2GV\\ss")
    sees(t, "╭─ Message - Line 2 ──")
    T.eq({ true, "i" }, t.lua("return { vim.b.sherpa_chat, vim.api.nvim_get_mode().mode }"))
    t.keys("Add a greeting module<CR>")
    sees(t, "[about main.lua line 2]")
    sees(t, "decision needed")
    t.keys("<C-w>hgg<C-v>jl")
    sees(t, "╭─ Message - Lines 1-2 ──")
    t.keys("G<C-w>l")
    sees(t, "╭─ Message - Lines 1-3 ──")
    t.lua("vim.api.nvim_set_current_win(require('sherpa.panel').input_win)")
    t.keys("iWhat is this?<CR>")
    sees(t, "[about main.lua lines 1 to 3]")
    sees(t, "╭─ Message ──")
    T.eq({ before, "" }, t.lua("return { vim.api.nvim_buf_get_lines(vim.fn.bufnr('main.lua'), 0, -1, false), vim.fn.getreg('\"') }"), "the code and the register")
    healthy(t, "after it")
    alone(t, box, "after it")
    t.keys(":Sherpa stop<CR>")
    T.eq(before, vim.fn.readfile(box.project .. "/main.lua"))
    quit(t, box)
  end)
end)

T.test("vanilla: asking for tests in the middle adds a task and moves nothing, and starting over asks first", function()
  local box = sandbox('require("sherpa").setup({ provider = "fake" })')
  vim.fn.writefile({ "local answer = 41" }, box.project .. "/main.lua")
  local KEPT = [[
    local s = require("sherpa").session
    local win = vim.fn.bufwinid(s.live and s.live.buf or -1)
    return { s.state, s:action().id, s.live ~= nil, s.proposal.user_edited, vim.api.nvim_buf_get_lines(s.proposal.bufnr, 0, -1, false),
      win > 0 and vim.api.nvim_win_get_cursor(win) }
  ]]
  local function count(t, what)
    return select(2, t.screen():gsub(vim.pesc(what), ""))
  end
  with(box, "main.lua", 120, 40, function(t)
    sees(t, "local answer = 41")
    t.keys(":Sherpa start Add a greeting module<CR>")
    sees(t, "decision needed")
    t.keys(":Sherpa decide 1<CR>")
    sees(t, "review the plan")
    t.keys("\\sa")
    sees(t, "review the change")
    t.keys("<C-w>t:Sherpa goto<CR>")
    t.keys("O-- mine<Esc>")
    sees(t, " YOUR EDIT ")
    local before = t.lua(KEPT)
    for _, text in ipairs({ "add tests", "please update the tests" }) do
      t.keys("\\ssi" .. text .. "<CR>")
      sees(t, text == "add tests" and "Plan updated: added Update tests." or "it has that already.")
      sees(t, "waiting for you: your edits need a review")
      T.eq(before, t.lua(KEPT), text)
      for _, row in ipairs({ "▶ 1. Create greeting module", "○ 2. Update tests", "○ 3. Final Review", "<leader>", "sa Review edits | sh Hide/Show Sherpa" }) do
        sees(t, row)
      end
      T.eq({ 1, 0 }, { count(t, "Final Review"), count(t, "waiting for your approval") }, t.screen())
    end
    t.keys("istart over<CR>")
    sees(t, "sa Replace plan")
    t.keys("\\sa")
    sees(t, "Replace the plan?")
    sees(t, "Your edits to the change are not accepted and will be lost.")
    t.keys("<Esc>")
    sees(t, "sa Review edits")
    T.eq(before, t.lua(KEPT), "the plan was kept")

    -- Every task gets its turn, and the tests come before the Final Review.
    t.keys("\\sa")
    sees(t, "Demo review")
    t.keys("\\sa")
    sees(t, "Add a farewell function")
    sees(t, "sa Accept change")
    t.keys("\\sa")
    sees(t, "Cover the greeting")
    sees(t, "▶ 2. Update tests")
    t.keys("\\sa")
    sees(t, "Final Review passed")
    healthy(t, "after the session")
    t.keys(":Sherpa exit keep<CR>")
    sees(t, "3 accepted change(s) were kept")
    quit(t, box)
  end)
  T.ok(uv.fs_stat(box.project .. "/sherpa_demo/greet_spec.lua"))
end)

T.test("vanilla: discard, cancel, Nuke and quitting in the middle leave no trace", function()
  local box = sandbox('require("sherpa").setup({ provider = "fake" })')
  vim.fn.writefile({ "local answer = 41" }, box.project .. "/main.lua")
  local clean = tree(box.project)
  -- The size of a terminal that nobody resized.
  with(box, "main.lua", 80, 24, function(t)
    sees(t, "local answer = 41")
    t.keys(":Sherpa start Add a greeting module<CR>")
    sees(t, "sx Cancel agent")
    sees(t, "sh Hide Sherpa") -- all of it, also at this size
    sees(t, "sc Setup | sq Exit")
    t.keys("\\sx")
    sees(t, "no plan yet")
    t.keys("<C-w>k")
    sees(t, "sa Make plan")
    sees(t, "sh Hide Sherpa | sc Setup | sq Exit")
    t.keys("<C-w>j")
    T.ok(not t.screen():find("Cancel agent", 1, true), t.screen())
    t.keys("\\sa")
    sees(t, "decision needed")
    t.keys(":Sherpa decide 1<CR>")
    sees(t, "review the plan")
    t.keys("\\sa")
    sees(t, "review the change")
    t.keys(":Sherpa discard<CR>")
    sees(t, "Discarded, not applied")
    t.keys("\\sa")
    sees(t, "review the change")
    -- Asking the agent to drop it only asks for a confirmation.
    t.keys(":Sherpa chat<CR>")
    t.keys("drop this<CR>")
    sees(t, "sa Discard change")
    t.keys("\\sa")
    sees(t, "Discard the change?")
    t.keys("<Esc>")
    t.keys("iwhy?<CR>")
    sees(t, "Accept change")
    t.keys("\\sa")
    sees(t, "Applied and saved")
    sees(t, "review the change")
    T.ok(uv.fs_stat(box.project .. "/sherpa_demo/greet.lua"))
    t.keys("\\sq")
    t.keys("jj<CR>")
    sees(t, "Agent: nuked, 1 accepted change(s) in 1 file(s) taken back out")
    T.eq(clean, tree(box.project), "Nuke takes the file and its directory back out")
    T.eq("main.lua", t.lua("return vim.fn.expand('%:t')"), "and the window shows what it did before")

    -- Quit while a proposal is in the buffer.
    t.keys(":Sherpa start Add a greeting module<CR>")
    sees(t, "decision needed")
    t.keys(":Sherpa decide 1<CR>")
    sees(t, "review the plan")
    t.keys("\\sa")
    sees(t, " CHANGE ")
    healthy(t, "with a change under review")
    T.eq(false, t.lua([[
      for _, name in ipairs({ "SherpaEditSign", "SherpaUserEdit", "SherpaEditBadge", "SherpaEditHint" }) do
        local d = vim.api.nvim_get_hl(0, { name = name })
        if not (d.ctermfg or d.ctermbg) then
          return name
        end
      end
      return false
    ]]), "the colors are there without termguicolors")
    alone(t, box, "with a change under review")
    quit(t, box)
  end)
  T.eq(clean, tree(box.project), "quitting writes nothing")
end)

T.test("vanilla: files that are opened from the sidebar go to the code, and the sidebar hides and shows", function()
  local box = sandbox('require("sherpa").setup({ provider = "fake" })')
  vim.fn.writefile({ "local answer = 41", "return answer" }, box.project .. "/main.lua")
  vim.fn.writefile({ "some notes" }, box.project .. "/notes.txt")
  -- With a directory listing, there is no window with a file, as with a dashboard.
  with(box, ".", 120, 40, function(t)
    local function windows()
      return t.lua([[
        return vim.tbl_map(function(w)
          local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(w))
          return (w == vim.api.nvim_get_current_win() and "*" or "") .. (name:find("^sherpa:") and name or vim.fs.basename(name))
        end, vim.tbl_filter(function(w)
          return vim.api.nvim_win_get_config(w).relative == ""
        end, vim.api.nvim_tabpage_list_wins(0)))
      ]])
    end
    -- Before Neovim 0.12 the listing is netrw, which leaves a message of its own behind.
    local function no_error(when)
      local err = t.lua("return vim.v.errmsg")
      T.ok(err == "" or err == "E31: No such mapping", when .. ": " .. err)
    end
    t.keys("\\ssa draft<Esc><C-w>k")
    for _, open in ipairs({
      { ":edit main.lua<CR>", "main.lua" },
      { "<C-w>j:buffer 1<CR>:edit notes.txt<CR>", "notes.txt" },
      { "<C-w>b:edit .<CR>/main<CR><CR>", "main.lua" },
      { "<C-w>t<C-w>l:find notes.txt<CR>", "notes.txt" },
    }) do
      t.keys(open[1])
      vim.wait(60)
      T.eq({ "*" .. open[2], "sherpa://activity", "sherpa://message", "sherpa://plan" }, windows(), open[1])
      no_error(open[1])
    end
    sees(t, "a draft")
    sees(t, "What are we working on today? Let's make a plan.")
    t.keys("\\sh")
    T.eq({ "*notes.txt" }, windows())
    T.eq(120, t.lua("return vim.api.nvim_win_get_width(0)"))
    t.keys("\\sh")
    T.eq({ "*notes.txt", "sherpa://activity", "sherpa://message", "sherpa://plan" }, windows())
    t.keys("\\sh\\ss")
    T.eq({ "notes.txt", "sherpa://activity", "*sherpa://message", "sherpa://plan" }, windows())
    sees(t, "a draft")
    t.keys("\\sh")
    T.eq({ "*notes.txt" }, windows())
    alone(t, box, "in the end")
    no_error("in the end")
    quit(t, box)
  end)
end)

T.test("vanilla: a refused write or quit never stops at a prompt in a narrow terminal, and nothing is lost", function()
  local box = sandbox('require("sherpa").setup({ provider = "fake" })')
  vim.fn.writefile({ "local answer = 41" }, box.project .. "/main.lua")
  local clean = tree(box.project)
  for _, columns in ipairs({ 60, 40 }) do
    with(box, "main.lua", columns, 24, function(t)
      sees(t, "local answer = 41")
      t.keys(":Sherpa start Add a module<CR>")
      sees(t, "sa Answer")
      sees(t, "sq Exit")
      t.keys(":<CR>") -- would have to answer a hit-enter prompt
      t.keys(":Sherpa decide 1<CR>")
      sees(t, "sa Accept")
      t.keys("\\sa")
      sees(t, " CHANGE ")
      t.keys(":w<CR>")
      sees(t, "Agent: not written")
      T.ok(t.screen():find("sa Accept", 1, true), "the key that the message may have no room for:\n" .. t.screen())
      T.eq(clean, tree(box.project), "nothing is on the disk")
      t.keys("ggO-- mine<Esc>")
      sees(t, " YOUR EDIT ")
      local mine = t.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)")
      T.eq("-- mine", mine[1])
      for _, how in ipairs({ ":w", ":wa", ":up" }) do
        t.keys(how .. "<CR>")
        T.eq({ true, mine }, t.lua("return { vim.bo.modified, vim.api.nvim_buf_get_lines(0, 0, -1, false) }"), how)
        T.eq(clean, tree(box.project), how)
      end
      -- Neovim has its own message for this one, and it is longer than such a screen.
      for _, how in ipairs({ ":qa", ":wqa", ":xa" }) do
        t.send(how .. "<CR>")
        t.settle()
        T.eq({ true, mine }, t.lua([[
          local s = require("sherpa").session
          return { s.live ~= nil, vim.api.nvim_buf_get_lines(s.live.buf, 0, -1, false) }
        ]]), how .. " does not quit")
        T.eq(clean, tree(box.project), how)
      end
      t.send(":qa!<CR>")
      T.eq(0, t.exit_code())
    end)
    T.eq(clean, tree(box.project), "quitting writes nothing")
  end
end)

T.test("vanilla: without any config or agent CLI the command is there and says what is missing", function()
  local box = sandbox()
  vim.fn.writefile({ "local answer = 41" }, box.project .. "/main.lua")
  with(box, "main.lua", 80, 24, function(t)
    sees(t, "local answer = 41")
    alone(t, box, "at the start")
    T.eq(vim.NIL, t.lua("return package.loaded.sherpa"), "nothing is loaded before it is used")
    T.eq("", t.lua("return vim.fn.maparg('<leader>ss', 'n')"), "no mappings without setup()")
    t.keys(":Sherpa<CR>")
    sees(t, "claude is not on your PATH. Install it and log in, or choose another agent with <leader>sc.")
    t.keys("Fix it<CR>")
    sees(t, "Choose another agent with <leader>sc, or install it.")
    T.eq("i", t.lua("return vim.api.nvim_get_mode().mode"))
    t.keys("<Esc>\\sc")
    sees(t, "claude is not on your PATH. Install it")
    t.keys("<CR>")
    sees(t, "codex is not on your PATH")
    t.keys("j<CR>")
    sees(t, "Provider   Codex")
    t.keys("<Esc>")
    sees(t, "─ Overview ─ Codex")
    T.eq("Fix it", t.lua("return require('sherpa.chat').text()"), "the goal is still there")
    t.keys(":Sherpa exit keep<CR>")
    sees(t, "Session ended.")
    t.keys(":checkhealth sherpa<CR>")
    sees(t, "command 'claude' is not executable")
    alone(t, box, "at the end")
    quit(t, box)
  end)
end)
