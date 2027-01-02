-- Rebuild outdated Tree-sitter parsers, or undo the update that outdated them.
--
--   nvim --clean --headless -l treesitter-sync.lua PLUGIN_DIR SITE_DIR [PREVIOUS]
--
-- SITE_DIR/queries links into nvim-treesitter's checkout, so updating the
-- plugin changes the queries at once while the compiled parsers stay old. This
-- rebuilds the outdated ones in a staging directory and loads the managed
-- parsers' queries against them before publishing, so a failed or killed run
-- leaves the installed parsers alone. If a rebuild fails and the new queries
-- need it, the plugin goes back to commit PREVIOUS, provided its queries fit
-- the installed parsers. A parser outside SITE_DIR is not this script's to
-- rebuild -- Neovim's own, say, when a package update moves it past the stock
-- queries -- so its broken queries do not fail the update; `dot doctor`
-- checks every installed query and names those.
--
-- It needs a process of its own: a parser that is already loaded cannot be
-- replaced, so only a fresh Neovim can test the new ones.
--
-- Exits 0 when the managed parsers and their queries match, 1 when they do
-- not or the plugin was moved back. Prints nothing when there was nothing
-- to do.
local plugin, site, previous = arg[1], arg[2], arg[3]

-- Editor startup waits up to 5 minutes for the scheduled update's lock, and
-- `dot doctor` calls an older lock stale, so finish well inside that.
local timeout_ms = (tonumber(vim.env.NVIM_TREESITTER_SYNC_TIMEOUT) or 180) * 1000

local uv = vim.uv
local parts = { "parser", "parser-info", "queries" }
local staging = site .. "/.staging"

local function finish(code, message)
  vim.fn.delete(staging, "rf")
  if message then
    io.write(message, "\n")
  end
  os.exit(code)
end

--- @param cmd string[]
--- @return boolean ok
--- @return string out stdout, or what went wrong
local function run(cmd)
  local ok, out = pcall(function()
    return vim.system(cmd, { text = true }):wait()
  end)
  if not ok then
    return false, tostring(out)
  end
  if out.code ~= 0 then
    return false, vim.trim(out.stderr or "")
  end
  return true, out.stdout or ""
end

local function read(path)
  local file = io.open(path, "rb")
  if not file then
    return nil
  end
  local text = file:read("*a")
  file:close()
  return text
end

--- The parser revision a plugin version wants; nil if it does not manage one.
--- @param parsers table contents of nvim-treesitter's parsers.lua
--- @param lang string
--- @return string?
local function wanted(parsers, lang)
  local parser = parsers[lang] or {}
  -- nvim-treesitter never updates tier 4, its unsupported languages.
  return parser.tier ~= 4 and parser.install_info and parser.install_info.revision or nil
end

--- @param dir string
--- @param lang string
--- @return string?
local function installed(dir, lang)
  return read(dir .. "/parser-info/" .. lang .. ".revision")
end

--- Installed languages whose parser is not the revision the plugin wants.
--- @param dir string
--- @return string[]
local function stale(dir)
  local parsers = require("nvim-treesitter.parsers")
  local langs = {}
  for name in vim.fs.dir(dir .. "/parser") do
    local lang = name:match("^(.*)%.so$")
    local revision = lang and wanted(parsers, lang)
    if revision and revision ~= installed(dir, lang) then
      langs[#langs + 1] = lang
    end
  end
  table.sort(langs)
  return langs
end

--- The parser table of an earlier plugin commit, if the installed parsers of
--- these languages are the ones it wanted. Going back to any other commit would
--- not repair them.
--- @param commit string?
--- @param langs string[]
--- @return table?
local function parsers_fitting(commit, langs)
  if not commit then
    return nil
  end
  local ok, out = run({ "git", "-C", plugin, "show", commit .. ":lua/nvim-treesitter/parsers.lua" })
  local chunk = ok and loadstring(out)
  local loaded, parsers = pcall(chunk or error)
  if not loaded or type(parsers) ~= "table" then
    return nil
  end
  for _, lang in ipairs(langs) do
    if wanted(parsers, lang) ~= installed(site, lang) then
      return nil
    end
  end
  return parsers
end

--- Move rebuilt languages from staging into place.
---
--- Renaming over a parser leaves it intact for a process that has it loaded. The
--- revision goes last, so a run killed in between leaves the language outdated
--- and the next run rebuilds it.
--- @param parsers table? publish only parsers this plugin version wants
local function publish(parsers)
  for name in vim.fs.dir(staging .. "/parser") do
    local lang = name:match("^(.*)%.so$")
    local revision = lang and installed(staging, lang)
    if
      revision
      and revision ~= installed(site, lang)
      and (not parsers or revision == wanted(parsers, lang))
    then
      local queries = "/queries/" .. lang
      if uv.fs_lstat(staging .. queries) then
        vim.fn.delete(site .. queries, "rf")
        assert(uv.fs_rename(staging .. queries, site .. queries))
      end
      for _, file in ipairs({ "/parser/" .. name, "/parser-info/" .. lang .. ".revision" }) do
        assert(uv.fs_rename(staging .. file, site .. file))
      end
    end
  end
end

vim.opt.runtimepath:prepend(plugin)
local outdated = stale(site)
if #outdated == 0 then
  finish(0)
end

vim.fn.delete(staging, "rf")
vim.fn.mkdir(staging, "p")
for _, part in ipairs(parts) do
  vim.fn.mkdir(site .. "/" .. part, "p")
  -- -P keeps the query links as links.
  local ok, err = run({ "cp", "-RP", site .. "/" .. part, staging .. "/" .. part })
  if not ok then
    finish(1, "could not stage parsers: " .. err)
  end
end

-- An interrupted `tree-sitter build` leaves a lock in its cache, and some versions
-- then refuse to build that language until someone removes it. A cache of its own
-- keeps old locks out of the way, and goes away with staging.
vim.env.XDG_CACHE_HOME = staging .. "/cache"

-- Where LazyVim's mason.nvim puts tree-sitter on hosts without a packaged one.
vim.env.PATH = vim.env.PATH .. ":" .. vim.fs.dirname(site) .. "/mason/bin"

local treesitter = require("nvim-treesitter")
treesitter.setup({ install_dir = staging })
local ran, err = pcall(function()
  -- Not update(): it stops at the first missing .revision file.
  treesitter.install(outdated, { force = true, summary = true }):wait(timeout_ms)
end)
local failed = stale(staging)

local here = vim.fs.dirname(debug.getinfo(1, "S").source:sub(2))
-- Only broken queries this script can act on fail it (see the header): the
-- parsers it manages -- in SITE_DIR and wanted by the plugin, so a tier 4 or
-- dropped language left in SITE_DIR cannot block every update either -- plus
-- whatever the rebuild just added to staging, parsers and query-only
-- languages alike, since publishing those is this script's own doing.
local parsers = require("nvim-treesitter.parsers")
local installed_langs, managed = {}, {}
for name in vim.fs.dir(site .. "/parser") do
  local lang = name:match("^(.*)%.so$")
  if lang then
    installed_langs[lang] = true
  end
end
for name in vim.fs.dir(staging .. "/parser") do
  local lang = name:match("^(.*)%.so$")
  if lang and (wanted(parsers, lang) or not installed_langs[lang]) then
    managed[lang] = true
  end
end
for lang in vim.fs.dir(staging .. "/queries") do
  if not uv.fs_lstat(site .. "/queries/" .. lang) then
    managed[lang] = true
  end
end
local broken = vim.tbl_filter(function(item)
  return managed[item.name:match("^[^/]+")]
end, dofile(here .. "/treesitter.lua").broken())
-- Of the languages that failed, those whose old parser the new queries rule out.
local names, needed = {}, {}
for _, item in ipairs(broken) do
  local lang = item.name:match("^[^/]+")
  names[#names + 1] = item.name
  if vim.list_contains(failed, lang) then
    needed[#needed + 1] = lang
  end
end

local reason = #failed == 0 and ""
  or ("could not rebuild %s%s"):format(
    table.concat(failed, ", "),
    ran and "" or " (" .. tostring(err):gsub("\n.*", "") .. ")"
  )

local old_parsers = #needed > 0 and parsers_fitting(previous, needed)
if old_parsers then
  local ok, git_err = run({ "git", "-C", plugin, "checkout", "--quiet", previous })
  if not ok then
    finish(
      1,
      ("%s; could not restore nvim-treesitter %s: %s"):format(reason, previous:sub(1, 8), git_err)
    )
  end
  -- A language that was stale before this update may have been repaired.
  publish(old_parsers)
  finish(1, ("%s; kept nvim-treesitter at %s"):format(reason, previous:sub(1, 8)))
end

publish()
-- Languages other queries inherit from, such as `ecma`, have no parser. The
-- installer adds the ones a rebuilt language newly requires.
for lang in vim.fs.dir(staging .. "/queries") do
  local queries = "/queries/" .. lang
  if not uv.fs_lstat(site .. queries) then
    assert(uv.fs_rename(staging .. queries, site .. queries))
  end
end

if #broken > 0 then
  finish(
    1,
    ("%squeries still broken: %s"):format(
      reason ~= "" and reason .. "; " or "",
      table.concat(names, ", ")
    )
  )
elseif reason ~= "" then
  finish(0, reason .. "; the old parser still works and the next update retries")
end
finish(0, "rebuilt parsers: " .. table.concat(outdated, ", "))
