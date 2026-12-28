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

    -- A goal, and a question that has to be answered before there is a plan.
    t.keys("\\as")
    sees(t, "what do you want to build or change?")
    t.keys("Add a greeting module<CR>")
    sees(t, "─ Comms ──")
    sees(t, "─ Overview ──")
    sees(t, "Goal: Add a greeting module")
    sees(t, "decision needed")
    t.keys("\\aa")
    sees(t, "Which greeting style should the demo module use?")
    t.keys("2")
    sees(t, "Decision: ")

    -- The plan, in the Overview, and a question about it.
    sees(t, "○ 0. Plan, waiting for your approval")
    sees(t, "○ 1. Create greeting module")
    sees(t, "○ 2. Final Review")
    sees(t, "waiting for you: review the plan")
    t.keys("\\aq")
    sees(t, "Ask Agent or revise the plan")
    t.keys("Why one module?<CR>")
    sees(t, 'would answer "Why one module?" here.')

    -- Into Comms and the Overview with stock keys, and back.
    t.keys("<C-w>l")
    sees(t, "━ Comms ━━")
    t.keys("ggVjy")
    T.ok(t.lua("return vim.fn.getreg('\"')"):find("Goal: Add a greeting module", 1, true), "Comms can be yanked")
    t.keys("G") -- at the end it follows what comes in
    t.keys("<C-w>j")
    sees(t, "━ Overview ━━")
    t.keys("q")
    sees(t, "─ Overview ──")
    T.eq("main.lua", t.lua("return vim.fn.expand('%:t')"), "q goes back to the code")

    -- The first change: a preview that is not on disk, revised, then accepted.
    t.keys("\\aa")
    sees(t, "waiting for you: review the change")
    sees(t, '+   return "Hello, " .. name .. "!"')
    T.eq(nil, saved(), "a preview is not written")
    t.keys("\\aq")
    sees(t, "Ask Agent or revise the change")
    t.keys("Say who asked<CR>")
    sees(t, "-- Revised as requested: Say who asked")
    T.eq(nil, saved(), "nor is a revised one")
    t.keys("\\aa")
    sees(t, "Applied and saved: Create the greet module")
    T.eq(text({ "-- Revised as requested: Say who asked" }, GREET, { "return M" }), saved(), "accepting writes it")

    -- The second one: jump to it, ask about a selection, edit it by hand, have that reviewed.
    sees(t, "waiting for you: review the change")
    sees(t, "Proposed, not applied yet: Add a farewell function")
    local before = saved()
    t.keys("gg\\an")
    sees(t, "Agent: chunk 1 of 1 in sherpa_demo/greet.lua")
    t.keys("ggVj\\aq")
    t.keys("What is this?<CR>")
    sees(t, "[about sherpa_demo/greet.lua lines 1 to 2]")
    sees(t, 'a real agent would answer "What is this?" here.')
    t.keys("\\ae")
    sees(t, " EDIT  <leader>ae finish and review")
    t.keys("G?Goodbye<CR>ciwFarewell<Esc>")
    t.keys(":w<CR>")
    T.eq(before, saved(), "edit mode writes nothing")
    t.keys("\\ae")
    sees(t, "Demo review: your edit looks consistent")
    sees(t, '+   return "Farewell, "')
    T.eq(before, saved(), "nor does the end of it")
    t.keys("\\aa")
    sees(t, "Applied and saved: Add a farewell function")
    local after = text({ "-- Revised as requested: Say who asked" }, GREET, FAREWELL, { "return M" }):gsub("Goodbye", "Farewell")
    T.eq(after, saved(), "accepting writes the edited version")
    sees(t, "Final Review passed")
    T.eq("Hello, you!", dofile(file).greet("you"))
    T.eq("Farewell, you!", dofile(file).farewell("you"))
    healthy(t, "after the session")
    alone(t, box, "after the session")

    -- Out: Cancel changes nothing, Save & Exit leaves the code and no trace of the sidebar.
    t.keys("\\ax")
    sees(t, "Exit this Agent session?")
    t.keys("<Esc>")
    sees(t, "─ Overview ──")
    t.keys("\\ax")
    t.keys("j<CR>")
    sees(t, "Session ended. 2 accepted change(s) were kept.")
    T.eq({ 1, false }, t.lua("return { #vim.api.nvim_list_wins(), vim.bo.modified }"))
    T.ok(not t.screen():find("Comms", 1, true), "the sidebar is gone")
    T.eq(after, saved())

    -- The checks that the README points to.
    t.keys(":helptags " .. box.plugin .. "/doc<CR>")
    t.keys(":help :Sherpa<CR>")
    sees(t, ":Sherpa start [goal]")
    t.keys(":checkhealth sherpa<CR>")
    sees(t, "provider: fake (in-process demo, no agent is called)")
    sees(t, "mappings under <leader>a")
    T.ok(not t.screen():find("ERROR", 1, true), t.screen())
    quit(t, box)
  end)
  T.eq({
    ["main.lua"] = "local answer = 41\nreturn answer",
    ["sherpa_demo"] = "directory",
    ["sherpa_demo/greet.lua"] = saved(),
  }, tree(box.project), "the project has the accepted file and nothing else")
end)

T.test("vanilla: discard, cancel, Nuke and quitting in the middle leave no trace", function()
  local box = sandbox('require("sherpa").setup({ provider = "fake" })')
  vim.fn.writefile({ "local answer = 41" }, box.project .. "/main.lua")
  local clean = tree(box.project)
  -- The size of a terminal that nobody resized.
  with(box, "main.lua", 80, 24, function(t)
    sees(t, "local answer = 41")
    t.keys(":Sherpa start Add a greeting module<CR>")
    t.keys("\\ac")
    sees(t, "paused")
    t.keys("\\aa")
    sees(t, "decision needed")
    t.keys(":Sherpa decide 1<CR>")
    sees(t, "review the plan")
    t.keys("\\aa")
    sees(t, "review the change")
    t.keys("\\ad")
    sees(t, "Discarded, not applied")
    t.keys("\\aa")
    sees(t, "review the change")
    t.keys("\\aa")
    sees(t, "Applied and saved")
    sees(t, "review the change")
    T.ok(uv.fs_stat(box.project .. "/sherpa_demo/greet.lua"))
    t.keys("\\ax")
    t.keys("jj<CR>")
    sees(t, "Agent: nuked, 1 accepted change(s) in 1 file(s) taken back out")
    T.eq(clean, tree(box.project), "Nuke takes the file and its directory back out")
    T.eq("main.lua", t.lua("return vim.fn.expand('%:t')"), "and the window shows what it did before")

    -- Quit while a proposal is in the buffer in edit mode.
    t.keys(":Sherpa start Add a greeting module<CR>")
    sees(t, "decision needed")
    t.keys(":Sherpa decide 1<CR>")
    sees(t, "review the plan")
    t.keys("\\aa")
    sees(t, "review the change")
    t.keys("\\ae")
    sees(t, " EDIT ")
    t.keys(":w<CR>")
    healthy(t, "in edit mode")
    T.eq(false, t.lua([[
      for _, name in ipairs({ "SherpaEditSign", "SherpaUserEdit", "SherpaEditBadge", "SherpaEditHint" }) do
        local d = vim.api.nvim_get_hl(0, { name = name })
        if not (d.ctermfg or d.ctermbg) then
          return name
        end
      end
      return false
    ]]), "edit mode has its colors without termguicolors")
    alone(t, box, "in edit mode")
    quit(t, box)
  end)
  T.eq(clean, tree(box.project), "quitting writes nothing")
end)

T.test("vanilla: a refused write in edit mode never stops at a prompt in a narrow terminal", function()
  local box = sandbox('require("sherpa").setup({ provider = "fake" })')
  vim.fn.writefile({ "local answer = 41" }, box.project .. "/main.lua")
  local clean = tree(box.project)
  with(box, "main.lua", 60, 24, function(t)
    sees(t, "local answer = 41")
    t.keys(":Sherpa start Add a greeting module<CR>")
    sees(t, "decision needed")
    t.keys(":Sherpa decide 1<CR>")
    sees(t, "review the plan")
    t.keys("\\aa")
    sees(t, "Proposed, not applied yet")
    t.keys("\\ae")
    sees(t, " EDIT ")
    local text = t.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)")
    t.keys(":w<CR>")
    sees(t, "Agent: nothing was written.")
    T.ok(t.screen():find("<leader>ae finish", 1, true), "the badge has the key that the message may have no room for")
    T.eq(clean, tree(box.project), "nothing is on the disk")
    T.eq({ true, true, text }, t.lua([[
      local s = require("sherpa").session
      return { s.editing ~= nil, vim.bo.modified, vim.api.nvim_buf_get_lines(0, 0, -1, false) }
    ]]), "edit mode goes on with its text")
    quit(t, box)
  end)
  T.eq(clean, tree(box.project), "quitting writes nothing")
end)

T.test("vanilla: without any config or agent CLI the command is there and says what is missing", function()
  local box = sandbox()
  vim.fn.writefile({ "local answer = 41" }, box.project .. "/main.lua")
  with(box, "main.lua", 80, 24, function(t)
    sees(t, "local answer = 41")
    alone(t, box, "at the start")
    T.eq(vim.NIL, t.lua("return package.loaded.sherpa"), "nothing is loaded before it is used")
    T.eq("", t.lua("return vim.fn.maparg('<leader>as', 'n')"), "no mappings without setup()")
    t.keys(":Sherpa<CR>")
    sees(t, "what do you want to build or change?")
    t.keys("Fix it<CR>")
    sees(t, "agent command not found: claude")
    t.keys(":Sherpa exit keep<CR>")
    sees(t, "Session ended.")
    t.keys(":checkhealth sherpa<CR>")
    sees(t, "command 'claude' is not executable")
    alone(t, box, "at the end")
    quit(t, box)
  end)
end)
