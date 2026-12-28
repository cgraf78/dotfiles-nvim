local M = {}

function M.setup()
  -- WezTerm intercepts Ctrl-V and sends bracketed paste, which nvim's default
  -- handler inserts AFTER the cursor. Override to insert BEFORE.
  local orig_paste = vim.paste
  -- A large paste comes in pieces: `phase` is 1 for the first, then 2, and 3 for the last,
  -- or -1 when there is only one. This is where the next piece goes, while one of Normal
  -- mode is under way.
  local next_piece
  ---@diagnostic disable-next-line: duplicate-set-field
  vim.paste = function(lines, phase)
    if phase < 2 then
      next_piece = nil
    end
    if phase == -1 and vim.fn.mode() == "n" then
      vim.api.nvim_put(lines, "c", false, true)
      return true
    end
    -- Not in a terminal, where this mode is "nt": text for it goes to its program.
    if phase == 1 and vim.api.nvim_get_mode().mode == "n" then
      local cursor = vim.api.nvim_win_get_cursor(0)
      next_piece = { buf = vim.api.nvim_get_current_buf(), row = cursor[1] - 1, col = cursor[2] }
      next_piece.start = cursor
    end
    if not next_piece then
      return orig_paste(lines, phase)
    end

    local at = next_piece
    if vim.api.nvim_get_current_buf() ~= at.buf then
      return false
    end
    if #lines > 0 then
      if at.joined then
        -- One paste is one undo step.
        pcall(vim.cmd.undojoin)
      end
      at.joined = true
      vim.api.nvim_buf_set_text(at.buf, at.row, at.col, at.row, at.col, lines)
      at.col = #lines[#lines] + (#lines == 1 and at.col or 0)
      at.row = at.row + #lines - 1
      vim.api.nvim_win_set_cursor(0, { at.row + 1, at.col })
      -- As after any other paste, for `[v`].
      vim.api.nvim_buf_set_mark(at.buf, "[", at.start[1], at.start[2], {})
      vim.api.nvim_buf_set_mark(at.buf, "]", at.row + 1, math.max(at.col - 1, 0), {})
    end
    return true
  end
end

-- `p` pastes at the cursor through Yanky so the yank ring stays in use. Yanky
-- registers its <Plug> maps only when it loads, and lazy.nvim loads it on the
-- first file open, so `p` in a buffer created before that (Ctrl-N) did
-- nothing. Requiring it lets lazy.nvim load it on demand; setups without
-- Yanky fall back to Vim's own put-before.
function M.put_before()
  pcall(require, "yanky")
  if vim.fn.maparg("<Plug>(YankyPutBefore)", "n") ~= "" then
    return "<Plug>(YankyPutBefore)"
  end
  return "P"
end

return M
