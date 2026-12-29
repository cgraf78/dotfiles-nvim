-- Moving and deleting as in VS Code. The mappings use `expr` and return keys: those that
-- wait already then always come after them, in the same mode.

local M = {}

-- Whether going from the cursor's line to a neighbour, or within it, passes a wrapped row.
local function is_wrapped(neighbour)
  local line = vim.fn.line(".")
  local first = math.max(math.min(line, line + neighbour), 1)
  local last = math.min(math.max(line, line + neighbour), vim.fn.line("$"))
  local height = vim.api.nvim_win_text_height(0, { start_row = first - 1, end_row = last - 1 })
  return height.all > last - first + 1
end

-- Up and Down while typing. Lines that fit keep the plain key, with its undo and repeat.
function M.row(key, by_row, neighbour)
  return function()
    if vim.wo.wrap and is_wrapped(neighbour) then
      -- Silently: a move that fails, as in the last row of the file, would end a macro.
      return "<C-\\><C-o><Cmd>silent! normal! " .. by_row .. "<CR>"
    end
    return key
  end
end

-- The number of blanks before the text of the cursor's line, or 0 when the cursor is there
-- already, or when there is no text.
local function blanks_to_text()
  local blanks = vim.api.nvim_get_current_line():match("^(%s*)%S")
  return blanks and vim.fn.col(".") ~= #blanks + 1 and #blanks or 0
end

function M.home()
  return blanks_to_text() == 0 and "<Home>" or "^"
end

function M.home_while_typing()
  return "<Home>" .. ("<Right>"):rep(blanks_to_text())
end

-- Delete to the end of the word, with the blanks before it. In front of the line break,
-- delete that. `de` would take the next word along after a word of one letter.
local function word_right(rest)
  local word = vim.fn.matchstr(rest, [[^\s*\%(\k\+\|\%(\k\@!\S\)\+\)\|^\s\+]])
  return math.max(vim.fn.strcharlen(word), 1)
end

function M.delete_word_right()
  return "<C-g>u" .. ("<Del>"):rep(word_right(vim.api.nvim_get_current_line():sub(vim.fn.col("."))))
end

function M.delete_word_right_in_normal()
  local rest = vim.api.nvim_get_current_line():sub(vim.fn.col("."))
  local length = 0
  for _ = 1, vim.v.count1 do
    length = length + word_right(vim.fn.strcharpart(rest, length))
  end
  -- Escape drops the count, which would multiply this one.
  return (vim.v.count > 0 and "<Esc>" or "") .. '"_' .. length .. "x"
end

-- Delete in Normal mode. After the name of a register, it fills that, and after a count, it takes
-- back a digit, as in Vim. The clipboard, which is the default register, stays as it is also
-- when it is named: the two look the same here.
function M.delete()
  if vim.v.count > 0 then
    return "<Del>"
  elseif vim.v.register:match('^["+*]$') then
    return '"_x'
  end
  -- Neovim before 0.13 forgets the register for its own Delete.
  return "x"
end

return M
