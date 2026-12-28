-- Unsaved text outlives the editor, as in VS Code.
--
-- While a file has unsaved changes, a copy of its text is kept in Neovim's state folder.
-- When the editor dies, because its pane was closed, or it was killed, or the machine went
-- down, the next editor that shows the file puts the text back, marked as unsaved. It never
-- writes the file. Saving, undoing the changes, or quitting without saving drops the copy.
--
-- These are no swap files: recovering one after the file has changed mixes the old and the
-- new text without a word. A copy here has the whole text, and knows which file it is from.
-- When that has changed since, the file is shown as it is, and `:UnsavedText` the copy.

local uv = vim.uv
local private_files = require("config.private-files")

local M = {}

-- How long after a change its text is copied, and how large a text is still copied. That
-- takes some ms for each MB, so a larger one waits until nothing has been typed for as long.
local delay_ms = 1000
local at_once_bytes = 1024 * 1024
local limit_bytes = 10 * 1024 * 1024
-- A copy that nobody has asked for is dropped after this time.
local keep_days = 30

-- What belongs to each buffer with unsaved text:
--   path   the file that the text is for
--   file   its copy, from when there is one
--   tick   the buffer's `changedtick` for that copy
--   seen   the same when the timer last looked
local unsaved = {}
-- The file under each buffer when it was read or written: its size and time.
local bases = {}
-- Copies of the file of a buffer that is changed on disk since, the newest first.
local kept = {}

local timer
local has_warned = {}

local function folder()
  return vim.fs.joinpath(vim.fn.stdpath("state"), "unsaved-text")
end

local function say(text, level)
  vim.schedule(function()
    vim.notify(text, level or vim.log.levels.INFO, { title = "Unsaved text" })
  end)
end

local function warn_once(reason, text)
  if not has_warned[reason] then
    has_warned[reason] = true
    say(text, vim.log.levels.WARN)
  end
end

local function short_name(buf)
  return vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ":t")
end

-- The path that a buffer's copy is for, or nil when it gets none.
local function path_of(buf)
  if not vim.api.nvim_buf_is_loaded(buf) or vim.bo[buf].buftype ~= "" then
    return nil
  end
  local name = vim.api.nvim_buf_get_name(buf)
  if name == "" or private_files.may_hold_secrets(name) or private_files.is_temporary(name) then
    return nil
  end
  return uv.fs_realpath(name) or name
end

-- What tells one version of a file from another. "" when there is no file.
local function version_of(path)
  local stat = uv.fs_stat(path)
  return stat and ("%d %d %d"):format(stat.size, stat.mtime.sec, stat.mtime.nsec) or ""
end

local function prefix_of(path)
  return vim.fn.sha256(path):sub(1, 32) .. "-"
end

local function bytes_of(buf)
  return vim.api.nvim_buf_get_offset(buf, vim.api.nvim_buf_line_count(buf))
end

local function make_folder()
  local dir = folder()
  vim.fn.mkdir(vim.fs.dirname(dir), "p")
  uv.fs_mkdir(dir, tonumber("700", 8))
  -- Also when it was there already, with other rights.
  return uv.fs_chmod(dir, tonumber("700", 8))
end

-- Write a file that nobody else can read, as a whole or not at all. The disk can take long,
-- which would be felt while typing, so threads of libuv do it, and `done` comes later.
-- `is_wanted` is asked at the last moment: the text can be saved or dropped meanwhile, and
-- when the editor quits then, `done` does not come any more.
local function write(file, data, is_wanted, done)
  local new = file .. ".new"
  uv.fs_open(new, "w", tonumber("600", 8), function(_, fd)
    if not fd then
      return done(false)
    end
    uv.fs_write(fd, data, nil, function(_, written)
      uv.fs_fsync(fd, function(failed)
        uv.fs_close(fd, function()
          if failed or written ~= #data or not is_wanted() then
            uv.fs_unlink(new, function()
              done(false)
            end)
          else
            uv.fs_rename(new, file, function(_, ok)
              if not is_wanted() then
                uv.fs_unlink(file, function() end)
              end
              done(ok)
            end)
          end
        end)
      end)
    end)
  end)
end

-- The same at the end of the editor, when no `done` would come.
local function write_now(file, data)
  local new = file .. ".last.new"
  local fd = uv.fs_open(new, "w", tonumber("600", 8))
  local written = fd and uv.fs_write(fd, data)
  if fd then
    uv.fs_close(fd)
  end
  if written ~= #data or not uv.fs_rename(new, file) then
    uv.fs_unlink(new)
  end
end

-- When a process has begun, or nil when there is none. Its number alone can belong to
-- another one by now.
local function start_of(pid)
  local file = io.open(("/proc/%d/stat"):format(pid))
  if file then
    local stat = file:read("a")
    file:close()
    return vim.split(stat:match("^.*%) (.*)$") or "", " ")[20]
  end
  if uv.fs_stat("/proc/self/stat") then
    return nil
  end
  -- macOS
  local ps = io.popen(("LC_ALL=C TZ=UTC0 ps -o lstart= -p %d 2>/dev/null"):format(pid))
  local start = ps and vim.trim(ps:read("a")) or ""
  if ps then
    ps:close()
  end
  return start ~= "" and start or nil
end

local own_start

-- The text of a buffer, with a header line.
local function encode(buf, path)
  local win = vim.fn.bufwinid(buf)
  own_start = own_start or start_of(uv.os_getpid())
  local header = vim.json.encode({
    path = path,
    base = bases[buf] or "",
    time = os.time(),
    pid = uv.os_getpid(),
    start = own_start,
    line = win ~= -1 and vim.api.nvim_win_get_cursor(win)[1] or nil,
  })
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  table.insert(lines, 1, header)
  return table.concat(lines, "\n")
end

local function decode(data)
  local lines = vim.split(data, "\n", { plain = true })
  local ok, header = pcall(vim.json.decode, table.remove(lines, 1))
  if not ok or type(header) ~= "table" or type(header.pid) ~= "number" or #lines == 0 then
    return nil
  end
  return header, lines
end

-- Files that are on their way out. Those that are still there at the end go then.
local dropping = {}

local function remove(file)
  dropping[file] = true
  uv.fs_unlink(file, function()
    dropping[file] = nil
  end)
end

local hold_autowrite

local function drop(buf)
  local state = unsaved[buf]
  unsaved[buf] = nil
  if state and state.came_back then
    hold_autowrite()
  end
  for _, file in pairs({ state and state.file, state and state.replaces }) do
    remove(file)
  end
end

local copies_made = 0

-- LazyVim has 'autowrite' on, so `:make` and `:!` save the text first. For text that came
-- back that would be a save which nobody asked for, so the option is off until it is saved
-- or dropped.
local autowrite

hold_autowrite = function()
  local is_held = false
  for _, state in pairs(unsaved) do
    is_held = is_held or state.came_back
  end
  if is_held and autowrite == nil then
    autowrite, vim.o.autowrite = vim.o.autowrite, false
  elseif not is_held and autowrite ~= nil then
    vim.o.autowrite, autowrite = autowrite, nil
  end
end

-- Copy the text of a buffer. The copy before stays until the new one is complete.
local function copy(buf, state, is_last)
  local tick = vim.api.nvim_buf_get_changedtick(buf)
  if not state.name then
    copies_made = copies_made + 1
    make_folder()
    state.name = vim.fs.joinpath(
      folder(),
      -- With the time, because a dead editor can have had the same number.
      ("%s%d-%d-%d"):format(prefix_of(state.path), uv.os_getpid(), os.time(), copies_made)
    )
  end
  local data = encode(buf, state.path)
  if is_last then
    write_now(state.name, data)
    state.tick = tick
    return
  end
  state.is_writing = true
  write(
    state.name,
    data,
    function()
      return unsaved[buf] == state
    end,
    vim.schedule_wrap(function(ok)
      state.is_writing = false
      if unsaved[buf] ~= state then
        -- Saved or dropped in the meantime.
        remove(state.name)
        return
      end
      if not ok then
        warn_once(
          "write",
          "Unsaved text cannot be kept: " .. folder() .. " is full, or not writable."
        )
        return
      end
      state.file, state.tick = state.name, tick
      if state.replaces then
        remove(state.replaces)
        state.replaces = nil
      end
    end)
  )
end

-- Whether there is, or was, somebody to give the text back to. A script has nobody.
local had_terminal = false
local function has_user()
  had_terminal = had_terminal or #vim.api.nvim_list_uis() > 0
  return had_terminal
end

-- Whether the editor ends because the user said so: `:q!`, `:cq`, "No" to the question
-- whether to save. A signal is no decision, and neither is a terminal that is gone.
local function is_chosen_end()
  return vim.v.dying == 0 and #vim.api.nvim_list_uis() > 0
end

local start_timer, note_changes, watch

-- Copy what has changed. `is_last` is when the editor ends: then nothing waits, and nothing
-- is dropped. After a signal, Neovim has closed the texts already, and the copies of a
-- moment ago are all there is.
local function copy_changed(is_last)
  local is_waiting = false
  for _, buf in ipairs(vim.tbl_keys(unsaved)) do
    local state = unsaved[buf]
    if not vim.api.nvim_buf_is_loaded(buf) then
      if not is_last then
        drop(buf)
      end
    elseif not vim.bo[buf].modified then
      drop(buf)
    elseif state.is_writing and not is_last then
      is_waiting = true
    elseif state.tick ~= vim.api.nvim_buf_get_changedtick(buf) then
      local tick, bytes = vim.api.nvim_buf_get_changedtick(buf), bytes_of(buf)
      if bytes > limit_bytes then
        warn_once(buf, short_name(buf) .. " is too large to keep its unsaved text.")
      elseif bytes > at_once_bytes and state.seen ~= tick and not is_last then
        state.seen, is_waiting = tick, true
      else
        copy(buf, state, is_last)
      end
    end
  end
  if is_waiting then
    start_timer()
  end
end

start_timer = function()
  if timer:is_active() then
    return
  end
  timer:start(
    delay_ms,
    0,
    vim.schedule_wrap(function()
      -- At the end, VimLeavePre and BufUnload decide.
      if vim.v.exiting == vim.NIL then
        note_changes()
        copy_changed(false)
      end
    end)
  )
end

-- Note whether a buffer has unsaved text. The timer copies it.
local function note(buf)
  if not vim.api.nvim_buf_is_loaded(buf) then
    -- When the editor ends, its copy is all there is.
    return
  end
  if not vim.bo[buf].modified then
    drop(buf)
  elseif not unsaved[buf] and has_user() then
    local path = path_of(buf)
    if path then
      unsaved[buf] = { path = path }
      watch(buf)
      start_timer()
    end
  end
end

note_changes = function()
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    note(buf)
  end
end

-- Every change of a text starts the timer, also when a language server edits a file that
-- no window shows, which no event tells of. While typing, this is all there is to do.
local watched = {}
watch = function(buf)
  if watched[buf] or vim.bo[buf].buftype ~= "" or not vim.api.nvim_buf_is_loaded(buf) then
    return
  end
  watched[buf] = vim.api.nvim_buf_attach(buf, false, {
    on_lines = function()
      start_timer()
    end,
    -- Without it, a file that is loaded again is watched no more.
    on_reload = function()
      start_timer()
    end,
    on_detach = function()
      watched[buf] = nil
    end,
  })
end

-- An editor that still runs has its text itself.
local function is_running(header)
  return header.start ~= nil and header.start == start_of(header.pid)
end

local function read(file)
  local handle = io.open(file, "rb")
  if not handle then
    return nil
  end
  local header, lines = decode(handle:read("a") or "")
  handle:close()
  return header and { file = file, header = header, lines = lines }
end

-- The copies of a file that dead editors have left, the newest first.
local function left_behind(path)
  local prefix, copies = prefix_of(path), {}
  for name in vim.fs.dir(folder()) do
    if vim.startswith(name, prefix) and not vim.endswith(name, ".new") then
      local found = read(vim.fs.joinpath(folder(), name))
      if found and found.header.path == path and not is_running(found.header) then
        copies[#copies + 1] = found
      end
    end
  end
  table.sort(copies, function(a, b)
    return a.header.time > b.header.time
  end)
  return copies
end

local function when(copy_of_text)
  local time = copy_of_text.header.time
  return os.date(os.date("%x", time) == os.date("%x") and "%H:%M" or "%d %b, %H:%M", time)
end

local function put_back(buf, found)
  local is_shown = vim.api.nvim_get_current_buf() == buf
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, found.lines)
  -- Not when he has asked for a place, or a jump has.
  if is_shown and found.header.line and vim.api.nvim_win_get_cursor(0)[1] == 1 then
    pcall(vim.api.nvim_win_set_cursor, 0, { found.header.line, 0 })
  end
  -- The old copy goes when there is one of this editor.
  unsaved[buf] = { path = found.header.path, replaces = found.file, came_back = true }
  hold_autowrite()
  copy(buf, unsaved[buf])
  say(
    ("Unsaved text of %s is back (%s). Save it, or undo to drop it."):format(
      short_name(buf),
      when(found)
    )
  )
end

local function is_same_text(buf, lines)
  return vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), lines)
end

-- Once for each text: when nobody wants it, the file opens without a word from then on.
local told = "-told"
local function say_kept(buf)
  local is_new = false
  for _, found in ipairs(kept[buf]) do
    if not vim.endswith(found.file, told) then
      is_new = true
      if uv.fs_rename(found.file, found.file .. told) then
        found.file = found.file .. told
      end
    end
  end
  if not is_new then
    return
  end
  say(
    ("There is other unsaved text of %s (%s).\n:UnsavedText shows it, :UnsavedText! drops it."):format(
      short_name(buf),
      when(kept[buf][1])
    )
  )
end

-- Look for left text once the file is on the screen. A buffer that only a language server
-- has loaded, to edit it, waits until then. A script gets the file as it is.
local function look_for_text(buf)
  if not vim.api.nvim_buf_is_loaded(buf) or #vim.fn.win_findbuf(buf) == 0 or not has_user() then
    return
  end
  vim.b[buf].unsaved_text_checked = true
  local path = path_of(buf)
  if not path or not uv.fs_stat(folder()) then
    return
  end
  local copies = left_behind(path)
  local others = {}
  for index, found in ipairs(copies) do
    if is_same_text(buf, found.lines) then
      remove(found.file)
    elseif
      index == 1
      and found.header.base == bases[buf]
      and not vim.bo[buf].modified
      and vim.bo[buf].modifiable
      and not vim.bo[buf].readonly
    then
      put_back(buf, found)
    else
      others[#others + 1] = found
    end
  end
  kept[buf] = others[1] and others or nil
  if others[1] then
    say_kept(buf)
  end
end

-- After the event that has loaded the file: text that is set in it counts as read.
local function look_later(buf)
  vim.schedule(function()
    if vim.api.nvim_buf_is_valid(buf) and not vim.b[buf].unsaved_text_checked then
      look_for_text(buf)
    end
  end)
end

-- The kept text next to the file, with the differences.
local function show_kept(opts)
  local buf = vim.b.unsaved_text_of or vim.api.nvim_get_current_buf()
  local copies = kept[buf]
  if not copies then
    say("There is no other unsaved text for this file.")
    return
  end
  if opts.bang then
    -- Only the one that was shown.
    remove(table.remove(copies, 1).file)
    if copies[1] then
      say(("There is one more, of %s."):format(when(copies[1])))
    else
      kept[buf] = nil
    end
    return
  end
  local filetype = vim.bo[buf].filetype
  vim.cmd("diffthis")
  vim.cmd("vertical new")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, copies[1].lines)
  vim.bo.buftype, vim.bo.bufhidden, vim.bo.filetype = "nofile", "wipe", filetype
  vim.bo.modifiable = false
  vim.b.unsaved_text_of = buf
  vim.cmd("diffthis")
end

-- Copies that nobody has asked for, and halves of editors that were killed while copying.
-- An editor can run for longer than that.
local function clean()
  local now = os.time()
  for name in vim.fs.dir(folder()) do
    local file = vim.fs.joinpath(folder(), name)
    local stat = uv.fs_stat(file)
    local days = vim.endswith(name, ".new") and 1 or keep_days
    if stat and now - stat.mtime.sec > days * 24 * 60 * 60 then
      local found = read(file)
      if not (found and is_running(found.header)) then
        remove(file)
      end
    end
  end
end

---@param opts? { delay_ms?: integer, clean_ms?: integer } for tests, which cannot wait
function M.setup(opts)
  delay_ms = opts and opts.delay_ms or delay_ms
  timer = assert(uv.new_timer())
  local group = vim.api.nvim_create_augroup("config_unsaved_text", { clear = true })
  local function on(events, callback)
    vim.api.nvim_create_autocmd(events, { group = group, callback = callback })
  end
  on({ "BufReadPost", "BufNewFile", "BufWritePost" }, function(args)
    local name = vim.api.nvim_buf_get_name(args.buf)
    if args.event == "BufWritePost" then
      -- `:w OTHER` and a part of the text say nothing about this file.
      if not vim.bo[args.buf].modified and vim.fs.normalize(args.match) == name then
        bases[args.buf] = version_of(name)
        drop(args.buf)
      end
    else
      bases[args.buf] = version_of(name)
      -- `:e!` has dropped the changes.
      drop(args.buf)
      vim.b[args.buf].unsaved_text_checked = nil
      watch(args.buf)
      look_later(args.buf)
    end
  end)
  on("BufWinEnter", function(args)
    if not vim.b[args.buf].unsaved_text_checked and bases[args.buf] then
      look_later(args.buf)
    end
  end)
  -- At once, for the text that is saved or undone. Neovim 0.13 has another event for it.
  if vim.fn.exists("##BufModifiedSet") == 1 then
    on("BufModifiedSet", note_changes)
  else
    vim.api.nvim_create_autocmd("OptionSet", {
      group = group,
      pattern = "modified",
      callback = note_changes,
    })
  end
  on("BufUnload", function(args)
    -- `:bd!` has dropped the changes. When the editor ends, this can come before
    -- VimLeavePre.
    if vim.v.exiting == vim.NIL or is_chosen_end() then
      drop(args.buf)
    elseif vim.bo[args.buf].modified then
      note(args.buf)
      copy_changed(true)
      -- VimLeavePre can come later, and needs what is known about the file.
      return
    end
    bases[args.buf], kept[args.buf] = nil, nil
  end)
  -- `:saveas` and `:file`: the copy was for the other name.
  on("BufFilePost", function(args)
    local came_back = unsaved[args.buf] and unsaved[args.buf].came_back
    drop(args.buf)
    bases[args.buf] = version_of(vim.api.nvim_buf_get_name(args.buf))
    watch(args.buf)
    note(args.buf)
    if came_back and unsaved[args.buf] then
      unsaved[args.buf].came_back = true
      hold_autowrite()
    end
    start_timer()
  end)
  on("VimLeavePre", function()
    if is_chosen_end() then
      for _, buf in ipairs(vim.tbl_keys(unsaved)) do
        drop(buf)
      end
    else
      note_changes()
      copy_changed(true)
    end
    for file in pairs(dropping) do
      uv.fs_unlink(file)
    end
  end)
  vim.api.nvim_create_user_command("UnsavedText", show_kept, {
    bang = true,
    desc = "Show the unsaved text of an editor that died (! drops it)",
  })
  -- Not at the start, which this would slow down.
  vim.defer_fn(clean, opts and opts.clean_ms or 60 * 1000)
end

return M
