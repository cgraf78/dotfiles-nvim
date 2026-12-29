-- Copying, cutting, moving, duplicating and commenting the line of the cursor, from Normal and
-- Insert mode. The cursor stays at its text.

local M = {}

-- While typing: the input line of a picker or a prompt is no text.
local function is_text()
  return vim.bo.buftype == ""
end

-- Run a change of the line, and find the cursor's place again, counted from the line's end.
---@param change string|fun() an Ex command, or a function
---@param keep_before? integer columns up to this one stay as they are
local function at_text(change, keep_before)
  local is_typing = vim.fn.mode():match("^[iR]") ~= nil
  if is_typing and not is_text() then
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

--- Ctrl-C in Normal mode.
function M.copy()
  -- In the window of the command line, it goes back to that.
  local is_line = vim.fn.getcmdwintype() == "" and vim.bo.buftype ~= "prompt"
  return is_line and "yy" or "<C-c>"
end

--- Ctrl-X in Normal mode, which `.` repeats.
function M.cut()
  if vim.bo.buftype == "prompt" then
    return "<C-x>"
  end
  local first = vim.fn.foldclosed(".")
  first = first > 0 and first or vim.fn.line(".")
  return ("dd<Cmd>lua require('config.keymaps.vscode.lines').after_cut(%d)<CR>"):format(first)
end

--- Where VS Code has the cursor when a line has gone: at the start of the next one, or behind
--- the text of the one before when it was the last.
---@param cut integer the line that has gone
function M.after_cut(cut)
  local line = vim.fn.line(".")
  vim.api.nvim_win_set_cursor(0, { line, line < cut and #vim.api.nvim_get_current_line() or 0 })
end

--- Copy or cut the line while typing.
---@param command "yank"|"delete"
function M.take_while_typing(command)
  local line = vim.fn.line(".")
  vim.cmd("silent " .. command)
  if command == "delete" then
    M.after_cut(line)
  end
end

--- The mapping for it. Elsewhere, as in a prompt, the key stays what it is.
---@param key string
---@param command "yank"|"delete"
function M.key_while_typing(key, command)
  local take = "<Cmd>lua require('config.keymaps.vscode.lines').take_while_typing('"
    .. command
    .. "')<CR>"
  if command == "delete" then
    -- As an undo step of its own.
    take = "<C-g>u" .. take .. "<C-g>u"
  end
  return function()
    return is_text() and take or key
  end
end

return M
