local M = {}

local shdeps_cache = nil
local dep_root_cache = {}

local function source_path()
  local info = debug.getinfo(1, "S")
  local source = info and info.source or ""
  return source:gsub("^@", "")
end

local function dot_home()
  local home = source_path():match("^(.*)/%.config/nvim/lua/config/dot%-runtime%.lua$")
  if home and home ~= "" then
    return home
  end
  return vim.env.HOME or os.getenv("HOME") or ""
end

function M.shdeps()
  if not shdeps_cache then
    local home = dot_home()
    local lua_dir = os.getenv("SHDEPS_LUA_DIR")
    if type(lua_dir) ~= "string" or lua_dir == "" then
      lua_dir = home .. "/.local/lib/shdeps"
    end

    -- Shdeps owns this stable bootstrap link and retargets it whenever the
    -- active implementation changes. Dotfiles therefore supplies only its
    -- effective home; source/release discovery remains provider policy.
    shdeps_cache = dofile(lua_dir .. "/shdeps/bootstrap.lua").new({ home = home })
  end
  return shdeps_cache
end

-- Each question to shdeps starts a program and waits for it. Several parts of
-- the configuration ask one after another during startup, which took over 0.1
-- seconds on macOS. So at the first question, start them all side by side: the
-- names are those that the last startup asked for. Only the names are kept: an
-- answer that nobody took by the end of startup is dropped, as it may be old by
-- the time that somebody asks.
local questions = nil
local asked = {}

local function names_path()
  return vim.fs.joinpath(vim.fn.stdpath("state"), "startup-deps")
end

local function last_names()
  local file = io.open(names_path())
  if not file then
    return {}
  end
  local names = {}
  for name in file:lines() do
    -- The file only saves time, so ignore what cannot be a name.
    if name:match("^[%w_.-]+/[%w_.-]+$") and #names < 16 then
      names[#names + 1] = name
    end
  end
  file:close()
  return names
end

-- Once startup is over, drop what nobody took, and keep the names for the next
-- one, if they changed. An editor without a screen writes nothing.
local function finish_startup(before)
  vim.api.nvim_create_autocmd("VimEnter", {
    once = true,
    callback = function()
      questions = {}
    end,
  })
  vim.api.nvim_create_autocmd("UIEnter", {
    once = true,
    callback = function()
      local names = vim.tbl_keys(asked)
      table.sort(names)
      if not vim.deep_equal(names, before) then
        pcall(vim.fn.mkdir, vim.fn.stdpath("state"), "p")
        pcall(vim.fn.writefile, names, names_path())
      end
    end,
  })
end

local function start_questions()
  questions = {}
  if vim.v.vim_did_enter == 1 then
    return
  end
  local readable, names = pcall(last_names)
  names = readable and names or {}
  finish_startup(names)
  -- The provider does not say which program it runs. It is `shdeps` in the
  -- directory that it puts first, unless this variable names another.
  if #names < 2 or (vim.env.SHDEPS_BIN or "") ~= "" then
    return
  end
  local ok, env = pcall(function()
    return M.shdeps().env()
  end)
  local dir = ok and type(env) == "table" and (env.PATH or ""):match("^[^:]+")
  local program = dir and dir .. "/shdeps"
  if not program or vim.fn.executable(program) ~= 1 then
    return
  end
  for _, name in ipairs(names) do
    local started, process = pcall(
      vim.system,
      { program, "dep-root", name },
      { env = env, text = true }
    )
    questions[name] = started and process or nil
  end
end

local function dep_root(repo)
  if not questions then
    start_questions()
  end
  asked[repo] = true
  local process = questions[repo]
  questions[repo] = nil
  local result = process and process:wait()
  local root = result and result.code == 0 and vim.trim(result.stdout or "") or ""
  -- Without an answer, ask the usual way.
  return root ~= "" and root or M.shdeps().dep_root(repo)
end

local function valid_relpath(relpath)
  if type(relpath) ~= "string" or relpath == "" or relpath:find("\0", 1, true) then
    return false
  end
  if relpath:match("^[/\\]") or relpath:match("^%a:[/\\]") then
    return false
  end
  for part in relpath:gmatch("[^/\\]+") do
    if part == ".." then
      return false
    end
  end
  return true
end

-- Resolve the dependency once per Neovim process, then keep repeated schema
-- and adapter lookups in-process. The relative-path checks preserve dep-file's
-- lexical boundary before joining against the trusted dependency root.
function M.dep_file(repo, relpath)
  if not valid_relpath(relpath) then
    return nil
  end

  local root = dep_root_cache[repo]
  if root == false then
    return nil
  end
  if root == nil then
    root = dep_root(repo)
    if type(root) ~= "string" or root == "" then
      -- Collapse a synchronous startup batch without making absence sticky for
      -- the lifetime of a long-running editor. A later event-loop turn can
      -- discover a dependency installed by `dot update` while Neovim is open.
      dep_root_cache[repo] = false
      vim.schedule(function()
        if dep_root_cache[repo] == false then
          dep_root_cache[repo] = nil
        end
      end)
      return nil
    end
    dep_root_cache[repo] = root
  end

  local path = vim.fs.joinpath(root, relpath)
  local stat = (vim.uv or vim.loop).fs_stat(path)
  if not stat or stat.type ~= "file" or vim.fn.filereadable(path) ~= 1 then
    return nil
  end
  return path
end

-- The directories of the dependencies that this process has used.
function M.dep_roots()
  return vim.tbl_filter(function(root)
    return root ~= false
  end, vim.tbl_values(dep_root_cache))
end

-- Resolve a shdeps-managed dependency file and load it via dofile. Errors when
-- the file is missing unless opts.optional is set, in which case it returns nil
-- so adapters that degrade gracefully can fall back to other behavior.
function M.load_dep(repo, relpath, opts)
  opts = opts or {}
  local path = M.dep_file(repo, relpath)
  if not path then
    if opts.optional then
      return nil
    end
    error(repo .. "/" .. relpath .. " not found through shdeps")
  end
  return dofile(path)
end

return M
