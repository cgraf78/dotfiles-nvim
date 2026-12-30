-- What a file name means that the user types: `~`, variables, wildcards and backslashes keep
-- their meaning.
local M = {}

--- `path` as it has to be written in an argument that Neovim expands.
function M.escape(path)
  return (
    path:gsub("(\\*)([`%%#<])", function(slashes, character)
      return slashes .. (#slashes % 2 == 0 and "\\" or "") .. character
    end)
  )
end

-- The files and folders whose path begins with `lead`.
local function list(lead)
  local parent, start = lead:match("^(.*/)(.*)$")
  parent, start = parent or "", start or lead
  local folder = vim.fs.normalize(parent == "" and "." or parent)
  local paths = {}
  for name in vim.fs.dir(folder) do
    if vim.startswith(name, start) and (start ~= "" or name:sub(1, 1) ~= ".") then
      local slash = vim.fn.isdirectory(vim.fs.joinpath(folder, name)) == 1 and "/" or ""
      paths[#paths + 1] = parent .. name .. slash
    end
  end
  table.sort(paths)
  return paths
end

--- Complete file names as `completion = "file"` does, for `customlist`.
function M.complete(lead)
  -- Neovim's own completion does not find these names.
  if lead:find("`", 1, true) or lead:find("^[%%#<]") then
    return list(lead)
  end
  -- A pattern that is not complete yet, such as `a{b`, is an error.
  local ok, names = pcall(vim.fn.getcompletion, lead, "file")
  return ok and names or {}
end

M.completion = "customlist,v:lua.require'config.keymaps.vscode.filename'.complete"

return M
