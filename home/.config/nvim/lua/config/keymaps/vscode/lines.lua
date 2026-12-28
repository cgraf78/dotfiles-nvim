-- Moving and duplicating the line in which one types. The cursor stays at its text.

local M = {}

function M.while_typing(command, reindent)
  -- The input line of a picker or a prompt is no text.
  if vim.bo.buftype ~= "" then
    return
  end
  local from_end = #vim.api.nvim_get_current_line() - vim.fn.col(".")
  -- There is nothing above the first line, and nothing below the last. The line then stays
  -- as it is, also its indentation.
  if not pcall(vim.cmd, "silent " .. command) then
    return
  end
  if reindent then
    vim.cmd("silent! normal! ==")
  end
  local col = #vim.api.nvim_get_current_line() - from_end - 1
  vim.api.nvim_win_set_cursor(0, { vim.fn.line("."), math.max(col, 0) })
end

return M
