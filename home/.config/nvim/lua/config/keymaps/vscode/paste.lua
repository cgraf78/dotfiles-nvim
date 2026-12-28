local selection = require("config.keymaps.vscode.selection")

local M = {}

local namespace = vim.api.nvim_create_namespace("dot_vscode_paste")

-- Where the last paste from Normal mode has ended. Its cursor cannot be behind the last
-- character of a line, nor behind the text that `P` has put, so the next paste would go into
-- the text of this one. It goes to this place instead, unless anything has happened since.
local ended
local watch

local function is_unmoved()
  local cursor = vim.api.nvim_win_get_cursor(0)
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

-- Where a paste from Normal mode goes, counted from 0.
local function next_place()
  local last = ended and is_unmoved() and ended or nil
  ended = nil
  if last then
    return last.row, last.col
  end
  local cursor = vim.api.nvim_win_get_cursor(0)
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

-- The end of what was put, for the next paste. Below whole lines, that is a line start.
local function remember_put(finish)
  local kind = kind_of_put(finish)
  if kind == "lines" then
    -- By the mark: a closed fold gets them above its first line, not at the cursor's.
    remember(vim.api.nvim_buf_get_mark(0, "]")[1], 0)
  elseif kind == "text" then
    remember(finish[1], finish[2])
  end
  return kind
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

-- Put a register at a place of Normal mode, and remember where its text ends.
local function put_register(row, col, put)
  local tick = vim.api.nvim_buf_get_changedtick(0)
  local finish = put_at(row, col, put)
  if vim.api.nvim_buf_get_changedtick(0) == tick then
    -- An empty register, for example.
    return
  end
  if remember_put(finish) == "text" and vim.api.nvim_get_mode().mode:match("^ni") then
    -- After Ctrl-O while typing, which goes on behind the text.
    vim.api.nvim_win_set_cursor(0, { finish[1] + 1, finish[2] })
  end
end

--- Paste a register from Normal mode, as `P` does, with a count and for `.`.
function M.put()
  local count = vim.v.count > 0 and vim.v.count or ""
  -- For the expression register, `P` alone would ask for the expression again.
  local keys = register_prefix() .. (vim.v.register == "=" and "\r" or "") .. count .. "P"
  local row, col = next_place()
  local ok, err = pcall(put_register, row, col, function()
    vim.cmd("normal! " .. keys)
  end)
  if not ok then
    -- As an error of Neovim itself, in one line. It ends a macro.
    local text = tostring(err)
    vim.api.nvim_echo({ { text:match("E%d+:.*") or text } }, true, { err = true })
  end
end

-- The end of a selection, before text is put over it. The mark there is then the end of the
-- text, except for whole lines.
local over

local function start_over(mode, start, finish)
  local line = vim.fn.getline(finish.line)
  over = {
    is_line_mode = mode:match("[VS]") ~= nil,
    is_block = mode:match("[\22\19]") ~= nil,
    start = start,
    mark = vim.api.nvim_buf_set_extmark(
      0,
      namespace,
      finish.line - 1,
      math.min(finish.col - 1, #line),
      {}
    ),
  }
end

--- After a put over a selection. While typing, the cursor itself is at the end.
---@param register string the one that was put
---@param regtype? string its type, where it is known
function M.end_over(register, regtype)
  local at = vim.api.nvim_buf_get_extmark_by_id(0, namespace, over.mark, {})
  vim.api.nvim_buf_del_extmark(0, namespace, over.mark)
  if vim.api.nvim_get_mode().mode ~= "n" or over.is_block or not at[1] then
    return
  end
  if not over.is_line_mode then
    remember_put(at)
    return
  end
  -- In the place of whole lines, text and lines leave the same marks: the register tells it.
  if not regtype and register == '"' and vim.o.clipboard:find("unnamedplus", 1, true) then
    register = "+"
  end
  local kind = (regtype or vim.fn.getregtype(register)):sub(1, 1)
  local last = vim.api.nvim_buf_get_mark(0, "]")
  if kind == "v" then
    local line = vim.api.nvim_buf_get_lines(0, last[1] - 1, last[1], false)[1] or ""
    remember(last[1] - 1, math.min(last[2] + #vim.fn.matchstr(line:sub(last[2] + 1), "^."), #line))
  elseif kind == "V" and last[1] < vim.api.nvim_buf_line_count(0) then
    remember(last[1], 0)
  end
end

--- The mapping for a put over a selection, with the keys that do it.
function M.put_over(keys)
  return function()
    start_over(vim.fn.mode(), selection.bounds())
    return ("%s<Cmd>lua require('config.keymaps.vscode.paste').end_over('%s')<CR>"):format(
      keys,
      vim.v.register
    )
  end
end

--- The same for `p` and `P`, through Yanky, whose history and cycling stay in use. It calls
--- `put` once more for each step of a cycle, after it has undone the paste before.
function M.put_with_history()
  -- Loads Yanky when no file has done that yet.
  local ok, yanky = pcall(require, "yanky")
  local is_over = vim.fn.mode():match("[vV\22]") ~= nil
  if not ok then
    if not is_over then
      M.put()
      return
    end
    -- Without it, Vim's own.
    vim.cmd("normal! " .. register_prefix() .. vim.v.count1 .. "P")
    return
  end
  local register = vim.v.register
  local row, col
  if not is_over then
    row, col = next_place()
  end
  yanky.put("P", is_over, function(state, put)
    if is_over then
      vim.cmd("normal! \27")
      local start, finish = vim.fn.getpos("'<"), vim.fn.getpos("'>")
      start_over(
        vim.fn.visualmode(),
        { line = start[2], col = start[3] },
        { line = finish[2], col = finish[3] }
      )
      put(state)
      M.end_over(register, state.put_regtype)
    else
      put_register(row, col, function()
        put(state)
      end)
    end
  end)
end

--- Paste the clipboard while typing, in the way of the terminal.
function M.put_while_typing()
  local register = vim.o.clipboard:find("unnamedplus", 1, true) and "+" or '"'
  local lines = vim.fn.getreg(register, 1, true)
  if vim.fn.getregtype(register) == "V" then
    lines[#lines + 1] = ""
  end
  vim.paste(lines, -1)
end

function M.setup()
  -- WezTerm intercepts Ctrl-V and sends bracketed paste, which nvim's default
  -- handler inserts AFTER the cursor. Override to insert BEFORE.
  local orig_paste = vim.paste
  -- A large paste comes in pieces: `phase` is 1 for the first, then 2, and 3 for the last,
  -- or -1 when there is only one. This is where the next piece goes, while one of Normal
  -- mode is under way.
  local next_piece
  ---@diagnostic disable-next-line: duplicate-set-field
  vim.paste = function(lines, phase)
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
      next_piece.is_typing, next_piece.is_over = is_typing, not is_typing
      next_piece.is_lines = is_lines_mode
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
        -- The text has its own last line break, and the empty line is one too many. The next
        -- paste goes below.
        pcall(vim.cmd.undojoin)
        vim.api.nvim_buf_set_lines(at.buf, at.row, at.row + 1, false, {})
        local line = vim.api.nvim_buf_get_lines(at.buf, at.row - 1, at.row, false)[1]
        vim.api.nvim_win_set_cursor(0, { at.row, #line })
      elseif at.is_over and at.col > 0 then
        -- On the last character.
        local line = vim.api.nvim_get_current_line()
        vim.api.nvim_win_set_cursor(0, { at.row + 1, at.col - 1 + vim.str_utf_start(line, at.col) })
      end
      remember(at.row, at.col)
    end
    return true
  end
end

return M
