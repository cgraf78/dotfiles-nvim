-- Pickers that open while typing, and that one Esc closes, as in VS Code. After a cancel,
-- typing goes on where it was. After a choice, the chosen file is in Normal mode.

local selection = require("config.keymaps.vscode.selection")

local M = {}

local namespace = vim.api.nvim_create_namespace("dot_vscode_pickers")

-- Where to go on, for the picker that was opened last.
local typing

local function forget()
  if typing and vim.api.nvim_buf_is_valid(typing.buf) then
    vim.api.nvim_buf_del_extmark(typing.buf, namespace, typing.mark)
  end
  typing = nil
end

--- A mapping for Insert and Select mode.
---@param open function opens the picker at once: keys that wait already are for it
function M.while_typing(open)
  return function()
    -- In a prompt, a picker would end what one types there.
    if vim.bo.buftype ~= "" then
      return
    end
    forget()
    local is_selecting = vim.fn.mode():match("[sS\19]") ~= nil
    if not is_selecting or selection.is_typing() then
      local cursor = vim.api.nvim_win_get_cursor(0)
      typing = { win = vim.api.nvim_get_current_win(), buf = vim.api.nvim_get_current_buf() }
      typing.mark =
        vim.api.nvim_buf_set_extmark(0, namespace, cursor[1] - 1, cursor[2], { strict = false })
    end
    if is_selecting then
      -- Not with keys that are fed: "x" would also run those that wait for the picker.
      vim.cmd("normal! \27")
      vim.cmd("stopinsert")
    end
    open()
    if typing then
      typing.prompt = vim.api.nvim_get_current_buf()
    end
  end
end

--- After a picker has closed with a choice: do it at the place where one typed. Leaving
--- Insert mode has moved the cursor.
---@param prompt integer the picker's buffer
---@param act function
function M.act(prompt, act)
  local back = typing
  typing = nil
  vim.schedule(function()
    if back and vim.api.nvim_buf_is_valid(back.buf) then
      local at = vim.api.nvim_buf_get_extmark_by_id(back.buf, namespace, back.mark, {})
      vim.api.nvim_buf_del_extmark(back.buf, namespace, back.mark)
      if back.prompt == prompt and vim.api.nvim_get_current_win() == back.win and at[1] then
        pcall(vim.api.nvim_win_set_cursor, back.win, { at[1] + 1, at[2] })
      end
    end
    act()
  end)
end

--- Close a picker without a choice.
---@param prompt integer its buffer
function M.cancel(prompt)
  local back = typing
  require("telescope.actions").close(prompt)
  if
    back
    and back.prompt == prompt
    and vim.api.nvim_get_current_win() == back.win
    and vim.api.nvim_get_current_buf() == back.buf
  then
    local at = vim.api.nvim_buf_get_extmark_by_id(back.buf, namespace, back.mark, {})
    local line = vim.api.nvim_buf_get_lines(back.buf, at[1], at[1] + 1, false)[1] or ""
    -- The prompt has ended Insert mode. Before keys that wait already.
    vim.api.nvim_feedkeys(
      vim.keycode(("<Cmd>call cursor(%d, %d)<CR>"):format(at[1] + 1, at[2] + 1))
        .. (at[2] >= #line and "A" or "i"),
      "ni",
      false
    )
  end
  forget()
end

return M
