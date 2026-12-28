local M = {}

-- LazyVim maps the keys also for languages without functions, as JSON and Markdown. There
-- they would do nothing, while braces are still something to go to.
local function knows_functions()
  local language = vim.treesitter.language.get_lang(vim.bo.filetype) or vim.bo.filetype
  local ok, query = pcall(vim.treesitter.query.get, language, "textobjects")
  return ok and query ~= nil and vim.tbl_contains(query.captures, "function.outer")
end

-- What LazyVim's `[f` or `]f` runs in this buffer.
local function by_syntax(bracket)
  local mapping = vim.fn.maparg(bracket .. "f", "n", false, true)
  return mapping.buffer == 1 and mapping.callback or nil
end

function M.jump_by_syntax(bracket)
  by_syntax(bracket)()
end

-- Neovim's own `[m` and `]m` look for braces inside braces, as Java has them, and find
-- nothing in Python, Lua, or shell. LazyVim's `[f` and `]f` ask the syntax tree.
--
-- Returns a function for a mapping with `expr`. `[m` goes back as a key, so that it takes a
-- count, and ends a macro when there is nothing more to go to.
local function keys(bracket, before, after)
  return function()
    local jump = bracket .. "m"
    if by_syntax(bracket) and knows_functions() then
      jump = ("<Cmd>lua require('config.keymaps.vscode.functions').jump_by_syntax('%s')<CR>"):format(
        bracket
      )
    end
    return (before or "") .. jump .. (after or "")
  end
end

function M.previous(before, after)
  return keys("[", before, after)
end

function M.next(before, after)
  return keys("]", before, after)
end

return M
