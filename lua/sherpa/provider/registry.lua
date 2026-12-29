--- The adapters, by name, and the providers they make together with the config. An adapter
--- knows one kind of agent, see |sherpa-adapter| for its fields. A provider is what the user
--- chooses: every adapter that can run by itself is one, and `providers` in setup() changes
--- those or adds others, whose `format` is the name of the adapter they use.
local config = require("sherpa.config")

local M = {}

local BUILTIN = { "claude", "codex", "text", "fake" } -- in the order they are offered

local adapters = {}
M.adapters = adapters -- for the tests, which take out again what they registered
for _, name in ipairs(BUILTIN) do
  adapters[name] = require("sherpa.provider." .. name)
end

local function strings(v)
  if type(v) ~= "table" or not vim.islist(v) then
    return false
  end
  for _, s in ipairs(v) do
    if type(s) ~= "string" then
      return false
    end
  end
  return true
end

--- Whether `v` is a list of what can be chosen: names, or tables with an `id` and a `note`.
local function choices(v)
  return type(v) == "table" and vim.islist(v) and strings(vim.tbl_map(function(item)
    if type(item) ~= "table" then
      return item
    end
    return (item.note == nil or type(item.note) == "string") and item.id or false
  end, v))
end

--- What is wrong with an adapter, or nil.
local function problem(a)
  if type(a) ~= "table" then
    return "an adapter is a table"
  elseif (type(a.parser) == "function") == (type(a.run) == "function") then
    return "it needs one function, `parser` for a command or `run` for anything else"
  elseif a.name ~= nil and type(a.name) ~= "string" then
    return "`name` is a string"
  elseif a.cmd ~= nil and type(a.cmd) ~= "function" and not (strings(a.cmd) and a.cmd[1]) then
    return "`cmd` is a list of strings or a function"
  end
  for _, what in ipairs({ "model", "effort" }) do
    local spec = a[what]
    if spec ~= nil then
      if type(spec) ~= "table" then
        return "`" .. what .. "` is a table"
      elseif spec.flags ~= nil and not (strings(spec.flags) and spec.flags[1]) then
        return "`" .. what .. ".flags` is a list of strings"
      elseif spec.values ~= nil and type(spec.values) ~= "function" and not choices(spec.values) then
        return "`" .. what .. ".values` is a list of strings, or of tables with an `id`, or a function"
      end
    end
  end
end

--- Add an adapter, before or after setup(). The same name again replaces it, so that a file
--- can be sourced twice. The built-in ones stay: `providers` in setup() is there to change them.
--- @param name string what `provider` in setup() and `format` in `providers` call it
--- @param adapter table see |sherpa-adapter|
function M.register(name, adapter)
  local err = (type(name) ~= "string" or not name:find("^%w[%w_%-]*$")) and "the name is made of letters, digits, _ and -"
    or vim.tbl_contains(BUILTIN, name) and "that name is built in"
    or problem(adapter)
  if err then
    error(string.format("sherpa: cannot register the provider %s: %s", vim.inspect(name), err), 2)
  end
  adapters[name] = adapter
end

--- A provider: its options and its adapter. The options are those of the adapter with the
--- entry of the user on top. The adapter is nil when `format` names none.
--- @return table|nil opts, table|nil adapter
function M.get(name)
  if type(name) ~= "string" then
    return nil
  end
  local own, named = config.options.providers[name], adapters[name]
  if own == nil and named and (named.cmd or named.run) then
    own = {}
  end
  if type(own) ~= "table" then
    return nil
  end
  local base = named or adapters[own.format] or {}
  local opts = vim.tbl_deep_extend("force", {
    format = named and name or "text",
    name = named and named.name,
    cmd = base.cmd,
    env = base.env,
    timeout_ms = base.timeout_ms,
  }, own)
  return opts, adapters[opts.format]
end

--- @return string[] the names of all providers, the built-in ones first
function M.names()
  local out, rest = {}, {}
  for _, name in ipairs(BUILTIN) do
    if M.get(name) then
      out[#out + 1] = name
    end
  end
  for name in pairs(vim.tbl_extend("keep", {}, adapters, config.options.providers)) do
    if not vim.tbl_contains(BUILTIN, name) and M.get(name) then
      rest[#rest + 1] = name
    end
  end
  table.sort(rest)
  return vim.list_extend(out, rest)
end

return M
