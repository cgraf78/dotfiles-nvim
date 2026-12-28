local selection = require("config.keymaps.vscode.selection")

local M = {}

-- Ctrl-F is the only search entrypoint that should auto-select the accepted
-- match. Native `/` and `?` searches remain plain Vim searches, so this flag is
-- set only by the VSCode-style mappings and cleared on accept/cancel.
local select_after_find = false

-- Ctrl-F finds the text as it is, like VS Code. The line and its history have only what is
-- typed, so that every key of the command line works. Enter leaves the line without a
-- search, and then searches for a pattern made of the text: after `\V`, only the backslash
-- is special, and the slash, which would end it. Native `/` stays a pattern.
local typed_text
local times = 1

local function literal(text)
  -- Other control characters, by number, are no keys for the search line.
  return "\\V"
    .. vim.fn.escape(text, [[\/]]):gsub("\n", [[\n]]):gsub("%c", function(char)
      return ("\\%%x%02x"):format(char:byte())
    end)
end

function M.set_pattern()
  vim.fn.setreg("/", literal(typed_text))
  typed_text = nil
end

-- mini.pairs would add the partner of a bracket or quote, and `print(` would find nothing.
-- These mappings belong to the buffer, and only while the search is open.
local paired = vim.split([[( ) [ ] { } " ' `]], " ")
local buffer, magic

local function close_find()
  select_after_find = false
  if magic ~= nil then
    vim.o.magic, magic = magic, nil
  end
  if buffer and vim.api.nvim_buf_is_valid(buffer) then
    for _, char in ipairs(paired) do
      pcall(vim.keymap.del, "c", char, { buffer = buffer })
    end
  end
  buffer = nil
end

local function open_find()
  close_find()
  select_after_find, typed_text, times = true, nil, vim.v.count1
  -- For the match that is shown while typing. A slash or backslash still ends it early.
  magic, vim.o.magic = vim.o.magic, false
  buffer = vim.api.nvim_get_current_buf()
  for _, char in ipairs(paired) do
    vim.keymap.set("c", char, char, { buffer = buffer, desc = "Find literally" })
  end
  return "/"
end

function M.find_selection()
  local text = selection.text()
  -- Line breaks and tabs are keys in the search line, so this is a pattern already.
  if text:find("%c") or vim.startswith(text, "\\V") then
    text = literal(text)
  end
  -- `<` as a key name, or the name of a key in the text would press that key.
  return "<C-\\><C-n>" .. open_find() .. text:gsub("<", "<lt>")
end

function M.start_find()
  return open_find()
end

function M.start_insert_find()
  return "<Esc>" .. open_find()
end

-- Build a Select-mode range from the active search match so typing can replace
-- it immediately. `searchpos("", "ce")` reuses the current search register and
-- lands on the match end without moving to another match.
local function select_current_search()
  if vim.fn.getreg("/") == "" then
    return false
  end

  local start = vim.api.nvim_win_get_cursor(0)
  local finish = vim.fn.searchpos("", "ce")
  if finish[1] == 0 then
    return false
  end

  vim.api.nvim_win_set_cursor(0, start)
  -- `gh` begins Select mode at once. A key that is fed for it would come after typed ones.
  vim.cmd("normal! gh")
  local finish_col = finish[2] - 1
  if vim.o.selection == "exclusive" then
    finish_col = finish[2]
  end
  vim.api.nvim_win_set_cursor(0, { finish[1], math.max(finish_col, 0) })
  return true
end

function M.select_match()
  if vim.fn.getchar(1) ~= 0 then
    -- Letters wait already, and would run as commands before the match is selected.
    select_current_search()
    return
  end
  -- After the mapping has ended: undo goes back to where the last command began, and that
  -- would be the place of the Ctrl-F, not the match.
  local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
  vim.schedule(function()
    if
      vim.api.nvim_get_current_win() == win
      and vim.api.nvim_get_current_buf() == buf
      and vim.fn.mode() == "n"
    then
      select_current_search()
    end
  end)
end

-- Leaving the search line would show the place of the Ctrl-F for a moment. A macro can
-- search again before the option is back.
local is_screen_kept = false
local function keep_screen()
  if is_screen_kept or vim.o.lazyredraw then
    return
  end
  is_screen_kept, vim.o.lazyredraw = true, true
  vim.schedule(function()
    is_screen_kept, vim.o.lazyredraw = false, false
  end)
end

function M.accept_find()
  -- This command-line <CR> mapping is global, so only intercept search command
  -- lines that came from our Ctrl-F path. Every other command line keeps the
  -- normal <CR> behavior.
  if not select_after_find or not vim.fn.getcmdtype():match("[/?]") then
    return "<CR>"
  end
  -- With nothing typed, Enter finds the last text again. A selection of several lines has
  -- its `\V`.
  local line = vim.fn.getcmdline()
  local search = ""
  if line ~= "" and not vim.startswith(line, "\\V") then
    typed_text = line
    search = "<Cmd>lua require('config.keymaps.vscode.find').set_pattern()<CR><Cmd>normal! "
      .. times
      .. "n<CR>"
    keep_screen()
  end
  -- A search that fails drops the last part.
  return "<CR>" .. search .. "<Cmd>lua require('config.keymaps.vscode.find').select_match()<CR>"
end

function M.setup()
  -- `vscode.lua` can be re-sourced while this module stays cached. Reset the
  -- transient Ctrl-F state here to preserve the old file-local reload behavior.
  close_find()

  vim.api.nvim_create_autocmd("CmdlineLeave", {
    group = vim.api.nvim_create_augroup("dot_vscode_find", { clear = true }),
    callback = function()
      -- Escaping Ctrl-F should not make the next unrelated `/` search enter
      -- Select mode just because the flag was still armed. `getcmdtype()` is empty when
      -- Backspace has closed the command line.
      if vim.v.event.cmdtype:match("[/?]") then
        close_find()
        if typed_text then
          vim.cmd("let v:event.abort = v:true")
        end
      end
    end,
  })
end

local function has_search_match()
  if vim.fn.getreg("/") == "" then
    return false
  end

  -- Insert-mode search navigation should be a no-op when there is no real
  -- match; leaving Insert mode just to discover that would eat the next typed
  -- character.
  local ok, count = pcall(vim.fn.searchcount, { recompute = true, maxcount = 1 })
  return ok and (count.total or 0) > 0
end

local function resume_insert(cursor)
  local win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_get_current_buf()

  -- Insert-mode mappings finish by returning through Normal mode. Resume one
  -- tick later so failed search movement stays transparent to continued typing.
  vim.schedule(function()
    if not vim.api.nvim_win_is_valid(win) then
      return
    end
    if vim.api.nvim_get_current_win() ~= win then
      return
    end
    if not vim.api.nvim_buf_is_valid(buf) or vim.api.nvim_win_get_buf(win) ~= buf then
      return
    end
    pcall(vim.api.nvim_win_set_cursor, win, cursor)
    vim.cmd("startinsert")
  end)
end

function M.select_previous_search(from_insert)
  from_insert = from_insert == true
  local mode = vim.fn.mode()
  local cursor = vim.api.nvim_win_get_cursor(0)
  local start
  if from_insert then
    vim.cmd("stopinsert")
  elseif mode:match("[vVsS]") then
    start = selection.bounds()
    vim.api.nvim_feedkeys(vim.keycode("<C-\\><C-n>"), "x", false)
  end

  if vim.fn.getreg("/") == "" then
    if from_insert then
      resume_insert(cursor)
    end
    return
  end

  if start then
    vim.api.nvim_win_set_cursor(0, { start.line, math.max(start.col - 1, 0) })
  end
  -- Use explicit no-wrap searches so wrapping always lands on a real previous
  -- match instead of depending on the user's global 'wrapscan' setting.
  if vim.fn.search("", "bW") == 0 then
    local line = vim.api.nvim_buf_line_count(0)
    local col = #vim.api.nvim_buf_get_lines(0, line - 1, line, false)[1]
    vim.api.nvim_win_set_cursor(0, { line, col })
    vim.fn.search("", "bW")
  end
  if not select_current_search() and from_insert then
    resume_insert(cursor)
  end
end

function M.select_next_search(from_insert)
  from_insert = from_insert == true
  local mode = vim.fn.mode()
  local cursor = vim.api.nvim_win_get_cursor(0)
  local finish
  if from_insert then
    vim.cmd("stopinsert")
  elseif mode:match("[vVsS]") then
    _, finish = selection.bounds()
    vim.api.nvim_feedkeys(vim.keycode("<C-\\><C-n>"), "x", false)
  end

  if vim.fn.getreg("/") == "" then
    if from_insert then
      resume_insert(cursor)
    end
    return
  end

  if finish then
    vim.api.nvim_win_set_cursor(0, { finish.line, math.max(finish.col - 1, 0) })
  end
  -- See select_previous_search(): VSCode-style find navigation should wrap
  -- consistently even when Vim's native search wrapping is disabled.
  if vim.fn.search("", "W") == 0 then
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.fn.search("", "W")
  end
  if not select_current_search() and from_insert then
    resume_insert(cursor)
  end
end

function M.select_previous_search_from_insert()
  if not has_search_match() then
    return
  end

  local win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_get_current_buf()
  vim.cmd("stopinsert")
  vim.schedule(function()
    if not vim.api.nvim_win_is_valid(win) or vim.api.nvim_get_current_win() ~= win then
      return
    end
    if
      not vim.api.nvim_buf_is_valid(buf)
      or vim.api.nvim_win_get_buf(win) ~= buf
      or vim.fn.mode() ~= "n"
    then
      return
    end
    M.select_previous_search()
  end)
end

function M.select_next_search_from_insert()
  if not has_search_match() then
    return
  end

  local win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_get_current_buf()
  vim.cmd("stopinsert")
  vim.schedule(function()
    if not vim.api.nvim_win_is_valid(win) or vim.api.nvim_get_current_win() ~= win then
      return
    end
    if
      not vim.api.nvim_buf_is_valid(buf)
      or vim.api.nvim_win_get_buf(win) ~= buf
      or vim.fn.mode() ~= "n"
    then
      return
    end
    M.select_next_search()
  end)
end

return M
