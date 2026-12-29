local M = {}

-- Keep Select mode explicit so printable keys can replace selections while
-- command-style shortcuts still work on selected text.
M.modes = { "x", "s" }

function M.select(rhs)
  return rhs .. "<C-g>"
end

-- Move the end of a selection, by a key such as "<Down>". Where the cursor cannot go further in
-- its line, the line break is next, and from the last line the rest of it. With a count, and
-- for whole lines and blocks, it is the plain key.
function M.extend(key)
  local line, col = vim.fn.line("."), vim.fn.col(".")
  if vim.v.count > 0 or not vim.fn.mode():match("^[vs]$") then
    key = (vim.v.count > 0 and vim.v.count or "") .. key
  elseif key == "<Left>" and col == 1 and line > 1 then
    key = "<Up><End>"
  elseif key == "<Right>" and col == vim.fn.col("$") and line < vim.fn.line("$") then
    key = "<Down><Home>"
  elseif key == "<Up>" and line == 1 then
    key = "<Home>"
  elseif key == "<Down>" and line == vim.fn.line("$") then
    key = "<End>"
  end
  vim.cmd("silent! normal! " .. vim.keycode(key))
end

-- End a selection of nothing. The next letter would replace the character at the cursor, or be
-- a command.
function M.drop_empty()
  local anchor, cursor = vim.fn.getpos("v"), vim.fn.getpos(".")
  if vim.fn.mode():match("[vs]") and anchor[2] == cursor[2] and anchor[3] == cursor[3] then
    vim.cmd("normal! \27")
    -- That goes one to the left, away from the end of the line where one types.
    vim.api.nvim_win_set_cursor(0, { cursor[2], cursor[3] - 1 })
  end
end

local function extend(key)
  return "<Cmd>lua require('config.keymaps.vscode.selection').extend('"
    .. key:gsub("<", "<lt>")
    .. "')<CR>"
end

M.extend_keys = extend

local drop_empty = "<Cmd>lua require('config.keymaps.vscode.selection').drop_empty()<CR>"

-- A selection that begins in Normal mode. A motion that fails, as at the start of the file,
-- would drop the keys after it, so it is no key itself.
function M.from_normal(key)
  return "v" .. extend(key) .. "<C-g>" .. drop_empty
end

-- A selection that begins while typing. `<C-\><C-o>` leaves the cursor where it is, and
-- Neovim itself goes back to Insert mode when the selection ends, also after a mapping
-- that does more.
function M.typing(key)
  return "<C-\\><C-o>" .. M.from_normal(key)
end

-- Whether Neovim goes back to Insert mode when the selection ends. It shows that only in
-- Normal mode, so end the selection for a moment.
function M.is_typing()
  local select_again = "normal! gv" .. (vim.fn.mode():match("[sS\19]") and "\7" or "")
  vim.cmd("normal! \27")
  local is_typing = vim.api.nvim_get_mode().mode == "niI"
  vim.cmd(select_again)
  return is_typing
end

-- Typing over a selection that began while typing is a deletion and an insertion for
-- Neovim. One undo takes both back.
local function join_undo_of_replacing()
  local group = vim.api.nvim_create_augroup("dot_vscode_selection", { clear = true })
  local typed = vim.api.nvim_create_namespace("dot_vscode_selection")
  local before
  vim.api.nvim_create_autocmd("ModeChanged", {
    group = group,
    pattern = "*:[sS\19]",
    callback = function()
      before = vim.b.changedtick
    end,
  })
  -- Deleting and cutting go through Visual mode, and stay a step of their own.
  vim.api.nvim_create_autocmd("ModeChanged", {
    group = group,
    pattern = "[sS\19]:niI",
    callback = function()
      if vim.b.changedtick ~= before then
        -- Reading the key again, now for Insert mode, ends the undo step: join after that.
        vim.on_key(function()
          vim.on_key(nil, typed)
          pcall(vim.cmd.undojoin)
        end, typed)
      end
    end,
  })
end

-- What a letter replaces in Select mode would go to the clipboard, over what was copied.
-- `<C-r>_` tells Select mode to drop it, but only until the next command, so say it each
-- time that Select mode begins. The key does nothing if the mode has gone by then.
local function keep_clipboard()
  local drop = "<Plug>(dot-drop-replaced-text)"
  vim.keymap.set("s", drop, "<C-r>_")
  vim.keymap.set({ "n", "x", "i", "o", "c", "t" }, drop, "<Nop>")
  drop = vim.keycode(drop)
  vim.api.nvim_create_autocmd("ModeChanged", {
    group = vim.api.nvim_create_augroup("dot_vscode_clipboard", { clear = true }),
    pattern = "*:[sS\19]",
    callback = function()
      vim.api.nvim_feedkeys(drop, "mi", false)
    end,
  })
end

function M.setup()
  join_undo_of_replacing()
  keep_clipboard()
end

-- Printable keys are intentionally left to Select mode so typing replaces the
-- selection. Command-style mappings need a one-command escape through Visual
-- mode; otherwise rhs text like `d`, `P`, or `gc` is inserted literally.
function M.command(rhs)
  return "<C-o>" .. rhs
end

-- Keep Visual and Select mode command bindings paired so future selection
-- shortcuts do not accidentally regress VSCode-style replacement typing.
function M.map_command(lhs, rhs, opts)
  vim.keymap.set("x", lhs, rhs, opts)
  vim.keymap.set("s", lhs, M.command(rhs), opts)
end

--- Delete a selection of Visual mode. A register that is named gets the text, as in Vim, but
--- not the clipboard: it is the default one, and looks the same here when it is named.
function M.delete()
  return vim.v.register:match('^["+*]$') and '"_d' or "d"
end

function M.text()
  local mode = vim.fn.mode()
  local start_pos = vim.fn.getpos("v")
  local end_pos = vim.fn.getpos(".")
  local start_line = start_pos[2]
  local start_col = start_pos[3]
  local end_line = end_pos[2]
  local end_col = end_pos[3]

  if start_line > end_line or (start_line == end_line and start_col > end_col) then
    start_line, end_line = end_line, start_line
    start_col, end_col = end_col, start_col
  end

  if mode == "V" then
    local lines = vim.api.nvim_buf_get_lines(0, start_line - 1, end_line, false)
    return table.concat(lines, "\n")
  end

  local last_col = end_col
  if vim.o.selection == "exclusive" then
    last_col = math.max(start_col, last_col - 1)
  end

  local lines =
    vim.api.nvim_buf_get_text(0, start_line - 1, start_col - 1, end_line - 1, last_col, {})
  return table.concat(lines, "\n")
end

-- Select-mode search movement starts from whichever side of the current
-- selection points toward the next match. Normal `n`/`N` would otherwise keep
-- rediscovering the selected match, which makes find-next appear to stop.
function M.bounds()
  local anchor = vim.fn.getpos("v")
  local cursor = vim.fn.getpos(".")
  local start = { line = anchor[2], col = anchor[3] }
  local finish = { line = cursor[2], col = cursor[3] }

  if start.line > finish.line or (start.line == finish.line and start.col > finish.col) then
    start, finish = finish, start
  end
  return start, finish
end

--- Indent the lines of a selection, for Select mode, and keep the same text selected. `gv`
--- alone selects the columns of before, and so other letters, which the next key would
--- replace. An end at the line start stays there.
---@param command ">"|"<"
function M.shift(command)
  if not vim.bo.modifiable then
    return
  end
  local ends = {}
  for index, mark in ipairs({ "v", "." }) do
    local at = vim.fn.getpos(mark)
    ends[index] = { line = at[2], col = at[3], length = #vim.fn.getline(at[2]) }
  end
  -- At once, not as keys: those could get into the text when Insert mode goes on.
  vim.cmd("normal! \7" .. command .. "gv")
  for _, at in ipairs(ends) do
    vim.cmd("normal! o")
    local col = at.col + #vim.fn.getline(at.line) - at.length
    vim.fn.cursor(at.line, at.col == 1 and 1 or math.max(col, 1))
  end
  vim.cmd("normal! \7")
end

--- The mapping for it. As text, because the completion plugin, which has Tab as well, runs a
--- function only after the keys that wait already.
---@param command ">"|"<"
function M.indent(command)
  return ("<Cmd>lua require('config.keymaps.vscode.selection').shift('%s')<CR>"):format(
    command == "<" and "<lt>" or command
  )
end

--- The mapping of the mouse menu. In Select mode, a command of the menu would replace the text.
--- When it closes without a choice, Select mode goes on.
function M.open_menu()
  -- The menu waits for its keys itself, so this runs only after it has closed.
  vim.schedule(function()
    if vim.fn.mode():match("[vV\22]") then
      vim.cmd("normal! \7")
    end
  end)
  return "<C-g><RightMouse>"
end

-- End a selection at one of its sides, as moving without Shift does in VS Code. Left and
-- Right only do that. Other keys go on from there, as they do without a selection.
---@param side "start"|"finish"
---@param key? string such as "<Up>"
function M.leave(side, key)
  return function()
    local start, finish = M.bounds()
    if vim.fn.mode() == "S" then
      start.col, finish.col = 1, vim.fn.col({ finish.line, "$" })
    end
    local at = side == "start" and start or finish
    -- After the end, so that `gv` finds what was selected.
    local go = ("<Esc><Cmd>call cursor(%d, %d)<CR>"):format(at.line, at.col)
    if key then
      -- With the mapping of the key, and before keys that wait already.
      go = go .. ("<Cmd>call feedkeys(\"\\%s\", 'mi')<CR>"):format(key:gsub("<", "<lt>"))
    end
    return go
  end
end

return M
