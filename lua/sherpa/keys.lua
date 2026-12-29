--- The default mappings, all under one prefix. The one that starts Sherpa is there from
--- setup() on. The others only exist while a session is open, and the one that cancels only
--- while the agent works. A key that is already mapped is left alone, and wherever a key is
--- shown the command stands in for one that is missing.
local config = require("sherpa.config")

local M = {}

M.list = {
  { name = "start", key = "s", modes = { "n" }, command = "start", desc = "start a session, or go to its Message box" },
  { name = "accept", key = "a", modes = { "n" }, command = "accept", desc = "do what the Overview says is next" },
  { name = "cancel", key = "x", modes = { "n" }, command = "cancel", desc = "cancel the agent", working = true },
  { name = "settings", key = "c", modes = { "n" }, command = "settings", desc = "choose the provider, the model and the effort" },
  { name = "exit", key = "q", modes = { "n" }, command = "exit", desc = "exit the session" },
}

M.skipped = {} -- "n <leader>sa" for each key that something else has
local ours = {} -- list of { mode, lhs, rhs }
local open = false -- whether a session is open
local working = false -- whether its agent works
local turn = 0 -- counts when that changed
-- How long the key that cancels outlives the turn. Pressed as the agent gets done, <leader>s
-- without a mapping would be Neovim's own s, which changes the text under the cursor.
local GRACE_MS = 1000

local function prefix()
  local m = config.options.mappings
  return m and m.prefix or nil
end

local function raw(lhs)
  return vim.api.nvim_replace_termcodes(lhs, true, true, true)
end

local function find(maps, lhs)
  local want = raw(lhs)
  for _, m in ipairs(maps) do
    if m.lhsraw == want or m.lhsrawalt == want then
      return m
    end
  end
end

--- What a key does in every buffer, also when the current buffer has its own mapping.
local function global(mode, lhs)
  return find(vim.api.nvim_get_keymap(mode), lhs)
end

local function runs(map, command)
  return map ~= nil and type(map.rhs) == "string" and map.rhs:find("Sherpa " .. command, 1, true) ~= nil
end

local function add(k)
  local lhs = prefix() .. k.key
  for _, mode in ipairs(k.modes) do
    local existing = global(mode, lhs)
    if runs(existing, k.command) then
      -- The user, or a plugin manager, maps it to the same thing.
    elseif existing then
      if not vim.tbl_contains(M.skipped, mode .. " " .. lhs) then
        table.insert(M.skipped, mode .. " " .. lhs)
      end
    else
      -- Typed from visual mode, so that the command gets the '<,'> range.
      local rhs = mode == "x" and (":Sherpa " .. k.command .. "<CR>") or ("<Cmd>Sherpa " .. k.command .. "<CR>")
      vim.keymap.set(mode, lhs, rhs, { silent = true, desc = "Agent: " .. k.desc })
      table.insert(ours, { mode = mode, lhs = lhs, command = k.command, desc = "Agent: " .. k.desc })
    end
  end
end

--- Take back the mapping of a command, or all of them. One that was changed since stays.
local function remove(command)
  for i = #ours, 1, -1 do
    local m = ours[i]
    if not command or m.command == command then
      local now = global(m.mode, m.lhs)
      if runs(now, m.command) and now.desc == m.desc then
        pcall(vim.keymap.del, m.mode, m.lhs)
      end
      table.remove(ours, i)
    end
  end
end

local function apply()
  M.skipped = {}
  if not prefix() then
    return
  end
  for _, k in ipairs(M.list) do
    if k.name == "start" or (open and (working or not k.working)) then
      add(k)
    end
  end
end

function M.setup()
  remove()
  apply()
end

--- A session was opened or closed.
function M.session(is_open)
  if open ~= is_open then
    open, working, turn = is_open, false, turn + 1
    remove()
    apply()
  end
end

--- The agent of the open session works, or not.
function M.working(is_working)
  if not open or working == is_working then
    return
  end
  working, turn = is_working, turn + 1
  if working then
    remove("cancel")
    for _, k in ipairs(prefix() and M.list or {}) do
      if k.working then
        add(k)
      end
    end
  else
    local ended = turn
    vim.defer_fn(function()
      if turn == ended then
        remove("cancel")
      end
    end, GRACE_MS)
  end
end

--- How to do something from Normal mode: the key, or the command when there is no key.
--- @return string label, string stem what it shares with the others, string rest
function M.label(name)
  for _, k in ipairs(M.list) do
    if k.name == name then
      local lhs = prefix() and prefix() .. k.key
      if lhs and runs(global("n", lhs), k.command) then
        return lhs, prefix(), k.key
      end
      return ":Sherpa " .. k.command, ":Sherpa", k.command
    end
  end
end

--- Every default key that something else has, also the ones of a session that is not open yet
--- and the ones that a buffer maps for itself.
--- @return string[] taken, string[] shadowed
function M.conflicts()
  local taken, shadowed = {}, {}
  if not prefix() then
    return taken, shadowed
  end
  for _, k in ipairs(M.list) do
    local lhs = prefix() .. k.key
    for _, mode in ipairs(k.modes) do
      local map = global(mode, lhs)
      if map and not runs(map, k.command) then
        table.insert(taken, mode .. " " .. lhs)
      end
      for _, buf in ipairs(vim.api.nvim_list_bufs()) do
        local own = vim.api.nvim_buf_is_loaded(buf) and find(vim.api.nvim_buf_get_keymap(buf, mode), lhs)
        if own and not runs(own, k.command) then
          table.insert(shadowed, string.format("%s %s in %s", mode, lhs, vim.fn.bufname(buf) ~= "" and vim.fn.bufname(buf) or "buffer " .. buf))
        end
      end
    end
  end
  return taken, shadowed
end

return M
