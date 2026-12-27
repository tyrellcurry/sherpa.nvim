--- Inline preview of a proposal using extmarks only. The buffer text is never touched.
local proposal = require("sherpa.proposal")

local M = {}

M.ns = vim.api.nvim_create_namespace("sherpa_diff")

local function virt_line(buf, text)
  text = text:gsub("\t", string.rep(" ", vim.bo[buf].tabstop))
  return { { "+ " .. text .. string.rep(" ", math.max(0, 300 - #text)), "SherpaAdd" } }
end

function M.clear(p)
  if p and vim.api.nvim_buf_is_valid(p.bufnr) then
    vim.api.nvim_buf_clear_namespace(p.bufnr, M.ns, 0, -1)
  end
end

function M.render(p)
  M.clear(p)
  if not vim.api.nvim_buf_is_loaded(p.bufnr) then
    return
  end
  local buf = p.bufnr
  local hunks = proposal.hunks(p)
  local last_row = vim.api.nvim_buf_line_count(buf) - 1
  local empty = #p.base_lines <= 1 and (p.base_lines[1] or "") == ""
  for i, h in ipairs(hunks) do
    local sa, ca, sb, cb = unpack(h)
    local added = {}
    for l = sb, sb + cb - 1 do
      added[#added + 1] = virt_line(buf, p.new_lines[l])
    end
    local label = {
      { string.format("  sherpa %d/%d: %s", i, #hunks, p.title), "SherpaHint" },
    }
    if ca > 0 then
      for row = sa - 1, sa + ca - 2 do
        vim.api.nvim_buf_set_extmark(buf, M.ns, row, 0, {
          line_hl_group = "SherpaDelete",
          sign_text = "-",
          sign_hl_group = "SherpaDeleteSign",
          virt_text = row == sa - 1 and label or nil,
          virt_text_pos = "eol",
          priority = 200,
        })
      end
      if #added > 0 then
        vim.api.nvim_buf_set_extmark(buf, M.ns, sa + ca - 2, 0, { virt_lines = added })
      end
    elseif #added > 0 then
      -- Pure insertion after line `sa` (0 means before the first line).
      local row = math.min(math.max(sa - 1, 0), last_row)
      vim.api.nvim_buf_set_extmark(buf, M.ns, row, 0, {
        virt_lines = added,
        virt_lines_above = sa == 0 and not empty,
        virt_text = label,
        virt_text_pos = "eol",
        sign_text = "+",
        sign_hl_group = "SherpaAddSign",
      })
    end
  end
end

--- Count of rendered extmarks, used by tests and health output.
function M.count(p)
  return #vim.api.nvim_buf_get_extmarks(p.bufnr, M.ns, 0, -1, {})
end

return M
