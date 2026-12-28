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

-- Words in the name of a file with secrets. In `apiToken.json` and `api_token` one is
-- between other words; `tokenizer.json` has none.
local secret_words = {}
for word in
  (
    "apikey auth credential credentials key keys kubeconfig passphrase passwd password passwords"
    .. " pat secret secrets token tokens vault"
  ):gmatch("%S+")
do
  secret_words[word] = true
end
-- These also count inside of a word, as in `mysecrets.yaml`.
local secret_parts = { "secret", "credential", "password", "passphrase" }
-- Program code is about such things more often than it holds them, except when one of these
-- is the whole name, or `credentials_local.py`. Notes and shell files do hold them.
local source_endings = {}
for ending in
  (
    "astro bzl c cc cpp cs css cxx dart ex go h hpp html hs java js jsx kt less lua m mm"
    .. " php pl pm proto py pyi r rb rs sass scala scss sql svelte swift thrift ts tsx vim vue zig"
  ):gmatch("%S+")
do
  source_endings[ending] = true
end
local secret_stems = {
  credentials = true,
  passwords = true,
  secret = true,
  secrets = true,
  tokens = true,
}
local variants = {}
for variant in ("dev local prod production private staging test"):gmatch("%S+") do
  variants[variant] = true
end
-- Whole names, and beginnings and endings of names.
local secret_names = {
  "^%.?env$",
  "^%.env[._-]",
  "%.env$",
  "^%.envrc$",
  "^[._]netrc$",
  "^%.?authinfo$",
  "^%.npmrc$",
  "^%.yarnrc%.ya?ml$",
  "^%.pypirc$",
  "^%.terraformrc$",
  "^%.s3cfg$",
  "^%.boto$",
  "^%.msmtprc$",
  "^%.mbsyncrc$",
  "^%.fetchmailrc$",
  "^rclone%.conf$",
  "^%.?pgpass$",
  "^%.?claude%.json$",
  "^%.?mcp%.json$",
  "^settings%.local%.json$",
  "^%.my%.cnf$",
  "^%.git%-credentials$",
  "^%.?htpasswd$",
  "^%.vault[-_]",
  "^g?shadow%-?$",
  "^id_[^.]*$",
  "^id_rsa",
  "^id_dsa",
  "^id_ecdsa",
  "^id_ed25519",
  "^service[-_]?account.*%.json$",
  "^wg%d+%.conf$",
  "^wpa_supplicant.*%.conf$",
  "%.nmconnection$",
  "%.age$",
  "%.asc$",
  "%.gpg$",
  "%.jks$",
  "%.kdbx?$",
  "%.key$",
  "%.keystore$",
  "%.ovpn$",
  "%.p12$",
  "%.p8$",
  "%.pem$",
  "%.pfx$",
  "%.pgp$",
  "%.ppk$",
  "%.tfstate$",
  "%.tfvars$",
  "%.tfvars%.json$",
  "_history$",
}
-- What a copy or a variant of such a file has after its name.
local copy_endings = {
  "~$",
  "%.local$",
  "%.private$",
  "%.bak$",
  "%.backup$",
  "%.old$",
  "%.orig$",
  "%.save$",
  "%.tmp$",
  "%.%d+$",
}
local secret_folders = {
  "/%.ssh/",
  "/%.gnupg/",
  "/%.aws/",
  "/%.azure/",
  "/%.docker/",
  "/%.kube/",
  "/%.password%-store/",
  "/%.config/gcloud/",
  "/%.config/op/",
  "/%.config/rclone/",
  "/keyrings/",
  "/wireguard/",
}
-- In these, source code is no secret.
local secret_data_folders = { "/credentials/", "/secrets?/" }

local function has_pattern(text, patterns)
  for _, pattern in ipairs(patterns) do
    if text:find(pattern) then
      return true
    end
  end
  return false
end

local function has_secret_name(path)
  local name = vim.fs.basename(path)
  for _ = 1, 3 do
    for _, ending in ipairs(copy_endings) do
      name = name:gsub(ending, "")
    end
  end
  local lower, folders = name:lower(), path:lower()
  if has_pattern(lower, secret_names) or has_pattern(folders, secret_folders) then
    return true
  end
  if source_endings[lower:match("%.(%w+)$")] then
    local stem, variant = lower:match("^%.?(%a+)[._-]?(%a*)%.%w+$")
    return stem ~= nil and secret_stems[stem] ~= nil and (variant == "" or variants[variant] ~= nil)
  end
  if has_pattern(lower, secret_parts) or has_pattern(folders, secret_data_folders) then
    return true
  end
  for word in name:gsub("(%l)(%u)", "%1 %2"):lower():gmatch("%w+") do
    if secret_words[word] then
      return true
    end
  end
  return false
end

-- Texts that Git has written for one edit. It writes them anew for the next.
local git_messages = {
  COMMIT_EDITMSG = true,
  EDIT_DESCRIPTION = true,
  MERGE_MSG = true,
  NOTES_EDITMSG = true,
  SQUASH_MSG = true,
  TAG_EDITMSG = true,
  ["addp-hunk-edit.diff"] = true,
  ["git-rebase-todo"] = true,
}

-- An absolute name, and what it is after its links. Nil for an address.
local function names_of(path)
  if path == "" or path:find("^%a[%w+.-]+://") then
    return nil
  end
  local name = vim.fs.normalize(vim.fn.fnamemodify(path, ":p"))
  return { name, resolve(name) }
end

--- Whether the text of a file may be a secret, by its name. This is a wide net, for a new
--- copy of the text that nobody has asked for. What `setup` turns off would be missed for
--- these files, so it goes by `is_private` alone.
---@param path string
---@return boolean
function M.may_hold_secrets(path)
  local names = names_of(path)
  if not names then
    return true
  end
  return has_secret_name(names[1]) or has_secret_name(names[2]) or M.is_private(path)
end

--- Whether a file is there for one edit only: a message for Git, or a file in a folder for
--- temporary files, as those are that `sudoedit`, `pass edit`, and `kubectl edit` open.
---@param path string
---@return boolean
function M.is_temporary(path)
  local dirs = { "/tmp", "/var/tmp", "/dev/shm", "/var/folders", "/run", uv.os_tmpdir() }
  for _, name in ipairs(names_of(path) or {}) do
    if git_messages[vim.fs.basename(name)] then
      return true
    end
    for _, dir in ipairs(dirs) do
      if vim.startswith(name, dir .. "/") or vim.startswith(name, resolve(dir) .. "/") then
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
