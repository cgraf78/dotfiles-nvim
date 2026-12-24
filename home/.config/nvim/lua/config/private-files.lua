-- Keep the text of GitHub CLI's credential files out of Neovim's own files.
--
-- Editing a token there would otherwise leave the old and the new one in the
-- undo history, and in ShaDa as the register of the deleted line, long after
-- the file itself changed.
--
-- This follows the files, not the text: a token pasted into another file is in
-- that file's undo history like any other text of it.

local uv = vim.uv

local M = {}

-- Resolve the links in an absolute path. Its last parts may not exist yet, nor
-- what a link names.
local function resolve(path)
  local rest = ""
  local dir = path
  -- More steps than any real path takes, against links that name each other.
  for _ = 1, 100 do
    local real = uv.fs_realpath(dir)
    if real then
      return rest == "" and real or vim.fs.joinpath(real, rest)
    end
    local parent = vim.fs.dirname(dir)
    local target = uv.fs_readlink(dir)
    if target then
      -- Only the system may drop a `..`, so it stays until its parent exists.
      dir = vim.startswith(target, "/") and target or vim.fs.joinpath(parent, target)
    else
      rest = rest == "" and vim.fs.basename(dir) or vim.fs.joinpath(vim.fs.basename(dir), rest)
      dir = parent
    end
  end
  return path
end

-- Every directory that gh keeps its files in by default or by a setting. A
-- setting moves gh's own files, but not a token file that other tools read from
-- the default directory.
local function gh_dirs()
  local dirs = { vim.fs.joinpath(uv.os_homedir() or "", ".config/gh") }
  local config = vim.env.XDG_CONFIG_HOME
  if config and config ~= "" then
    dirs[#dirs + 1] = vim.fs.joinpath(config, "gh")
  end
  local own = vim.env.GH_CONFIG_DIR
  if own and own ~= "" then
    dirs[#dirs + 1] = own
  end
  return dirs
end

--- Whether a file is below a configuration directory of gh, by its own name or
--- by what a link names.
---@param path string
---@return boolean
function M.is_private(path)
  if path == "" or path:find("^%a[%w+.-]+://") then
    return false
  end
  local name = vim.fs.normalize(vim.fn.fnamemodify(path, ":p"))
  local names = { name, resolve(name) }
  for _, dir in ipairs(gh_dirs()) do
    dir = vim.fs.normalize(vim.fn.fnamemodify(dir, ":p")):gsub("/$", "")
    for _, below in ipairs({ dir .. "/", resolve(dir) .. "/" }) do
      if vim.startswith(names[1], below) or vim.startswith(names[2], below) then
        return true
      end
    end
  end
  return false
end

--- Stop writing undo, swap, backup, and ShaDa data for private files.
---
--- This has to run before the first file is read: Neovim decides then whether
--- it reads the undo history, and opens the swap file.
function M.setup()
  vim.api.nvim_create_autocmd({
    "BufReadPre",
    "BufNewFile",
    "BufFilePost",
    "BufWritePre",
    -- `:read` copies the text into the current buffer, and `:write` with a
    -- range or `>>` copies it out of one.
    "FileReadPre",
    "FileWritePre",
    "FileAppendPre",
  }, {
    group = vim.api.nvim_create_augroup("private_files", { clear = true }),
    desc = "Keep credentials out of undo, swap, backup, and ShaDa files",
    callback = function(event)
      if not M.is_private(event.match) then
        return
      end
      vim.bo[event.buf].undofile = false
      vim.bo[event.buf].swapfile = false
      -- 'backup' and 'writebackup' are global, so except this one name.
      vim.opt.backupskip:append(vim.fn.escape(event.match, "*?[]{},\\ "))
      -- Any yank or delete can put the text into a register, a mapping of a
      -- plugin included, so this editor writes no ShaDa when it quits. What
      -- it holds from other files is not worth a token on disk. An empty
      -- 'shada' does that without 'shadafile', whose value NONE would also
      -- stop nvim-workspace from keeping its list of recent files.
      vim.o.shada = ""
    end,
  })
end

return M
