-- Keep Tree-sitter queries and compiled parsers working together.
--
-- A query names node types of one parser version, and one name the parser does
-- not know fails the whole query. nvim-treesitter's own queries match its
-- parsers only once those are rebuilt (treesitter-sync.lua), and queries that
-- other plugins ship match whatever parser their author had.
--
-- treesitter-sync.lua loads this file by path in a bare Neovim, so nothing at
-- the top level may need the rest of the config or a plugin.
local M = {}

local uv = vim.uv or vim.loop

-- Plugin query files currently used in part, "LANG/QUERY" -> source path.
-- `dot doctor` shows them, since the only other sign is a missing color.
M.trimmed = {}

--- @param path string
--- @return string
local function read(path)
  local file = assert(io.open(path, "rb"))
  local text = file:read("*a")
  file:close()
  return text
end

--- @param lang string
--- @param text string
--- @return boolean
local function parses(lang, text)
  return (pcall(vim.treesitter.query.parse, lang, text))
end

--- @param lang string
--- @return boolean
local function has_parser(lang)
  local ok, added = pcall(vim.treesitter.language.add, lang)
  return ok and added == true
end

--- Whether Neovim or nvim-treesitter ships this query along with its parser.
--- @param path string
--- @return boolean
local function is_stock(path)
  path = vim.fs.normalize(path)
  for _, root in ipairs({ vim.env.VIMRUNTIME, vim.fn.stdpath("data") .. "/site" }) do
    if vim.startswith(path, vim.fs.normalize(root) .. "/") then
      return true
    end
  end
  return false
end

--- The top-level patterns of a query that the installed parser accepts.
--- @param lang string
--- @param text string
--- @return string
local function fitting(lang, text)
  local kept = {}
  -- No injections: loading those needs a query again, possibly this one.
  local parser = vim.treesitter.get_string_parser(text, "query", { injections = { query = "" } })
  local root = parser:parse()[1]:root()
  for node in root:iter_children() do
    local pattern = vim.treesitter.get_node_text(node, text)
    if node:type() ~= "comment" and parses(lang, pattern) then
      kept[#kept + 1] = pattern
    end
  end
  return table.concat(kept, "\n") .. "\n"
end

--- Publish text under the cache directory; rename keeps other Neovims from
--- reading half a file.
--- @param name string
--- @param text string
--- @return string path
local function write_cache(name, text)
  local dir = vim.fn.stdpath("cache") .. "/treesitter-queries"
  vim.fn.mkdir(dir, "p")
  local path = dir .. "/" .. name
  local temp = path .. "." .. uv.os_getpid()
  local file = assert(io.open(temp, "wb"))
  file:write(text)
  file:close()
  assert(uv.fs_rename(temp, path))
  return path
end

--- Replace each plugin's query file the parser rejects with a copy holding only
--- the patterns it accepts. Stock queries stay as they are: if one of those does
--- not fit, the parser is stale, and hiding that would hide the real problem.
--- @param lang string
--- @param name string
--- @param files string[]
--- @return string[]
local function trim(lang, name, files)
  local result = {}
  for index, path in ipairs(files) do
    local text = read(path)
    if not is_stock(path) and not parses(lang, text) then
      M.trimmed[lang .. "/" .. name] = path
      local ok, copy = pcall(function()
        return write_cache(("%s-%s-%d.scm"):format(lang, name, index), fitting(lang, text))
      end)
      -- Without a copy, losing this file's colors beats losing all of them.
      path = ok and copy or nil
    end
    result[#result + 1] = path
  end
  return result
end

--- Let Neovim load a language's queries even when a plugin's part of them was
--- written for another version of the parser.
function M.setup()
  local query = vim.treesitter.query
  local get_files = query.get_files
  --- @diagnostic disable-next-line: duplicate-set-field
  query.get_files = function(lang, name, is_included)
    local files = get_files(lang, name, is_included)
    -- Included files belong to another language's query; the outer call sees
    -- the full list and the language that must accept it. Without a parser
    -- (`ecma` is only ever included) there is nothing to check against.
    if is_included or #files == 0 or not has_parser(lang) then
      return files
    end
    -- query.get() parses this same text next and query.parse() memoizes it, so
    -- the normal case costs no second parse.
    if parses(lang, table.concat(vim.tbl_map(read, files))) then
      return files
    end
    return trim(lang, name, files)
  end
end

--- Load every query of every parser on the runtimepath.
--- @return { name: string, err: string }[] broken
--- @return integer languages
function M.broken()
  local broken, seen = {}, {}
  local languages = 0
  for _, parser in ipairs(vim.api.nvim_get_runtime_file("parser/*.so", true)) do
    local lang = vim.fn.fnamemodify(parser, ":t:r")
    if not seen[lang] then
      seen[lang] = true
      languages = languages + 1
      for _, file in ipairs(vim.api.nvim_get_runtime_file("queries/" .. lang .. "/*.scm", true)) do
        local name = vim.fn.fnamemodify(file, ":t:r")
        local id = lang .. "/" .. name
        if not seen[id] then
          seen[id] = true
          local ok, err = pcall(vim.treesitter.query.get, lang, name)
          if not ok then
            broken[#broken + 1] = { name = id, err = tostring(err) }
          end
        end
      end
    end
  end
  table.sort(broken, function(a, b)
    return a.name < b.name
  end)
  return broken, languages
end

--- lazy.nvim build step for nvim-treesitter. LazyVim's own step starts the
--- parser rebuild without waiting, so quitting early leaves new queries on old
--- parsers for good. lazy.nvim runs builds as coroutines and resumes them after
--- each yield, so this waits without blocking the editor.
--- @param plugin table
function M.build(plugin)
  -- The scheduled update runs the same script itself after lazy.nvim exits, so
  -- it also covers runs that did not change the plugin.
  if vim.env.NVIM_LAZY_UPDATE == "1" then
    return
  end
  local updated = plugin._ and plugin._.updated or {}
  -- Termux starts programs through Android's linker, which is then what
  -- progpath names. The binary then comes from this Neovim's own prefix, since
  -- `nvim` on PATH is a launcher with dependencies of its own.
  local nvim = vim.v.progpath
  if not vim.fs.basename(nvim):match("^nvim") then
    nvim = vim.fn.fnamemodify(vim.env.VIMRUNTIME, ":h:h:h") .. "/bin/nvim"
  end
  local result
  vim.system({
    nvim,
    "--clean",
    "--headless",
    "-l",
    vim.fn.stdpath("config") .. "/lua/config/treesitter-sync.lua",
    plugin.dir,
    vim.fn.stdpath("data") .. "/site",
    updated.from,
  }, { text = true }, function(out)
    result = out
  end)
  while not result do
    coroutine.yield()
  end
  local text = vim.trim(result.stdout or "")
  if result.code ~= 0 then
    -- stderr holds nvim-treesitter's own log, with the reason a build failed.
    error(vim.trim(text .. "\n" .. (result.stderr or "")), 0)
  elseif text ~= "" then
    coroutine.yield(text .. "\nRestart Neovim to use the rebuilt parsers.")
  end
end

return M
