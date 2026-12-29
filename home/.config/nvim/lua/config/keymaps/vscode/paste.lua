local selection = require("config.keymaps.vscode.selection")

local M = {}

local namespace = vim.api.nvim_create_namespace("dot_vscode_paste")

-- Where the last paste from Normal mode has ended. The cursor goes there, but cannot be behind
-- the last character of a line, so the next paste would go into the text of this one. It goes
-- to this place instead, unless anything has happened since.
local ended
local watch

local function is_unmoved(cursor)
  cursor = cursor or vim.api.nvim_win_get_cursor(0)
  return vim.api.nvim_get_current_buf() == ended.buf
    and vim.api.nvim_get_current_win() == ended.win
    and vim.api.nvim_buf_get_changedtick(ended.buf) == ended.tick
    and cursor[1] == ended.cursor[1]
    and cursor[2] == ended.cursor[2]
end

local function remember(row, col)
  ended = {
    buf = vim.api.nvim_get_current_buf(),
    win = vim.api.nvim_get_current_win(),
    row = row,
    col = col,
    cursor = vim.api.nvim_win_get_cursor(0),
  }
  ended.tick = vim.api.nvim_buf_get_changedtick(ended.buf)
  -- Also when the cursor moves away and comes back.
  watch = watch
    or vim.api.nvim_create_autocmd("CursorMoved", {
      callback = function()
        if ended and is_unmoved() then
          return
        end
        ended, watch = nil, nil
        return true
      end,
    })
end

-- To the end of what was pasted, as in VS Code. Counted from 0.
local function go_behind(row, col)
  vim.api.nvim_win_set_cursor(0, { row + 1, col })
  remember(row, col)
end

-- Where a paste from Normal mode goes, counted from 0.
---@param cursor? integer[] when it is another one than now
local function next_place(cursor)
  cursor = cursor or vim.api.nvim_win_get_cursor(0)
  local last = ended and is_unmoved(cursor) and ended or nil
  ended = nil
  if last then
    return last.row, last.col
  end
  return cursor[1] - 1, cursor[2]
end

-- The register of the command, for `normal!`. Before the first command of all, Neovim calls it
-- `"` also when the clipboard is meant.
local function register_prefix()
  return vim.v.register == '"' and "" or '"' .. vim.v.register
end

-- Whether what a register has put in front of a place is text, whole lines, or a block. The
-- marks tell it. Reading the register once more could start a clipboard program.
---@param finish integer[] where the place is now
local function kind_of_put(finish)
  local first, last = vim.api.nvim_buf_get_mark(0, "["), vim.api.nvim_buf_get_mark(0, "]")
  if last[1] <= finish[1] then
    return "lines"
  end
  return last[1] > finish[1] + 1 and last[1] > first[1] and "block" or "text"
end

-- After a put at a place, which is now here. Whole lines are above it, and the cursor stays at
-- its text. A block has no one end: its cursor stays at its start, and the next goes before it.
local function finish_put(finish)
  if kind_of_put(finish) == "block" then
    return
  end
  go_behind(finish[1], finish[2])
  return finish
end

-- Put text at a place of Normal mode, which can be behind the last character for this moment.
-- A mark there moves to the end of the text.
local function put_at(row, col, put)
  local cursor = vim.api.nvim_win_get_cursor(0)
  local mark = vim.api.nvim_buf_set_extmark(0, namespace, row, col, {})
  local option = { scope = "local", win = 0 }
  local virtualedit = vim.api.nvim_get_option_value("virtualedit", option)
  vim.api.nvim_set_option_value("virtualedit", "onemore", option)
  vim.api.nvim_win_set_cursor(0, { row + 1, col })
  local ok, err = pcall(put)
  vim.api.nvim_set_option_value("virtualedit", virtualedit, option)
  -- Back to a place that Normal mode allows.
  vim.api.nvim_win_set_cursor(0, ok and vim.api.nvim_win_get_cursor(0) or cursor)
  local finish = vim.api.nvim_buf_get_extmark_by_id(0, namespace, mark, {})
  vim.api.nvim_buf_del_extmark(0, namespace, mark)
  if not ok then
    error(err, 0)
  end
  return finish
end

-- Put a register at a place of Normal mode, and go to where its text ends.
---@return integer[]? finish
local function put_register(row, col, put)
  local tick = vim.api.nvim_buf_get_changedtick(0)
  local finish = put_at(row, col, put)
  if vim.api.nvim_buf_get_changedtick(0) == tick then
    -- An empty register, for example.
    return
  end
  return finish_put(finish)
end

-- For the expression register, a command alone would ask for the expression again.
local function command_prefix()
  local count = vim.v.count > 0 and vim.v.count or ""
  return register_prefix() .. (vim.v.register == "=" and "\r" or "") .. count
end

-- The paste that is under way, or that `.` repeats. `put` takes the place and returns the end.
local operation

-- As an error of Neovim itself, in one line. It ends a macro.
local function report(err)
  local text = tostring(err)
  vim.api.nvim_echo({ { text:match("E%d+:.*") or text } }, true, { err = true })
end

local operatorfunc = "v:lua.require'config.keymaps.vscode.paste'.operate"

-- The cursor and its buffer when the operator begins. In a closed fold, the operator itself
-- takes it to the start of that.
local before
local watches_operators = false

local function watch_operators()
  if watches_operators then
    return
  end
  watches_operators = true
  vim.api.nvim_create_autocmd("ModeChanged", {
    pattern = "*:no*",
    callback = function()
      watches_operators = vim.go.operatorfunc == operatorfunc
      before = watches_operators
          and { buf = vim.api.nvim_get_current_buf(), cursor = vim.api.nvim_win_get_cursor(0) }
        or nil
      return not watches_operators
    end,
  })
end

-- The cursor before the operator has moved it within a closed fold, or the one of now.
local function cursor_of_operator()
  local last = before
  before = nil
  local fold = vim.fn.foldclosed(".")
  if
    fold > 0
    and last
    and last.buf == vim.api.nvim_get_current_buf()
    and vim.fn.foldclosed(last.cursor[1]) == fold
  then
    return last.cursor
  end
  return vim.api.nvim_win_get_cursor(0)
end

-- Before Neovim 0.13, `.` repeats the last command within the operator, and not the operator.
-- So run that once more, doing nothing.
local repeats_operator = vim.fn.has("nvim-0.13") == 1
local is_empty_run = false

---@param command string
local function make_repeatable(command)
  if repeats_operator then
    return
  end
  local cursor = vim.api.nvim_win_get_cursor(0)
  local first, last = vim.api.nvim_buf_get_mark(0, "["), vim.api.nvim_buf_get_mark(0, "]")
  is_empty_run = true
  pcall(vim.cmd, "normal! " .. command)
  is_empty_run = false
  vim.api.nvim_win_set_cursor(0, cursor)
  pcall(vim.api.nvim_buf_set_mark, 0, "[", first[1], first[2], {})
  pcall(vim.api.nvim_buf_set_mark, 0, "]", last[1], last[2], {})
end

--- For 'operatorfunc'.
function M.operate()
  if is_empty_run then
    return
  end
  local command = command_prefix() .. "g@l"
  local cursor = cursor_of_operator()
  local place = operation.place
  operation.place = nil
  -- Without a place, this is `.`, and not the function below.
  local ok, result = pcall(operation.put, unpack(place or { next_place(cursor) }))
  make_repeatable(command)
  if place then
    operation.ok, operation.result = ok, result
  elseif not ok then
    report(result)
  end
end

-- Run a paste as an operator. Then `.` runs all of it once more, with its register and count,
-- and so behind the text of the first. A plain `P` would go into that.
---@param put fun(row: integer, col: integer): integer[]?
local function run_repeatable(put)
  local is_typing = vim.api.nvim_get_mode().mode:match("^ni") ~= nil
  -- The place of now: the operator begins at one that Normal mode allows.
  operation = { put = put, place = { next_place() } }
  vim.go.operatorfunc = operatorfunc
  watch_operators()
  vim.cmd("normal! " .. command_prefix() .. "g@l")
  local finish = operation.result
  if operation.ok == false then
    -- Within `normal!`, it would become a trace.
    report(finish)
  elseif is_typing and finish then
    -- After Ctrl-O while typing, which goes on behind the text.
    vim.api.nvim_win_set_cursor(0, { finish[1] + 1, finish[2] })
  end
end

--- Paste a register from Normal mode, at the place where `P` does, with a count.
function M.put()
  run_repeatable(function(row, col)
    local keys = command_prefix() .. "P"
    return put_register(row, col, function()
      vim.cmd("normal! " .. keys)
    end)
  end)
end

-- The end of a selection, before text is put over it. The mark there is then the end of the
-- text, except for whole lines. Text over a block goes to its first corner.
local over

-- The first corner of a block, which can be to the left of both ends.
local function corner(start, finish)
  local left = math.min(
    vim.fn.virtcol({ start.line, start.col }),
    vim.fn.virtcol({
      finish.line,
      finish.col,
    })
  )
  local is_short = left >= vim.fn.virtcol({ start.line, "$" })
  local col = is_short and vim.fn.col({ start.line, "$" })
    or vim.fn.virtcol2col(0, start.line, left)
  return { line = start.line, col = math.max(col, 1) }
end

local function start_over(mode, start, finish)
  local at = mode:match("[\22\19]") and corner(start, finish) or finish
  local col = math.min(at.col - 1, #vim.fn.getline(at.line))
  over = {
    is_block = mode:match("[\22\19]") ~= nil,
    is_line_mode = mode:match("[VS]") ~= nil,
    mark = vim.api.nvim_buf_set_extmark(0, namespace, at.line - 1, col, {}),
  }
end

-- The end of text that was put, by its marks. They are the same after a line break at its end
-- as after one character behind that: only the register tells it.
---@param register string
---@return integer row, integer col
local function end_of_text(register)
  local first, last = vim.api.nvim_buf_get_mark(0, "["), vim.api.nvim_buf_get_mark(0, "]")
  local line = vim.api.nvim_buf_get_lines(0, last[1] - 1, last[1], false)[1] or ""
  if last[2] == 0 and last[1] > first[1] and line ~= "" then
    -- The value of an expression, and not its text.
    local lines = vim.fn.getreg(register, 0, true)
    if lines[#lines] == "" then
      return last[1] - 1, 0
    end
  end
  return last[1] - 1, math.min(last[2] + #vim.fn.matchstr(line:sub(last[2] + 1), "^."), #line)
end

--- After a put over a selection.
---@param register string the one that was put
---@param regtype? string its type, where it is known
function M.end_over(register, regtype)
  local at = vim.api.nvim_buf_get_extmark_by_id(0, namespace, over.mark, {})
  vim.api.nvim_buf_del_extmark(0, namespace, over.mark)
  if not at[1] then
    return
  end
  if over.is_block and kind_of_put(at) == "text" then
    -- Where the block has cut a tab or a wide character, there are blanks, and the mark is
    -- behind those.
    at = { end_of_text(register) }
  end
  if vim.api.nvim_get_mode().mode ~= "n" then
    -- While typing, which goes on behind the text.
    if not over.is_line_mode and kind_of_put(at) ~= "block" then
      vim.api.nvim_win_set_cursor(0, { at[1] + 1, at[2] })
    end
    return
  end
  if not over.is_line_mode then
    finish_put(at)
    return
  end
  -- In the place of whole lines, text and lines leave the same marks: the register tells it.
  local kind = (regtype or vim.fn.getregtype(register)):sub(1, 1)
  local last = vim.api.nvim_buf_get_mark(0, "]")
  if kind == "v" then
    go_behind(end_of_text(register))
  elseif kind == "V" and last[1] < vim.api.nvim_buf_line_count(0) then
    -- At the end of the file, there is no line below, and the cursor stays above.
    go_behind(last[1], 0)
  end
end

--- The mapping for a put over a selection, with the keys that do it.
function M.put_over(keys)
  return function()
    start_over(vim.fn.mode(), selection.bounds())
    local register = vim.v.register
    if register == '"' and vim.o.clipboard:find("unnamedplus", 1, true) then
      register = "+"
    end
    return ("%s<Cmd>lua require('config.keymaps.vscode.paste').end_over('%s')<CR>"):format(
      keys,
      register
    )
  end
end

-- Through Yanky, whose history and cycling stay in use. It calls `put` once more for each step
-- of a cycle, after it has undone the paste before.
---@param yanky table
---@param place? integer[] nil over a selection
local function put_through(yanky, place)
  local finish
  yanky.put("P", not place, function(state, put)
    if place then
      finish = put_register(place[1], place[2], function()
        put(state)
      end)
      return
    end
    vim.cmd("normal! \27")
    local from, to = vim.fn.getpos("'<"), vim.fn.getpos("'>")
    start_over(
      vim.fn.visualmode(),
      { line = from[2], col = from[3] },
      { line = to[2], col = to[3] }
    )
    put(state)
    -- Yanky can take another one than the command says, as for a clipboard that only copies.
    M.end_over(state.register, state.put_regtype)
  end)
  return finish
end

--- The same for `p` and `P`.
function M.put_with_history()
  -- Loads Yanky when no file has done that yet.
  local ok, yanky = pcall(require, "yanky")
  local is_over = vim.fn.mode():match("[vV\22]") ~= nil
  if is_over and ok then
    put_through(yanky)
  elseif is_over then
    -- Without it, Vim's own.
    vim.cmd("normal! " .. register_prefix() .. vim.v.count1 .. "P")
  elseif ok then
    run_repeatable(function(row, col)
      return put_through(yanky, { row, col })
    end)
  else
    M.put()
  end
end

-- The whole lines that were copied or cut last. A paste of the terminal is only text: when it
-- is theirs, it goes above the line of the cursor, as these lines do with `p`. VS Code tells
-- it in the same way.
local copied_lines

local function watch_copying()
  vim.api.nvim_create_autocmd("TextYankPost", {
    group = vim.api.nvim_create_augroup("dot_vscode_copied_lines", { clear = true }),
    callback = function()
      local event = vim.v.event
      if event.regname:match('^["+*]?$') then
        copied_lines = event.regtype == "V" and event.regcontents or nil
      end
    end,
  })
end

-- In Normal mode or while typing, and not in a terminal, which is not modifiable, nor in the
-- input line of a prompt.
local function can_put_above()
  return vim.fn.mode():match("^[niR]") and vim.bo.modifiable and vim.bo.buftype ~= "prompt"
end

-- Put whole lines above the line of the cursor, which stays at its text.
---@param lines string[]
local function put_above(lines)
  local is_typing = vim.fn.mode():match("^[iR]") ~= nil
  local cursor = vim.api.nvim_win_get_cursor(0)
  local row, col = cursor[1] - 1, cursor[2]
  if not is_typing then
    row, col = next_place()
    -- Each paste is an undo step.
    vim.bo.undolevels = vim.bo.undolevels
  end
  local fold = vim.fn.foldclosed(row + 1)
  local above = fold > 0 and fold - 1 or row
  local count = #lines
  -- The event of copying has a line break for each NUL.
  lines = vim.tbl_map(function(line)
    return (line:gsub("\n", "\0"))
  end, lines)
  vim.api.nvim_buf_set_lines(0, above, above, false, lines)
  vim.api.nvim_buf_set_mark(0, "[", above + 1, 0, {})
  vim.api.nvim_buf_set_mark(0, "]", above + count, 0, {})
  if is_typing then
    vim.api.nvim_win_set_cursor(0, { row + count + 1, col })
    -- What is typed now is an undo step of its own. A key for that would end the `.` of a
    -- terminal's paste, which Neovim repeats with what was typed.
    vim.bo.undolevels = vim.bo.undolevels
  else
    go_behind(row + count, col)
  end
end

--- Paste the clipboard while typing, in the way of the terminal.
function M.put_while_typing()
  local register = vim.fn.getreginfo(vim.o.clipboard:find("unnamedplus", 1, true) and "+" or '"')
  local lines = register.regcontents or {}
  if register.regtype == "V" then
    lines[#lines + 1] = ""
  end
  vim.paste(lines, -1)
end

-- The pieces of a paste that are the beginning of the copied lines so far. Long text comes in
-- pieces, and a slow connection can divide any.
local waiting

-- Take a piece while the paste can still be the copied lines, and put those when it is complete.
---@param paste fun(lines: string[], phase: integer): boolean for a paste that is another text
---@return boolean? result nil for a piece that is not taken
local function take_copied(lines, phase, paste)
  if phase < 2 then
    waiting = nil
    if copied_lines and can_put_above() then
      local text = table.concat(copied_lines, "\n") .. "\n"
      waiting = { lines = copied_lines, text = text, size = 0 }
    end
  end
  local mine = waiting
  if not mine then
    return
  end
  local piece = table.concat(lines, "\n")
  local is_last = phase == -1 or phase == 3
  local size = mine.size + #piece
  local is_mine = mine.text:sub(mine.size + 1, size) == piece
  if is_last then
    -- Another buffer can have come between two pieces.
    is_mine = is_mine and size == #mine.text and can_put_above()
  end
  if is_mine then
    mine.size = size
    mine[#mine + 1] = lines
    if is_last then
      waiting = nil
      put_above(mine.lines)
    end
    return true
  end
  -- Another text, or another place: give back what has waited, in its order.
  waiting = nil
  for index, taken in ipairs(mine) do
    if not paste(taken, index == 1 and 1 or 2) then
      return false
    end
  end
  return paste(lines, phase)
end

function M.setup()
  watch_copying()
  -- WezTerm intercepts Ctrl-V and sends bracketed paste, which nvim's default
  -- handler inserts AFTER the cursor. Override to insert BEFORE.
  local orig_paste = vim.paste
  -- A large paste comes in pieces: `phase` is 1 for the first, then 2, and 3 for the last,
  -- or -1 when there is only one. This is where the next piece goes, while one of Normal
  -- mode is under way.
  local next_piece
  local function paste(lines, phase)
    if phase < 2 then
      next_piece = nil
      if vim.api.nvim_get_mode().mode:match("^[nvVsS\22\19]$") then
        -- Each paste is an undo step. No key ends the one before when only pastes come.
        vim.bo.undolevels = vim.bo.undolevels
      end
    end
    if phase == -1 and vim.fn.mode() == "n" then
      local row, col = next_place()
      local finish = put_at(row, col, function()
        vim.api.nvim_put(lines, "c", false, true)
      end)
      remember(finish[1], finish[2])
      return true
    end
    -- Not in a terminal, where this mode is "nt": text for it goes to its program.
    if phase == 1 and vim.api.nvim_get_mode().mode == "n" then
      local row, col = next_place()
      next_piece = { buf = vim.api.nvim_get_current_buf(), row = row, col = col }
      next_piece.start = { row + 1, col }
    end
    if phase < 2 and vim.fn.mode():match("[vVsS\22\19]") then
      -- Neovim's own way copies what it replaces, does not come back to Insert mode, and puts
      -- the text for whole lines into the line below them.
      local is_typing = selection.is_typing()
      local is_lines_mode = not is_typing and vim.fn.mode():match("[VS]") ~= nil
      local visual = vim.fn.mode():match("[sS\19]") and "\7" or ""
      -- `c` leaves an empty line of the whole ones.
      vim.cmd("silent normal! " .. visual .. (is_lines_mode and '"_c' or '"_d'))
      local start = vim.api.nvim_buf_get_mark(0, "[")
      if is_lines_mode then
        -- The indent, which `c` has kept until now.
        start[2] = 0
      end
      if start[1] > vim.api.nvim_buf_line_count(0) then
        -- Whole lines at the end of the file are gone, and there is no line to paste into.
        pcall(vim.cmd.undojoin)
        vim.api.nvim_buf_set_lines(0, -1, -1, false, { "" })
        -- The mark can be several lines too far.
        start = { vim.api.nvim_buf_line_count(0), 0 }
      end
      next_piece = { buf = vim.api.nvim_get_current_buf(), row = start[1] - 1, col = start[2] }
      next_piece.start, next_piece.joined = start, true
      next_piece.is_typing, next_piece.is_lines = is_typing, is_lines_mode
    end
    if not next_piece then
      return orig_paste(lines, phase)
    end

    local at = next_piece
    if vim.api.nvim_get_current_buf() ~= at.buf then
      return false
    end
    if #lines > 0 then
      if at.joined then
        -- One paste is one undo step.
        pcall(vim.cmd.undojoin)
      end
      at.joined = true
      vim.api.nvim_buf_set_text(at.buf, at.row, at.col, at.row, at.col, lines)
      at.col = #lines[#lines] + (#lines == 1 and at.col or 0)
      at.row = at.row + #lines - 1
      vim.api.nvim_win_set_cursor(0, { at.row + 1, at.col })
      -- As after any other paste, for `[v`].
      vim.api.nvim_buf_set_mark(at.buf, "[", at.start[1], at.start[2], {})
      vim.api.nvim_buf_set_mark(at.buf, "]", at.row + 1, math.max(at.col - 1, 0), {})
    end
    if at.is_typing and (phase == -1 or phase == 3) then
      local is_at_end = at.col >= #vim.api.nvim_get_current_line()
      -- What is typed now is an undo step of its own.
      local keys = "<C-\\><C-n>" .. (is_at_end and "A" or "i") .. "<C-g>u"
      vim.api.nvim_feedkeys(vim.keycode(keys), "ni", false)
    elseif phase == -1 or phase == 3 then
      local lines_end = at.is_lines and at.col == 0 and at.row > at.start[1] - 1
      if lines_end and at.row + 1 < vim.api.nvim_buf_line_count(at.buf) then
        -- The text has its own last line break, and the empty line is one too many.
        pcall(vim.cmd.undojoin)
        vim.api.nvim_buf_set_lines(at.buf, at.row, at.row + 1, false, {})
      end
      go_behind(at.row, at.col)
    end
    return true
  end

  ---@diagnostic disable-next-line: duplicate-set-field
  vim.paste = function(lines, phase)
    if phase == -1 and #lines == 2 and lines[2] == "" and vim.bo.buftype == "prompt" then
      -- Its line break would begin a second line in a picker or a prompt.
      lines = { lines[1] }
    end
    local result = take_copied(lines, phase, paste)
    if result == nil then
      return paste(lines, phase)
    end
    return result
  end
end

return M
