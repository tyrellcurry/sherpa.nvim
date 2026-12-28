--- A second Neovim in a pty: it gets real keys, its screen is read back, and what is not
--- on the screen (cursor, mode, registers) is asked over RPC. Headless Neovim itself
--- draws no floats and sends no CursorMoved.
local M = {}

--- @param child string|function Lua that the other Neovim runs at its start, or a function
--- that gets the socket to listen on and returns the command to run instead, and where
function M.open(child, columns, lines)
  -- Older versions give the terminal the size of its window, so that has to be right too.
  vim.o.columns, vim.o.lines, vim.o.laststatus, vim.o.cmdheight = columns, lines + 2, 2, 1
  vim.cmd("silent tabnew | silent tabonly")
  local win = vim.api.nvim_get_current_win()
  for name, value in pairs({ statuscolumn = "", number = false, relativenumber = false, signcolumn = "no", foldcolumn = "0" }) do
    vim.api.nvim_set_option_value(name, value, { win = win })
  end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_win_set_buf(win, buf)
  -- A socket path has to be short.
  local socket = string.format("/tmp/sherpa-%d-%d.sock", vim.uv.os_getpid(), vim.uv.hrtime() % 1e6)
  local cmd, cwd
  if type(child) == "function" then
    cmd, cwd = child(socket)
  else
    local init = vim.fn.tempname() .. ".lua"
    vim.fn.writefile(vim.split(string.format("vim.opt.rtp:prepend(%q)\n", T.root) .. child, "\n"), init)
    cmd = { vim.v.progpath, "-u", "NONE", "-i", "NONE", "--listen", socket, "-S", init }
  end
  local code
  local opts = { width = columns, height = lines, cwd = cwd, on_exit = function(_, c)
    code = c
  end }
  local job
  if vim.fn.has("nvim-0.11") == 1 then
    job = vim.fn.jobstart(cmd, vim.tbl_extend("error", opts, { term = true }))
  else
    job = vim.fn.termopen(cmd, opts)
  end
  local t = {}
  local chan
  local function connect()
    if not chan then
      T.wait(function()
        local ok, c = pcall(vim.fn.sockconnect, "pipe", socket, { rpc = true })
        chan = ok and c > 0 and c or nil
        return chan
      end, "the other Neovim")
      T.wait(function()
        return vim.rpcrequest(chan, "nvim_get_vvar", "vim_did_enter") == 1
      end, "its start")
      local size = vim.rpcrequest(chan, "nvim_exec_lua", "return { vim.o.columns, vim.o.lines }", {})
      T.eq({ columns, lines }, size, "the other Neovim has the size that was asked for")
    end
  end
  --- Only this call is answered at a hit-enter prompt. Any other one would wait for ever.
  local function no_prompt(when)
    connect()
    if vim.rpcrequest(chan, "nvim_get_mode").mode:find("^r") then
      error("Neovim waits at a prompt" .. when .. ":\n" .. t.screen(), 3)
    end
  end
  --- Run Lua in the other Neovim and get its value.
  function t.lua(code, ...)
    no_prompt("")
    return vim.rpcrequest(chan, "nvim_exec_lua", code, { ... })
  end
  --- Type keys without waiting, for those that end the other Neovim.
  function t.send(k)
    vim.fn.chansend(job, vim.api.nvim_replace_termcodes(k, true, false, true))
  end
  --- Type keys. Returns when they are all handled.
  function t.keys(k)
    connect() -- keys that are typed before it has started are not handled like typed ones
    t.send(k)
    vim.wait(k:find("<Esc>$") and 75 or 15) -- until Neovim knows that no other key begins with it
    no_prompt(" after " .. k)
    t.lua("return 1")
  end
  --- Answer the prompts of Neovim itself until there is none.
  function t.settle()
    connect()
    for _ = 1, 20 do
      vim.wait(40)
      if not vim.rpcrequest(chan, "nvim_get_mode").mode:find("^r") then
        return
      end
      t.send("<CR>")
    end
    error("Neovim still waits at a prompt:\n" .. t.screen(), 2)
  end
  --- Wait until the other Neovim has ended by itself, and get its exit code.
  function t.exit_code()
    -- Not with jobwait(): Neovim 0.10 does not read the terminal while it waits.
    vim.wait(5000, function()
      return code ~= nil
    end, 10)
    return code
  end
  --- The rows of the sidebar, without the code and the separator at its left.
  function t.rows()
    local out = {}
    for _, l in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
      out[#out + 1] = vim.trim(l:match("│(.*)$") or l:match("├(.*)$") or "")
    end
    return out
  end
  function t.screen()
    return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
  end
  function t.close()
    if chan then
      pcall(vim.fn.chanclose, chan)
    end
    vim.fn.jobstop(job)
    vim.wait(1000, function()
      return vim.fn.jobwait({ job }, 0)[1] ~= -1
    end)
    vim.fn.delete(socket)
  end
  --- Wait for a screen that `check` accepts.
  function t.see(what, check)
    local ok = vim.wait(4000, function()
      return check(t.rows()) and true or false
    end, 20)
    T.ok(ok, what .. ", but the screen is:\n" .. t.screen())
  end
  return t
end

--- Run `fn` with a new screen, and take the other Neovim down whatever happens.
function M.with(child, columns, lines, fn)
  local t = M.open(child, columns, lines)
  local ok, err = xpcall(fn, debug.traceback, t)
  t.close()
  T.ok(ok, err)
end

function M.find(rows, text)
  for i, r in ipairs(rows) do
    if r:find(text, 1, true) then
      return i
    end
  end
end

return M
