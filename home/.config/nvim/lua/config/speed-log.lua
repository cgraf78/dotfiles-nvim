-- Records how long this Neovim kept its user waiting: at start, after a key,
-- and when quitting, each with the code that ran and how busy the machine was.
--
-- Slow moments are rare and depend on what is open, so a benchmark misses them.
-- This runs in every editor with a screen and costs nothing while it is idle.
--
-- - A wait lasts from a key until Neovim is ready for the next one (SafeState).
--   That includes Lua code that waits for a formatter or another process.
--   During such a wait timers still run. If they do, no Lua is waiting, and
--   Neovim does nothing, it waits for the user: after `d`, in a menu, or in a
--   terminal. A shell command that Vimscript waits for looks the same and is
--   missed, except in the last part of quitting.
-- - A second check sees the main loop itself stand still between keys.
-- - Lua stacks are sampled during activity only, and kept only for slow waits.
-- - The last part of quitting happens after Lua has ended. A sleeping `sh` that
--   holds the other end of a pipe sees the editor and its screen process go,
--   and leaves a file whose modification time is that moment.
--
-- Nothing leaves the machine. Records name file types, language servers, and
-- code files of Neovim, its plugins, and this configuration, but no other files
-- and no text. `vim.g.speed_log = false` turns all of it off.

local M = {}
local uv = vim.uv

local slow_ms = 100
local slow_start_ms = 1000
local tick_ms = 50
-- Stop watching this long after the last key.
local active_ns = 5e9
local sample_ms = 10
local max_slow = 20
local max_log_bytes = 512 * 1024

local dir = nil
local session = nil

local function now_ms()
  return uv.hrtime() / 1e6
end

local function round(ms)
  return math.floor(ms + 0.5)
end

local function read_file(path)
  local fd = uv.fs_open(path, "r", 0)
  if not fd then
    return nil
  end
  -- Files under /proc report no size.
  local text = uv.fs_read(fd, 65536, 0)
  uv.fs_close(fd)
  return text
end

local function append(path, text)
  local fd = uv.fs_open(path, "a", 384) -- 0600
  if fd then
    uv.fs_write(fd, text)
    uv.fs_close(fd)
  end
end

local function wall_ms()
  local seconds, micros = uv.gettimeofday()
  return seconds * 1000 + micros / 1000
end

-- Milliseconds that tasks of this machine have stood still for want of each
-- resource, since boot. For cpu the kernel reports no meaningful "full" value.
-- Empty where the kernel has no pressure counters, such as macOS.
local function stalls()
  local totals = {}
  for name, kind in pairs({ cpu = "some", io = "full", memory = "full" }) do
    local text = read_file("/proc/pressure/" .. name)
    local total = text and text:match(kind .. " [^\n]*total=(%d+)")
    totals[name] = total and tonumber(total) / 1000 or nil
  end
  return totals
end

-- Reading the counters takes as long as handling a key, so the baseline can be
-- a second older than the wait it is compared with.
local baseline = { at = 0, totals = {} }

local function mark_baseline(now)
  if now - baseline.at >= 1000 then
    baseline = { at = now, totals = stalls() }
  end
end

-- The processor time that Neovim itself has used.
local function own_cpu_ms()
  local usage = uv.getrusage()
  local user, system = usage.utime, usage.stime
  return (user.sec + system.sec) * 1000 + (user.usec + system.usec) / 1000
end

local function machine_since(before)
  local machine = { load = round(uv.loadavg()), over_ms = round(now_ms() - before.at) }
  for name, total in pairs(stalls()) do
    machine[name .. "_ms"] = before.totals[name] and round(total - before.totals[name]) or nil
  end
  return machine
end

local not_lua = "not in Lua"

-- Where Neovim, this configuration, and its plugins keep code. A name from
-- anywhere else can be a file or a text of the user.
local function code_roots()
  local roots = vim.api.nvim_list_runtime_paths()
  roots[#roots + 1] = vim.fn.stdpath("config")
  local dependencies = package.loaded["config.dot-runtime"]
  vim.list_extend(roots, dependencies and dependencies.dep_roots() or {})
  return roots
end

local function short_frame(frame, roots)
  -- Neovim's built-in modules have no directory.
  if frame == not_lua or frame:match("^vim/[%w_/-]+%.lua:%d+$") then
    return frame
  end
  for _, root in ipairs(roots) do
    if vim.startswith(frame, root .. "/") then
      return vim.fs.basename(root) .. frame:sub(#root + 1)
    end
  end
  return "other code"
end

-- Shorten stacks to `plugin/path:line` frames, the running one last. Until a
-- session is written, its records hold full paths: a timer cannot ask for the
-- roots, and this way nobody waits for it.
local function shorten(code, roots)
  for _, item in ipairs(code or {}) do
    local frames = {}
    for frame in item.stack:gmatch("[^;]+") do
      frames[#frames + 1] = short_frame(frame, roots)
    end
    item.stack = table.concat(frames, ";")
  end
end

local samples = {}
local last_sample = 0
local sampling = false

-- One call can stand for a long time in C code, but not for time that an
-- earlier sample already covers.
local function add_sample(ms, stack)
  local now = now_ms()
  samples[#samples + 1] = { now, math.min(ms, now - last_sample), stack }
  last_sample = now
  if #samples > 3000 then
    samples = vim.list_slice(samples, 1500)
  end
end

local own_file = debug.getinfo(1, "S").source:match("[^@]*$")

-- LuaJIT has one profiler, and the last one to start it owns it. So keep away
-- while somebody else, such as `jit.p` or a plugin, uses it.
local profiler = nil

local function load_profiler()
  local ok, profile = pcall(require, "jit.profile")
  if not ok then
    return { start = function() end, stop = function() end, dumpstack = tostring }
  end
  local own = { start = profile.start, stop = profile.stop, dumpstack = profile.dumpstack }
  profile.start = function(...)
    own.taken = true
    sampling = false
    return own.start(...)
  end
  profile.stop = function(...)
    own.taken = false
    return own.stop(...)
  end
  return own
end

local function start_sampling()
  profiler = profiler or load_profiler()
  if sampling or profiler.taken then
    return
  end
  sampling = true
  profiler.start("i" .. sample_ms, function(thread, count)
    local stack = profiler.dumpstack(thread, "pl;", -8)
    -- Time in Vimscript or in Neovim itself counts for the next Lua that runs,
    -- which is often this module.
    if stack:find(own_file, 1, true) then
      stack = not_lua
    end
    add_sample(count * sample_ms, stack)
  end)
end

local function stop_sampling()
  if sampling then
    sampling = false
    profiler.stop()
  end
  samples = {}
end

-- The stacks that were running most since `start`, with their time.
local function culprits(start)
  local counts = {}
  for _, sample in ipairs(samples) do
    if sample[1] >= start then
      counts[sample[3]] = (counts[sample[3]] or 0) + sample[2]
    end
  end
  local list = {}
  for stack, count in pairs(counts) do
    list[#list + 1] = { ms = round(count), stack = stack }
  end
  table.sort(list, function(a, b)
    return a.ms > b.ms
  end)
  return vim.list_slice(list, 1, 3)
end

-- What is open, without saying which file. Not callable from a timer.
local function context()
  local buf = vim.api.nvim_get_current_buf()
  local lines = vim.api.nvim_buf_line_count(buf)
  return {
    filetype = vim.bo[buf].filetype,
    lines = lines,
    kb = round(math.max(vim.api.nvim_buf_get_offset(buf, lines), 0) / 1024),
    buffers = #vim.fn.getbufinfo({ buflisted = 1 }),
    mode = vim.api.nvim_get_mode().mode,
  }
end

-- Neovim's own processor time at the start of the wait.
local cpu_before = 0

local function record(kind, start, finish)
  local ms = finish - start
  if kind ~= "start" then
    session.waits = session.waits + 1
    session.longest_ms = math.max(session.longest_ms, round(ms))
  end
  if #session.slow >= max_slow then
    return
  end
  local entry = {
    kind = kind,
    at_s = round((start - session.started) / 1000),
    ms = round(ms),
    -- Far below `ms` when Neovim waited for something, or was itself stopped.
    cpu_ms = round(own_cpu_ms() - cpu_before),
    machine = machine_since(baseline),
    code = culprits(start),
  }
  session.slow[#session.slow + 1] = entry
  vim.schedule(function()
    entry.open = context()
  end)
end

local timer = nil
local last_tick = nil
-- Neovim's processor time at the last tick.
local tick_cpu = 0
local last_key = 0
-- When the key came that Neovim is still working on.
local busy_since = nil

-- Neovim rests when it uses less processor time than this from one tick to the
-- next. On a busy machine it gets little time for its work, but more than this.
local rest_cpu_ms = 2
-- It rests between two steps of its work too, so believe it after this many.
local rest_ticks = 4
-- Since when Neovim rests although it still works on a key, and for how long.
local rest = nil

-- Functions that ask the user. `nvim_get_mode().blocking` stays false in them.
local asks = {
  confirm = true,
  getchar = true,
  getcharstr = true,
  input = true,
  inputlist = true,
  inputsecret = true,
}

-- Put the running functions of `thread`, or of this one without it, before
-- `frames`, from `level` outwards. Returns false when they ask the user.
local function add_frames(frames, thread, level)
  for at = level, level + 20 do
    local info = nil
    if thread then
      info = debug.getinfo(thread, at, "Slf")
    else
      info = debug.getinfo(at, "Slf")
    end
    if not info then
      break
    end
    if info.what == "C" then
      local _, argument = nil, nil
      if thread then
        _, argument = debug.getlocal(thread, at, 1)
      else
        _, argument = debug.getlocal(at, 1)
      end
      -- `vim.fn.NAME(...)` runs as `vim.call(NAME, ...)`.
      if info.func == vim.call and asks[argument] then
        return false
      end
      -- A coroutine has a stack of its own. `coroutine.resume` gets it as its
      -- argument, and a function made by `coroutine.wrap` keeps it.
      local _, kept = debug.getupvalue(info.func, 1)
      local inner = info.func == coroutine.resume and argument or kept
      if type(inner) == "thread" and not add_frames(frames, inner, 0) then
        return false
      end
    elseif info.currentline >= 0 and #frames < 8 then
      local source = info.source:match("^@([^;\n]*)$") or "?"
      table.insert(frames, 1, source .. ":" .. info.currentline)
    end
  end
  return true
end

-- The Lua code that waits for a process or a server, or nil when there is none,
-- and whether it asks the user instead. The profiler sees running code only, but
-- timers interrupt such a wait on top of its stack.
local function waiting_stack()
  local frames = {}
  -- Levels 1 to 4 are `add_frames`, this function, `wait_reason`, and `tick`.
  if not add_frames(frames, nil, 5) then
    return nil, true
  end
  return frames[1] and table.concat(frames, ";"), false
end

-- What Neovim waits for: Lua code, as its stack, or else whether it has a
-- question open, and whether a command or a completion menu needs another key.
local function wait_reason()
  local mode = vim.api.nvim_get_mode()
  -- Modes that start with `r` are prompts, such as "Press ENTER".
  if mode.blocking or mode.mode:find("^r") then
    return nil, true, false
  end
  local stack, asking = waiting_stack()
  return stack, asking, mode.mode:find("^no") or mode.mode:find("^[iR]v?[cx]")
end

local function stop_watching()
  timer:stop()
  last_tick = nil
  stop_sampling()
end

-- Neovim waits for the user from here on.
local function ready(at)
  if not busy_since then
    -- Work that no key started can end here. The next tick judges it, so leave
    -- it the samples and the baseline.
    return
  end
  if at - busy_since >= slow_ms then
    record("key", busy_since, at)
  end
  busy_since = nil
  rest = nil
  -- The time up to here is accounted for; the next tick must not see it again.
  last_tick = last_tick and at
  cpu_before = own_cpu_ms()
  mark_baseline(at)
  samples = {}
end

-- Whether Neovim used less than `limit` of processor time since the last tick. A
-- tick that comes late means that the main loop stood still, whatever the reason.
local function is_resting(now, cpu, limit)
  return last_tick and now - last_tick < 2 * tick_ms and cpu - tick_cpu < limit
end

-- After an answered question, the wait for the end of Neovim starts anew.
local function restart_quit(now)
  local quit = session.quit
  if quit and quit.asked then
    quit.asked = nil
    quit.start, quit.wall_ms, quit.baseline = now, wall_ms(), baseline
  end
end

local function tick()
  local now, cpu = now_ms(), own_cpu_ms()
  -- Lua also waits without a key that `on_key` has seen, as in a timer or in an
  -- `<expr>` mapping, whose key comes when its code has run.
  if not busy_since and last_tick and wait_reason() then
    busy_since = last_tick
  end
  local resting = is_resting(now, cpu, rest_cpu_ms)
  -- Where it is known that the user has the turn, something may still move on
  -- the screen.
  local nearly = is_resting(now, cpu, tick_ms / 2)
  tick_cpu = cpu
  if busy_since then
    local stack, asking, pending = wait_reason()
    if stack then
      add_sample(tick_ms, stack)
      rest = nil
    elseif session.quit then
      -- When Neovim quits, only a question makes it wait for the user.
      if asking and nearly then
        session.quit.asked = true
        ready(last_tick)
      end
    elseif (asking or pending) and nearly then
      ready(rest and rest.since or last_tick)
    elseif resting then
      rest = rest or { since = last_tick, ticks = 0 }
      rest.ticks = rest.ticks + 1
      if rest.ticks >= rest_ticks then
        ready(rest.since)
      end
    else
      rest = nil
    end
  elseif session.quit and session.quit.asked then
    -- The answer to a question while quitting is no key that `on_key` sees.
    local _, asking = wait_reason()
    if not asking then
      busy_since, cpu_before = last_tick, cpu
      restart_quit(last_tick)
    end
  else
    if last_tick and now - last_tick - tick_ms >= slow_ms then
      record("background", last_tick + tick_ms, now)
    end
    cpu_before = cpu
    mark_baseline(now)
    samples = {}
  end
  last_tick = now
  if not busy_since and not session.quit and uv.hrtime() - last_key > active_ns then
    stop_watching()
  end
end

local function on_key()
  last_key = uv.hrtime()
  local now, cpu = last_key / 1e6, own_cpu_ms()
  -- The next key of a command: the time before it was the user's.
  if busy_since and rest and is_resting(now, cpu, rest_cpu_ms) then
    ready(rest.since)
  end
  if not busy_since then
    busy_since = now
    -- A late tick: the code of an `<expr>` mapping has kept the main loop.
    if last_tick and now - last_tick - tick_ms >= slow_ms then
      busy_since = last_tick + tick_ms
    else
      cpu_before = cpu
    end
    restart_quit(now)
  end
  if not timer:is_active() then
    mark_baseline(busy_since)
    start_sampling()
    last_tick = now
    tick_cpu = cpu
    timer:start(tick_ms, tick_ms, tick)
  end
end

-- Closes when this process ends, and must not be collected before that.
local lifeline = nil

-- Leave `<name>.end` behind when this process and its screen process are gone.
-- A parent that stays is no screen process but a program that embeds Neovim, or
-- one that restarts it; then there is no end to report.
local function watch_end(name)
  lifeline = assert(uv.new_pipe())
  local script = 'read -r _; n=0; while kill -0 "$1" 2>/dev/null && [ "$n" -lt 1000 ]; do '
    .. 'sleep 0.01; n=$((n + 1)); done; [ "$n" -lt 1000 ] && : >"$2"'
  local process = uv.spawn("sh", {
    args = { "-c", script, "sh", tostring(uv.os_getppid()), dir .. "/" .. name .. ".end" },
    stdio = { lifeline, nil, nil },
    detached = true,
    cwd = "/",
  }, function() end)
  if process then
    process:unref()
  end
  lifeline:unref()
end

-- A session this old whose end nobody saw goes into the log without it, and the
-- end of a session that was killed is of no use.
local abandoned_s = 60

-- Move finished sessions into the log. Renaming claims one, so two editors that
-- start together never both take it.
local function collect()
  local log = dir .. "/log.jsonl"
  local stat = uv.fs_stat(log)
  if stat and stat.size > max_log_bytes then
    uv.fs_rename(log, log .. ".1")
  end
  local lines = {}
  for name in vim.fs.dir(dir) do
    local killed = name:match("^(%d+%-%d+)%.end$")
    local leftover = killed and uv.fs_stat(dir .. "/" .. name)
    if
      leftover
      and os.time() - leftover.mtime.sec > abandoned_s
      and not uv.fs_stat(dir .. "/" .. killed .. ".json")
    then
      uv.fs_unlink(dir .. "/" .. name)
    end

    local id = name:match("^(%d+%-%d+)%.json$")
    local path = id and dir .. "/" .. id
    local gone = id and uv.fs_stat(path .. ".end")
    local written = id and uv.fs_stat(path .. ".json")
    local due = written and (gone or os.time() - written.mtime.sec > abandoned_s)
    local claimed = due and path .. ".claimed." .. uv.os_getpid()
    if claimed and uv.fs_rename(path .. ".json", claimed) then
      local ok, entry = pcall(vim.json.decode, read_file(claimed) or "")
      if ok and type(entry) == "table" and type(entry.quit) == "table" then
        local ended = gone and gone.mtime.sec * 1000 + gone.mtime.nsec / 1e6
        entry.quit.ms = ended and round(ended - entry.quit.wall_ms) or nil
        lines[#lines + 1] = vim.json.encode(entry) .. "\n"
      end
      uv.fs_unlink(claimed)
      uv.fs_unlink(path .. ".end")
    end
  end
  if #lines > 0 then
    append(log, table.concat(lines))
  end
end

-- Runs before the editor asks about unsaved changes, and again when it leaves.
-- An answer to such a question starts anew, see `restart_quit`.
local function begin_quit()
  if session.quit and not session.quit.asked then
    return
  end
  local start = busy_since or now_ms()
  local jobs = vim.tbl_filter(function(channel)
    return channel.stream == "job"
  end, vim.api.nvim_list_chans())
  session.quit = {
    start = start,
    wall_ms = wall_ms() - (now_ms() - start),
    baseline = baseline,
    open = context(),
    jobs = #jobs,
    servers = vim.tbl_map(function(client)
      return client.name
    end, vim.lsp.get_clients()),
  }
end

-- The last Lua that runs. `ms` is filled in later, from the `.end` file.
local function finish_quit(name)
  begin_quit()
  local quit = session.quit
  quit.lua_ms = round(now_ms() - quit.start)
  quit.code = quit.lua_ms >= slow_ms and culprits(quit.start) or nil
  quit.machine = machine_since(quit.baseline)
  quit.start, quit.baseline = nil, nil
  stop_sampling()
  local roots = code_roots()
  shorten(quit.code, roots)
  for _, entry in ipairs(session.slow) do
    shorten(entry.code, roots)
  end
  append(
    dir .. "/" .. name .. ".json",
    vim.json.encode({
      time = os.date("!%Y-%m-%dT%H:%M:%SZ"),
      nvim = tostring(vim.version()),
      start_ms = session.start_ms,
      minutes = round((now_ms() - session.started) / 60000),
      waits = session.waits,
      longest_ms = session.longest_ms,
      slow = session.slow,
      quit = quit,
    })
  )
end

--- Start recording once a screen is attached.
---@param started_ns integer `uv.hrtime()` from the first line of init.lua
function M.setup(started_ns)
  if vim.g.speed_log == false or session then
    return
  end
  dir = vim.fn.stdpath("state") .. "/speed"
  local group = vim.api.nvim_create_augroup("config_speed_log", { clear = true })
  local function autocmd(event, callback, once)
    vim.api.nvim_create_autocmd(event, { group = group, once = once, callback = callback })
  end

  start_sampling()
  mark_baseline(now_ms())
  cpu_before = own_cpu_ms()
  -- The time until the user answers, or until somebody attaches a screen to a
  -- running editor, is not the start of Neovim.
  local waited = false
  autocmd("SwapExists", function()
    waited = true
  end)
  autocmd("VimEnter", function()
    if #vim.api.nvim_list_uis() == 0 then
      waited = true
      stop_sampling()
    end
  end, true)
  autocmd("UIEnter", function()
    if not pcall(vim.fn.mkdir, dir, "p", "0700") then
      stop_sampling()
      return
    end
    local started = started_ns / 1e6
    session = { started = started, waits = 0, longest_ms = 0, slow = {} }
    timer = assert(uv.new_timer())
    timer:unref()
    local name = ("%d-%d"):format(os.time(), uv.os_getpid())

    autocmd("SafeState", function()
      local ready_at = now_ms()
      session.start_ms = not waited and round(ready_at - started) or nil
      if not waited and session.start_ms >= slow_start_ms then
        record("start", started, ready_at)
      end
      stop_sampling()
      vim.on_key(on_key)
      autocmd("SafeState", function()
        ready(now_ms())
        if session.quit and vim.api.nvim_get_mode().mode:find("^r") then
          session.quit.asked = true
        else
          -- The editor is still here, so the last attempt to quit failed.
          session.quit = nil
        end
      end)
      -- After the first screen, so that neither delays it.
      vim.defer_fn(function()
        watch_end(name)
      end, 100)
      vim.defer_fn(collect, 2000)
    end, true)
    autocmd("ExitPre", begin_quit)
    autocmd("VimLeavePre", begin_quit)
    autocmd("VimLeave", function()
      finish_quit(name)
    end)
  end, true)
end

return M
