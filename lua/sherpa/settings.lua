--- Which agent a session uses: the provider, the model and the effort. A missing model or
--- effort means that Sherpa passes no flag, so the CLI uses what it is logged in and
--- configured with. A selection belongs to one session, unless it is saved as the default for
--- every project. Only those three names are ever saved.
local config = require("sherpa.config")

local M = {}

local NAMES = { claude = "Claude Code", codex = "Codex", fake = "Demo" }

-- How the CLIs take a model and an effort, by the format of the provider. The first name is
-- the one that Sherpa uses, all of them are replaced in a command of the user.
local FLAGS = {
  claude = { model = { "--model" }, effort = { "--effort" } },
  codex = { model = { "--model", "-m" }, effort = { "--effort" } },
}

-- The aliases always stand for the latest version of a model, so there is no list to update.
local CLAUDE_MODELS = { "opus", "sonnet", "haiku", "fable" }
local CLAUDE_EFFORTS = { "low", "medium", "high", "xhigh", "max" }
-- What every Codex model takes. The list of the CLI says which ones take more.
local CODEX_EFFORTS = { "low", "medium", "high" }

local function provider(name)
  return type(name) == "string" and config.options.providers[name] or nil
end

--- The command of a provider, unless a function builds it for each turn.
local function command(name)
  local p = provider(name)
  return p and type(p.cmd) == "table" and p.cmd or nil
end

--- A model or an effort goes to the CLI as one argument. It must not read as another flag.
function M.valid(value)
  return type(value) == "string" and #value <= 200 and value:find("^%w[%w%._:/@%[%]%-]*$") ~= nil
end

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
  elseif not provider(sel.provider) then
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
  local p = provider(name)
  return p and p.name or NAMES[name] or tostring(name)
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
  local out = {}
  for _, name in ipairs({ "claude", "codex" }) do
    if provider(name) then
      out[#out + 1] = name
    end
  end
  local rest = vim.tbl_filter(function(name)
    return not vim.tbl_contains(out, name) and (name ~= "fake" or sel.provider == "fake")
  end, vim.tbl_keys(config.options.providers))
  table.sort(rest)
  return vim.list_extend(out, rest)
end

--- The models that the Codex CLI has listed for this login, from the file it keeps them in.
--- Reading it starts nothing. Without it a model can still be typed.
local function codex_models()
  local home = vim.env.CODEX_HOME or vim.fs.normalize("~/.codex")
  local fd = io.open(home .. "/models_cache.json", "r")
  if not fd then
    return {}
  end
  local text = fd:read("*a")
  fd:close()
  local ok, data = pcall(vim.json.decode, text, { luanil = { object = true, array = true } })
  local out = {}
  for _, m in ipairs(ok and type(data) == "table" and type(data.models) == "table" and data.models or {}) do
    if type(m) == "table" and M.valid(m.slug) and m.visibility ~= "hide" then
      local efforts = {}
      for _, e in ipairs(type(m.supported_reasoning_levels) == "table" and m.supported_reasoning_levels or {}) do
        if type(e) == "table" and M.valid(e.effort) then
          efforts[#efforts + 1] = e.effort
        end
      end
      out[#out + 1] = { id = m.slug, efforts = efforts }
    end
  end
  return out
end

--- Whether Sherpa knows how to pass a model and an effort to this provider.
function M.selectable(name)
  local p = provider(name)
  return p ~= nil and FLAGS[p.format] ~= nil
end

--- @return string[] model names, without the default of the CLI and one that is typed
function M.models(name)
  local p = provider(name)
  if not M.selectable(name) then
    return {}
  elseif p.format == "claude" then
    return vim.deepcopy(CLAUDE_MODELS)
  end
  return vim.tbl_map(function(m)
    return m.id
  end, codex_models())
end

--- The efforts that a model takes. For the default of the CLI, and for a model that is not
--- listed, only those that every listed model takes.
function M.efforts(name, model)
  local p = provider(name)
  if not M.selectable(name) then
    return {}
  elseif p.format == "claude" then
    return vim.deepcopy(CLAUDE_EFFORTS)
  end
  local shared
  for _, m in ipairs(codex_models()) do
    if m.id == model and #m.efforts > 0 then
      return m.efforts
    end
    shared = shared and vim.tbl_filter(function(e)
      return vim.tbl_contains(m.efforts, e)
    end, shared) or m.efforts
  end
  return shared and #shared > 0 and shared or vim.deepcopy(CODEX_EFFORTS)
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
function M.command(sel, request)
  local p = provider(sel.provider)
  local cmd = type(p.cmd) == "function" and p.cmd(request) or p.cmd
  local flags = FLAGS[p.format]
  if type(cmd) ~= "table" or not flags then
    return cmd
  end
  local out = vim.list_slice(cmd)
  for _, what in ipairs({ "model", "effort" }) do
    if M.valid(sel[what]) then
      local _
      _, out = take(out, flags[what])
      -- A "-" at the end says that the prompt is on stdin.
      local at = out[#out] == "-" and #out or #out + 1
      table.insert(out, at, flags[what][1])
      table.insert(out, at + 1, sel[what])
    end
  end
  return out
end

--- What is used for the model or the effort when it is not selected: the one in the command
--- of the provider, or else whatever the CLI has.
function M.default(name, what)
  local p, cmd = provider(name), command(name)
  local value = p and cmd and FLAGS[p.format] and take(cmd, FLAGS[p.format][what]) or nil
  return value and (value .. " (from your config)") or "CLI default"
end

--- One line about a selection.
function M.describe(sel)
  if not M.selectable(sel.provider) then
    return M.name(sel.provider)
  end
  local model = sel.model or M.default(sel.provider, "model"):gsub(" %(from your config%)$", "")
  local effort = sel.effort or M.default(sel.provider, "effort"):gsub(" %(from your config%)$", "")
  if model == "CLI default" and effort == "CLI default" then
    return M.name(sel.provider) .. " · CLI defaults"
  end
  model = model == "CLI default" and "default model" or model
  effort = effort == "CLI default" and "default effort" or effort .. " effort"
  return table.concat({ M.name(sel.provider), model, effort }, " · ")
end

return M
