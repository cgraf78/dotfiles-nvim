-- Moving, duplicating and commenting the line of the cursor, from Normal and Insert mode. The
-- cursor stays at its text.

local M = {}

-- Run a change of the line, and find the cursor's place again, counted from the line's end.
---@param change string|fun() an Ex command, or a function
---@param keep_before? integer columns up to this one stay as they are
local function at_text(change, keep_before)
  local is_typing = vim.fn.mode():match("^[iR]") ~= nil
  -- The input line of a picker or a prompt is no text.
  if is_typing and vim.bo.buftype ~= "" then
    return
  end
  local col = vim.fn.col(".")
  local from_end = #vim.api.nvim_get_current_line() - col
  local ok, err = pcall(type(change) == "string" and vim.cmd or change, change)
  if not ok then
    -- There is nothing above the first line, and nothing below the last. The line then stays
    -- as it is, also its indentation. In Normal mode, the error also ends a macro.
    if not is_typing then
      vim.api.nvim_echo({ { tostring(err):match("E%d+:.*") or err } }, true, { err = true })
    end
    return
  end
  if not keep_before or col > keep_before then
    col = math.max(#vim.api.nvim_get_current_line() - from_end, (keep_before or 0) + 1)
  end
  vim.api.nvim_win_set_cursor(0, { vim.fn.line("."), col - 1 })
end

--- Move the line, and indent it for its new place. Takes a count.
---@param step 1|-1
function M.move(step)
  local count = vim.v.count1
  at_text(function()
    vim.cmd("silent move ." .. (step > 0 and "+" .. count or "-" .. count + 1))
    vim.cmd("silent! normal! ==")
  end)
end

function M.copy_while_typing(command)
  at_text("silent " .. command)
end

--- Comment lines or take that back. Takes a count.
function M.toggle_comment()
  local indent = vim.api.nvim_get_current_line():match("^%s*")
  local count = vim.v.count1
  at_text(function()
    -- The operator of Neovim, or of a plugin, over the line. `.` repeats it.
    vim.cmd("normal " .. count .. "gc_")
  end, #indent)
end

return M
