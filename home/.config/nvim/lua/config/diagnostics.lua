local M = {}

local group_name = "dot_diagnostics"

local function show_cursor_float()
  local bt = vim.bo.buftype
  if bt == "prompt" or bt == "terminal" or bt == "nofile" then
    return
  end
  vim.diagnostic.open_float(nil, { focus = false, scope = "cursor" })
end

-- A quieter editor than LazyVim's: only errors are written behind their line. Warnings are
-- a mark in the sign column, and show when the cursor is on them. The icons of the marks
-- are LazyVim's, so nothing about signs is set here.
M.options = {
  severity_sort = true,
  float = {
    border = "rounded",
    source = true,
    header = "",
    prefix = "",
  },
  virtual_text = {
    prefix = "●",
    spacing = 2,
    source = "if_many",
    severity = { min = vim.diagnostic.severity.ERROR },
  },
  underline = true,
  update_in_insert = false,
}

function M.setup()
  -- plugins/editor.lua gives LazyVim the same options: it applies its own when the first
  -- file is opened, which can be before or after this.
  vim.diagnostic.config(M.options)

  local group = vim.api.nvim_create_augroup(group_name, { clear = true })
  -- Show diagnostic float on cursor hold so the common case does not need `gl`.
  vim.api.nvim_create_autocmd("CursorHold", {
    group = group,
    callback = show_cursor_float,
  })
end

return M
