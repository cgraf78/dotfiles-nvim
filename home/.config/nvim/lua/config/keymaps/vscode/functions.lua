local M = {}

-- LazyVim maps the keys also for languages without functions, as JSON and Markdown. There
-- they would do nothing, while braces are still something to go to.
local function knows_functions()
  local language = vim.treesitter.language.get_lang(vim.bo.filetype) or vim.bo.filetype
  local ok, query = pcall(vim.treesitter.query.get, language, "textobjects")
  return ok and query ~= nil and vim.tbl_contains(query.captures, "function.outer")
end

-- Neovim's own `[m` and `]m` look for braces inside braces, as Java has them, and find
-- nothing in Python, Lua, or shell. LazyVim's `[f` and `]f` ask the syntax tree.
local function jump(direction)
  local by_syntax = vim.fn.maparg(direction .. "f", "n", false, true)
  if by_syntax.buffer == 1 and by_syntax.callback and knows_functions() then
    by_syntax.callback()
  else
    vim.cmd("normal! " .. vim.v.count1 .. direction .. "m")
  end
end

function M.previous()
  jump("[")
end

function M.next()
  jump("]")
end

-- As text, for a mapping that does something else before or after.
M.previous_keys = "<Cmd>lua require('config.keymaps.vscode.functions').previous()<CR>"
M.next_keys = "<Cmd>lua require('config.keymaps.vscode.functions').next()<CR>"

return M
