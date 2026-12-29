--- Which agent a session uses: the provider, the model and the effort. A missing model or
--- effort means that Sherpa passes no flag, so the CLI uses what it is logged in and
--- configured with. A selection belongs to one session, unless it is saved as the default for
--- every project. Only those three names are ever saved.
local config = require("sherpa.config")
local registry = require("sherpa.provider.registry")
local util = require("sherpa.util")

local M = {}

--- The command of a provider, unless a function builds it for each turn.
local function command(name)
  local p = registry.get(name)
  return p and type(p.cmd) == "table" and p.cmd or nil
end

--- What an adapter says about the model or the effort, or nil when it takes none.
--- @param what "model"|"effort"
local function spec(name, what)
  local _, adapter = registry.get(name)
  return adapter and adapter[what]
end

M.valid = util.is_arg

local function clean(sel)
  return {
    provider = sel.provider,
    model = M.valid(sel.model) and sel.model or nil,
    effort = M.valid(sel.effort) and sel.effort or nil,
  }
end

-- Saved default ------------------------------------------------------------------

function M.path()
  return vim.fn.stdpath("state") .. "/sherpa/settings.json"
end

--- @return table|nil selection, string|nil why a saved one is not used
function M.saved()
  local fd = io.open(M.path(), "r")
  if not fd then
    return nil
  end
  local text = fd:read("*a")
  fd:close()
  local ok, sel = pcall(vim.json.decode, text, { luanil = { object = true, array = true } })
  if not ok or type(sel) ~= "table" then
    return nil, M.path() .. " is not valid JSON"
  elseif not registry.get(sel.provider) then
    return nil, "the saved provider is not configured: " .. tostring(sel.provider)
  end
  return clean(sel)
end

--- Save a selection as the default for every project, or forget the default.
--- @return boolean ok, string|nil err
function M.save(sel)
  local path = M.path()
  if not sel then
    return vim.fn.delete(path) == 0 or not vim.uv.fs_stat(path), "could not delete " .. path
  end
  local tmp = path .. "." .. vim.uv.os_getpid()
  local ok, err = pcall(function()
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    local fd = assert(io.open(tmp, "w"))
    assert(fd:write(vim.json.encode(clean(sel)), "\n"))
    assert(fd:close())
    assert(vim.uv.fs_rename(tmp, path)) -- never half a file, also with two Neovims
  end)
  if not ok then
    vim.fn.delete(tmp)
    return false, tostring(err)
  end
  return true
end

function M.same(a, b)
  return a ~= nil and b ~= nil and a.provider == b.provider and a.model == b.model and a.effort == b.effort
end

--- The selection a new session starts with: the saved default, or else what setup() got.
function M.resolve()
  return M.saved() or clean(config.options)
end

-- Choices ------------------------------------------------------------------------

function M.name(name)
  local p = registry.get(name)
  return p and p.name or tostring(name)
end

--- What has to be on the PATH for this provider, or nil when nothing is missing.
function M.missing(name)
  local cmd = command(name)
  if cmd and vim.fn.executable(cmd[1]) ~= 1 then
    return cmd[1]
  end
end

--- @return string[] names of the providers to choose from
function M.providers(sel)
  return vim.tbl_filter(function(name)
    return name ~= "fake" or sel.provider == "fake"
  end, registry.names())
end

--- Whether a model or an effort can be chosen for this provider.
--- @param what "model"|"effort"
function M.selectable(name, what)
  return spec(name, what) ~= nil
end

--- What an adapter offers. What could not be passed on is left out.
--- @return table[] { id = what is passed on, note = string|nil what is said next to it }
local function values(name, what, ...)
  local s = spec(name, what)
  local v = s and s.values
  if type(v) == "function" then
    v = v(...)
  end
  local out = {}
  for _, item in ipairs(v or {}) do
    item = type(item) == "table" and item or { id = item }
    if M.valid(item.id) then
      local note = type(item.note) == "string" and vim.trim((item.note:gsub("%c+", " "))) or ""
      out[#out + 1] = { id = item.id, note = note ~= "" and note or nil }
    end
  end
  return out
end

local function ids(items)
  return vim.tbl_map(function(item)
    return item.id
  end, items)
end

--- The models to choose from, without the default of the CLI and one that is typed.
--- @return table[] { id, note }
function M.model_items(name)
  return values(name, "model", (registry.get(name)))
end

--- @return string[] the names of those models
function M.models(name)
  return ids(M.model_items(name))
end

--- The efforts that a model takes. Without a model it is the default of the CLI.
--- @return table[] { id, note }
function M.effort_items(name, model)
  return values(name, "effort", model, (registry.get(name)))
end

--- @return string[]
function M.efforts(name, model)
  return ids(M.effort_items(name, model))
end

--- `sel` with some of it changed. What does not go with the change is the default again.
function M.with(sel, change)
  local out = vim.tbl_extend("force", {}, sel, change)
  if change.provider and change.provider ~= sel.provider then
    out.model, out.effort = nil, nil
  end
  -- vim.tbl_extend cannot unset a value.
  if change.default then
    out[change.default] = nil
  end
  out.default = nil
  if out.effort and not vim.tbl_contains(M.efforts(out.provider, out.model), out.effort) then
    out.effort = nil
  end
  return out
end

-- Command line -------------------------------------------------------------------

--- The value a command already has for one of `flags`, and the command without it.
local function take(cmd, flags)
  local out, value, i = {}, nil, 1
  while i <= #cmd do
    local arg, joined = cmd[i], nil
    for _, f in ipairs(flags) do
      joined = joined or (vim.startswith(f, "--") and vim.startswith(arg, f .. "=") and arg:sub(#f + 2) or nil)
    end
    if joined then
      value = joined
    elseif vim.tbl_contains(flags, arg) and cmd[i + 1] then
      value, i = cmd[i + 1], i + 1
    else
      out[#out + 1] = arg
    end
    i = i + 1
  end
  return value, out
end

--- The command for one turn: the configured one, with the flags of what is selected in the
--- place of its own. Nothing else is added, so it stays as read-only as it is.
function M.command(sel, request, opts)
  opts = opts or registry.get(sel.provider)
  local cmd = opts.cmd
  if type(cmd) == "function" then
    cmd = cmd(request, opts)
  end
  if type(cmd) ~= "table" then
    return cmd
  end
  local out = vim.list_slice(cmd)
  for _, what in ipairs({ "model", "effort" }) do
    local s = spec(sel.provider, what)
    if s and s.flags and M.valid(sel[what]) then
      local _
      _, out = take(out, s.flags)
      -- A "-" at the end says that the prompt is on stdin.
      local at = out[#out] == "-" and #out or #out + 1
      table.insert(out, at, s.flags[1])
      table.insert(out, at + 1, sel[what])
    end
  end
  return out
end

--- The model or the effort in the command of the provider.
local function configured(name, what)
  local s, cmd = spec(name, what), command(name)
  return s and s.flags and cmd and take(cmd, s.flags) or nil
end

--- Who decides when nothing is selected or configured. An adapter without a command has no CLI.
local function whose(name)
  local _, adapter = registry.get(name)
  return adapter and adapter.run and "provider" or "CLI"
end

--- What is used for the model or the effort when it is not selected: the one in the command
--- of the provider, or else whatever the CLI has.
function M.default(name, what)
  local value = configured(name, what)
  return value and (value .. " (from your config)") or whose(name) .. " default"
end

--- One line about a selection.
function M.describe(sel)
  local out, known, some = { M.name(sel.provider) }, false, false
  for _, what in ipairs({ "model", "effort" }) do
    if M.selectable(sel.provider, what) then
      local value = sel[what] or configured(sel.provider, what)
      known, some = true, some or value ~= nil
      out[#out + 1] = not value and "default " .. what or what == "effort" and value .. " effort" or value
    end
  end
  if known and not some then
    return out[1] .. " · " .. whose(sel.provider) .. " defaults"
  end
  return table.concat(out, " · ")
end

return M
