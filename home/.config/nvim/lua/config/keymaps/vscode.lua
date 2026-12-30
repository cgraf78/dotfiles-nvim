-- VSCode-style keymaps: replaces vim's modal selection model with shift-arrow
-- selection, modifier navigation, and CUA clipboard shortcuts (Ctrl-C/X/V).
-- Each block covers normal, visual, and insert modes so the bindings work
-- regardless of what mode you happen to be in.

local selection = require("config.keymaps.vscode.selection")
local find = require("config.keymaps.vscode.find")
local replace = require("config.keymaps.vscode.replace")
local functions = require("config.keymaps.vscode.functions")
local lsp = require("config.keymaps.vscode.lsp")
local lines = require("config.keymaps.vscode.lines")
local moving = require("config.keymaps.vscode.moving")
local paste = require("config.keymaps.vscode.paste")

local map = vim.keymap.set
local selection_modes = selection.modes
local select = selection.select
local map_selection_command = selection.map_command
local from_normal = selection.from_normal
local typing = selection.typing

find.setup()
paste.setup()
selection.setup()

local function is_active_context(win, buf)
  return vim.api.nvim_win_is_valid(win)
    and vim.api.nvim_get_current_win() == win
    and vim.api.nvim_buf_is_valid(buf)
    and vim.api.nvim_win_get_buf(win) == buf
end

-- Undo/redo
map({ "n", "i", "x", "s" }, "<C-z>", "<cmd>undo<cr>", { desc = "Undo" })
map({ "n", "i", "x", "s" }, "<C-y>", "<cmd>redo<cr>", { desc = "Redo" })

-- Write the buffer. A mapping would show the reason of a failure only as the cut-off trace
-- of a Lua error, so say it.
local function write(path)
  -- A typed path can have `~`, a variable or the backslashes of the completion. This
  -- character is only a part of a name.
  path = path
    and path:gsub("(\\*)`", function(slashes)
      return slashes .. (#slashes % 2 == 0 and "\\`" or "`")
    end)
  local ok, err =
    pcall(vim.cmd, { cmd = "write", args = path and { path } or nil, mods = { silent = true } })
  if not ok then
    err = tostring(err)
    vim.notify(err:match("E%d+:.*") or err, vim.log.levels.ERROR, { title = "Not saved" })
  end
end

local save_as = vim.api.nvim_create_namespace("dotfiles_save_as")

-- Saving does not leave Insert mode: coming back would have to guess the cursor from the
-- one that Normal mode allows, and a prompt would open in Normal mode.
local function save_buffer()
  if vim.api.nvim_buf_get_name(0) ~= "" then
    write()
    return
  end

  local win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_get_current_buf()
  local resume = ({ i = "startinsert", R = "startreplace" })[vim.fn.mode()]
  -- A mark, because formatting can move the text.
  local cursor = vim.api.nvim_win_get_cursor(win)
  local mark = vim.api.nvim_buf_set_extmark(buf, save_as, cursor[1] - 1, cursor[2], {})
  vim.ui.input({ prompt = "Save as: ", completion = "file" }, function(path)
    -- Input callbacks can run after a buffer switch, a split, or a close.
    -- Never write or resume Insert mode in whichever editor is active then.
    if not is_active_context(win, buf) then
      if vim.api.nvim_buf_is_valid(buf) then
        vim.api.nvim_buf_del_extmark(buf, save_as, mark)
      end
      return
    end
    if path and path ~= "" then
      -- This also names the buffer. Naming it once more would make the next save ask
      -- whether to overwrite the file.
      write(vim.fn.isabsolutepath(path) == 1 and path or vim.fs.joinpath(vim.fn.expand("~"), path))
    end
    if resume then
      -- The prompt has ended the mode.
      local row, col = unpack(vim.api.nvim_buf_get_extmark_by_id(buf, save_as, mark, {}))
      local line = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
      if not line then
        -- Formatting has removed the last line, and the mark is behind the text.
        row = vim.api.nvim_buf_line_count(buf) - 1
        line = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
        col = #line
      end
      vim.api.nvim_win_set_cursor(win, { row + 1, col })
      vim.cmd(resume .. (col >= #line and "!" or ""))
    end
    vim.api.nvim_buf_del_extmark(buf, save_as, mark)
  end)
end

-- Save
map("n", "<C-n>", function()
  local current_is_pristine = vim.api.nvim_buf_get_name(0) == ""
    and vim.bo.buftype == ""
    and vim.bo.buflisted
    and not vim.bo.modified
    and vim.api.nvim_buf_line_count(0) == 1
    and vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] == ""

  if current_is_pristine then
    return
  end

  local buffer = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_set_current_buf(buffer)
end, { desc = "New buffer" })
map({ "n", "x", "s" }, "<C-s>", save_buffer, { desc = "Save" })
map("i", "<C-s>", function()
  if vim.api.nvim_buf_get_name(0) ~= "" then
    -- End the undo step, as leaving Insert mode did. "i" puts the keys before those that
    -- wait already: after an Esc, the `u` would undo what was typed.
    vim.api.nvim_feedkeys(vim.keycode("<C-g>u"), "ni", false)
  end
  save_buffer()
end, { desc = "Save" })

-- Select all
map("n", "<C-a>", select("ggVG"), { desc = "Select all" })
map("x", "<C-a>", select("gg0oG$"), { desc = "Select all" })
map("s", "<C-a>", "<Esc>" .. select("ggVG"), { desc = "Select all" })
-- Whole lines, as in Normal mode: a character more or less at the end would be lost.
map("i", "<C-a>", "<C-Home><C-\\><C-o>V<Cmd>silent! normal! G<CR><C-g>", { desc = "Select all" })

-- Shift-arrow selection (character-wise)
map("n", "<S-Left>", from_normal("<Left>"), { desc = "Select left" })
map("n", "<S-Right>", from_normal("<Right>"), { desc = "Select right" })
map("n", "<S-Up>", from_normal("<Up>"), { desc = "Select up" })
map("n", "<S-Down>", from_normal("<Down>"), { desc = "Select down" })
map(selection_modes, "<S-Left>", selection.extend_keys("<Left>"), { desc = "Extend left" })
map(selection_modes, "<S-Right>", selection.extend_keys("<Right>"), { desc = "Extend right" })
map(selection_modes, "<S-Up>", selection.extend_keys("<Up>"), { desc = "Extend up" })
map(selection_modes, "<S-Down>", selection.extend_keys("<Down>"), { desc = "Extend down" })
map("i", "<S-Left>", typing("<Left>"), { desc = "Select left" })
map("i", "<S-Right>", typing("<Right>"), { desc = "Select right" })
map("i", "<S-Up>", typing("<Up>"), { desc = "Select up" })
map("i", "<S-Down>", typing("<Down>"), { desc = "Select down" })

-- Ctrl-arrow word navigation
map("n", "<C-Left>", "b", { desc = "Word left" })
map("n", "<C-Right>", "w", { desc = "Word right" })
map("i", "<C-Left>", "<C-o>b", { desc = "Word left" })
map("i", "<C-Right>", "<C-o>w", { desc = "Word right" })

-- Wrapped lines and words while typing. In Normal mode, LazyVim's Up and Down go by row.
map("i", "<Up>", moving.row("<Up>", "gk", -1), { expr = true, desc = "Row up" })
map("i", "<Down>", moving.row("<Down>", "gj", 1), { expr = true, desc = "Row down" })
map("n", "<Home>", moving.home, { expr = true, desc = "First text, then line start" })
map("i", "<Home>", moving.home_while_typing, { expr = true, desc = "First text, then line start" })
-- With Shift, as Ctrl-W alone begins a window command in the prompt of a picker.
map("i", "<C-BS>", "<C-g>u<C-S-w>", { desc = "Delete word left" })
map("i", "<C-Del>", moving.delete_word_right, { expr = true, desc = "Delete word right" })

-- Ctrl-Home goes to the first character, not only to its line. Both end a selection made with
-- Shift or the mouse; after `v` and `V` they extend it.
map("n", "<C-Home>", "<C-Home>0", { desc = "File start" })
map("s", "<C-Home>", "<Esc><Cmd>normal! gg0<CR>", { desc = "Clear selection, file start" })
map("s", "<C-End>", "<Esc><C-End>", { desc = "Clear selection, file end" })

-- Delete and Ctrl-Delete take nothing to the clipboard, as while typing.
map("n", "<Del>", moving.delete, { expr = true, desc = "Delete character" })
map("n", "<C-Del>", moving.delete_word_right_in_normal, { expr = true, desc = "Delete word right" })

-- Ctrl-Shift-arrow selection (word-wise)
map("n", "<C-S-Left>", from_normal("b"), { desc = "Select word left" })
map("n", "<C-S-Right>", from_normal("e"), { desc = "Select word right" })
map_selection_command("<C-S-Left>", "b", { desc = "Extend word left" })
map_selection_command("<C-S-Right>", "e", { desc = "Extend word right" })
map("i", "<C-S-Left>", typing("b"), { desc = "Select word left" })
map("i", "<C-S-Right>", typing("e"), { desc = "Select word right" })

-- Shift-Home/End selection
map("n", "<S-Home>", from_normal("<Home>"), { desc = "Select to line start" })
map("n", "<S-End>", from_normal("<End>"), { desc = "Select to line end" })
map(selection_modes, "<S-Home>", "<Home>", { desc = "Extend to line start" })
map(selection_modes, "<S-End>", "<End>", { desc = "Extend to line end" })
map("i", "<S-Home>", typing("<Home>"), { desc = "Select to line start" })
map("i", "<S-End>", typing("<End>"), { desc = "Select to line end" })

-- Ctrl-Shift-Home/End selection. No letters, as `gg`: they would replace a selection.
for key, to in pairs({
  ["<C-S-Home>"] = { "<C-Home><Home>", "start" },
  ["<C-S-End>"] = { "<C-End>", "end" },
}) do
  map("n", key, from_normal(to[1]), { desc = "Select to file " .. to[2] })
  map(selection_modes, key, selection.extend_keys(to[1]), { desc = "Extend to file " .. to[2] })
  map("i", key, typing(to[1]), { desc = "Select to file " .. to[2] })
end

-- Shift-PageUp/Down selection
map("n", "<S-PageUp>", from_normal("<PageUp>"), { desc = "Select page up" })
map("n", "<S-PageDown>", from_normal("<PageDown>"), { desc = "Select page down" })
map(selection_modes, "<S-PageUp>", "<PageUp>", { desc = "Extend page up" })
map(selection_modes, "<S-PageDown>", "<PageDown>", { desc = "Extend page down" })
map("i", "<S-PageUp>", typing("<PageUp>"), { desc = "Select page up" })
map("i", "<S-PageDown>", typing("<PageDown>"), { desc = "Select page down" })

-- Unmodified arrows in visual mode: clear selection and move.
-- Vim's default keeps the selection alive, which is confusing for VSCode muscle memory.
map("x", "<Left>", "<Esc><Left>", { desc = "Clear selection, move left" })
map("x", "<Right>", "<Esc><Right>", { desc = "Clear selection, move right" })
map("x", "<Up>", "<Esc><Up>", { desc = "Clear selection, move up" })
map("x", "<Down>", "<Esc><Down>", { desc = "Clear selection, move down" })
-- A Shift or mouse selection ends at the side that the key points to.
map("s", "<Left>", selection.leave("start"), { expr = true, desc = "To the selection's start" })
map("s", "<Right>", selection.leave("finish"), { expr = true, desc = "To the selection's end" })
map("s", "<Up>", selection.leave("start", "<Up>"), { expr = true, desc = "Up from the selection" })
map(
  "s",
  "<Down>",
  selection.leave("finish", "<Down>"),
  { expr = true, desc = "Down from the selection" }
)
map(selection_modes, "<Home>", function()
  return "<Esc>" .. moving.home()
end, { expr = true, desc = "Clear selection, move to first text, then line start" })
map(selection_modes, "<End>", "<Esc><End>", { desc = "Clear selection, move to line end" })
map(selection_modes, "<PageUp>", "<Esc><PageUp>", { desc = "Clear selection, page up" })
map(selection_modes, "<PageDown>", "<Esc><PageDown>", { desc = "Clear selection, page down" })
map(selection_modes, "<C-Left>", "<Esc>b", { desc = "Clear selection, word left" })
map(selection_modes, "<C-Right>", "<Esc>w", { desc = "Clear selection, word right" })
map(
  selection_modes,
  "<C-Up>",
  functions.previous("<Esc>"),
  { expr = true, desc = "Clear selection, previous function" }
)
map(
  selection_modes,
  "<C-Down>",
  functions.next("<Esc>"),
  { expr = true, desc = "Clear selection, next function" }
)

-- Run an Ex command on the selected lines, and select them again. A selection of whole
-- lines ends at the start of the next line, which has nothing selected: leave that out.
local function on_selected_lines(command)
  return function()
    local start, finish = selection.bounds()
    local mode = vim.fn.mode()
    local select_mode = mode:match("[sS]") and "<C-g>" or ""
    local trim, extend = "", ""
    -- Not typed, so that a count does not go to it.
    local up = "<Cmd>normal! k$<CR>"
    if mode:match("[vs]") and finish.line > start.line and finish.col == 1 then
      -- Afterwards the line break is selected again, except at the end of the file, and
      -- before a closed fold, which would be selected as a whole.
      extend = "<Cmd>if line('.') < line('$') && foldclosed(line('.') + 1) < 0"
        .. " <Bar> exe 'normal! j0' <Bar> endif<CR>"
      if vim.fn.line(".") == finish.line then
        trim = up
      else
        trim, extend = "o" .. up .. "o", "o" .. extend .. "o"
      end
    end
    -- Silently: there is nothing above the first line, and an error would leave the
    -- selection, and Insert mode if it began there.
    return select_mode .. trim .. ":<C-u>silent! '<,'>" .. command .. extend .. select_mode
  end
end

-- Move / duplicate lines (Alt-Up/Down, Alt-Shift-Up/Down). Alt-J/K, which LazyVim has for
-- moving, do the same.
for key, step in pairs({ ["<M-Up>"] = -1, ["<M-k>"] = -1, ["<M-Down>"] = 1, ["<M-j>"] = 1 }) do
  local desc = step > 0 and "down" or "up"
  local move = ("<Cmd>lua require('config.keymaps.vscode.lines').move(%d)<CR>"):format(step)
  map("n", key, move, { desc = "Move line " .. desc })
  -- While typing, as an undo step of its own.
  map("i", key, "<C-g>u" .. move .. "<C-g>u", { desc = "Move line " .. desc })
  map(selection_modes, key, function()
    local count = vim.v.count1
    local to = step > 0 and "'>+" .. count or "'<-" .. count + 1
    return on_selected_lines("m " .. to .. "<cr>gv=gv")()
  end, { expr = true, desc = "Move selection " .. desc })
end
map("n", "<M-S-Up>", ":t .-1<cr>", { desc = "Duplicate line up" })
map("n", "<M-S-Down>", ":t .<cr>", { desc = "Duplicate line down" })

-- The same while typing, as undo steps of their own.
for key, line in pairs({
  ["<M-S-Up>"] = { "copy .-1", "Duplicate line up" },
  ["<M-S-Down>"] = { "copy .", "Duplicate line down" },
}) do
  local copy = "<Cmd>lua require('config.keymaps.vscode.lines').copy_while_typing('"
    .. line[1]
    .. "')<CR>"
  map("i", key, "<C-g>u" .. copy .. "<C-g>u", { desc = line[2] })
end
map(
  selection_modes,
  "<M-S-Up>",
  on_selected_lines("t '<-1<cr>gv"),
  { expr = true, desc = "Duplicate selection up" }
)
map(
  selection_modes,
  "<M-S-Down>",
  on_selected_lines("t '><cr>gv"),
  { expr = true, desc = "Duplicate selection down" }
)

-- Without a selection, Ctrl-C and Ctrl-X take the whole line, which paste then puts above the
-- line of the cursor. After a count or the name of a register, Neovim itself takes Ctrl-C as
-- the end of that, and while it is busy, as an interrupt.
map("n", "<C-c>", lines.copy, { expr = true, desc = "Copy line" })
map("n", "<C-x>", lines.cut, { expr = true, desc = "Cut line" })
map("i", "<C-c>", lines.key_while_typing("<C-c>", "yank"), { expr = true, desc = "Copy line" })
map("i", "<C-x>", lines.key_while_typing("<C-x>", "delete"), { expr = true, desc = "Cut line" })

-- Copy/cut/paste of a selection.
-- C-c uses `ygv<Esc>` instead of plain `y` to keep cursor position after copy.
map_selection_command("<C-c>", "ygv<Esc>", { desc = "Copy selection" })
map_selection_command("<C-x>", "d", { desc = "Cut selection" })
-- Deleting takes nothing to the clipboard, as in VS Code, also after `v` and `V`.
for _, key in ipairs({ "<Del>", "<BS>", "<C-Del>" }) do
  map("x", key, selection.delete, { expr = true, desc = "Delete selection" })
  map("s", key, selection.command('"_d'), { desc = "Delete selection" })
end
-- `P` pastes before cursor (VSCode inserts at cursor, not after it).
map("n", "<C-v>", paste.put, { desc = "Paste at cursor" })
map("x", "<C-v>", paste.put_over("P"), { expr = true, desc = "Paste at cursor" })
map("s", "<C-v>", paste.put_over(selection.command("P")), { expr = true, desc = "Paste at cursor" })
-- The same through Yanky, for its history.
map({ "n", "x" }, "p", paste.put_with_history, { desc = "Paste at cursor" })
map({ "n", "x" }, "P", paste.put_with_history, { desc = "Paste at cursor" })
-- While typing, Ctrl-Q still inserts the next key as it is.
map(
  "i",
  "<C-v>",
  "<Cmd>lua require('config.keymaps.vscode.paste').put_while_typing()<CR>",
  { desc = "Paste at cursor" }
)
-- Preserve Vim's visual-block entry point now that Ctrl-V is clipboard paste.
map("n", "<C-q>", "<C-v>", { desc = "Visual block" })
-- The mouse menu of a Shift selection.
map("s", "<RightMouse>", selection.open_menu, { expr = true, desc = "Menu of the selection" })

-- Jump by function with Ctrl-Up/Down
map("n", "<C-Up>", functions.previous(), { expr = true, desc = "Previous function" })
map("n", "<C-Down>", functions.next(), { expr = true, desc = "Next function" })
map(
  "n",
  "<C-S-Up>",
  functions.previous("v", select("")),
  { expr = true, desc = "Select to previous function" }
)
map(
  "n",
  "<C-S-Down>",
  functions.next("v", select("")),
  { expr = true, desc = "Select to next function" }
)
map("x", "<C-S-Up>", functions.previous(), { expr = true, desc = "Extend to previous function" })
map(
  "s",
  "<C-S-Up>",
  functions.previous(selection.command("")),
  { expr = true, desc = "Extend to previous function" }
)
map("x", "<C-S-Down>", functions.next(), { expr = true, desc = "Extend to next function" })
map(
  "s",
  "<C-S-Down>",
  functions.next(selection.command("")),
  { expr = true, desc = "Extend to next function" }
)

-- LSP aliases
map({ "n", "i", "x", "s" }, "<F2>", lsp.rename_symbol, { desc = "Rename symbol" })
map({ "n", "i", "x", "s" }, "<F12>", lsp.go_to_definition, { desc = "Go to definition" })
-- tmux and xterm-style terminfo report Shift-F12 as F24, Shift-F3 as F15, and Shift-F8 as F20.
for _, key in ipairs({ "<S-F12>", "<F24>" }) do
  map({ "n", "i", "x", "s" }, key, lsp.find_references, { desc = "Find references" })
end
map({ "n", "i", "x", "s" }, "<C-.>", lsp.code_action, { desc = "Code action" })

-- Indent/dedent selection with Tab/Shift-Tab (reselects after)
for key, command in pairs({ ["<Tab>"] = ">", ["<S-Tab>"] = "<" }) do
  local desc = key == "<Tab>" and "Indent selection" or "Dedent selection"
  map("x", key, command .. "gv", { desc = desc })
  map("s", key, selection.indent(command), { desc = desc })
end
-- While typing, Neovim would insert a tab for it, except in a snippet.
map("i", "<S-Tab>", function()
  return vim.snippet.active({ direction = -1 }) and "<Cmd>lua vim.snippet.jump(-1)<CR>"
    -- Ctrl-D alone would also delete a 0 or ^ before it.
    or "<C-g>u<C-d>"
end, { expr = true, desc = "Dedent line" })

-- Find
map("n", "<C-f>", find.start_find, { expr = true, desc = "Find" })
map(selection_modes, "<C-f>", find.find_selection, { expr = true, desc = "Find selection" })
map("i", "<C-f>", find.start_insert_find, { expr = true, desc = "Find" })
map("c", "<CR>", find.accept_find, { expr = true, desc = "Accept find" })

-- Replace. Ctrl-H stays reserved for left-pane navigation, and Ctrl-Shift-H
-- stays free for the host OS/window manager. Over a Shift or mouse selection, Space is text
-- that replaces it, and a mapping that begins with Space would make it wait: only after `v`.
map("n", "<leader>sr", replace.in_current_file, { desc = "Replace in file" })
map("x", "<leader>sr", replace.selection_in_current_file, { desc = "Replace selection in file" })
map("n", "<leader>sR", replace.in_workspace, { desc = "Replace in files" })
map("x", "<leader>sR", replace.selection_in_workspace, { desc = "Replace selection in files" })

-- Find next/prev. Keep both the repository's Ctrl-G vocabulary and VS Code's
-- F3 aliases so focus changes do not change what Ctrl-G means.
map({ "n", "x", "s" }, "<C-g>", find.select_next_search, { desc = "Find next" })
map({ "n", "x", "s" }, "<C-S-g>", find.select_previous_search, { desc = "Find prev" })
map("i", "<C-g>", find.select_next_search_from_insert, { nowait = true, desc = "Find next" })
map("i", "<C-S-g>", find.select_previous_search_from_insert, { nowait = true, desc = "Find prev" })
map({ "n", "x", "s" }, "<F3>", find.select_next_search, { desc = "Find next" })
for _, key in ipairs({ "<S-F3>", "<F15>" }) do
  map({ "n", "x", "s" }, key, find.select_previous_search, { desc = "Find prev" })
end
map("i", "<F3>", find.select_next_search_from_insert, { nowait = true, desc = "Find next" })
for _, key in ipairs({ "<S-F3>", "<F15>" }) do
  map("i", key, find.select_previous_search_from_insert, { nowait = true, desc = "Find prev" })
end

local function show_diagnostic(_, bufnr)
  vim.diagnostic.open_float({ bufnr = bufnr, scope = "cursor", focus = false })
end

-- Neovim 0.12 replaced `float` by `on_jump`, and 0.14 drops it.
local has_on_jump = vim.fn.has("nvim-0.12") == 1

local function jump_diagnostic(count)
  local show = has_on_jump and { on_jump = show_diagnostic } or { float = true }
  vim.diagnostic.jump(vim.tbl_extend("error", { count = count }, show))
end

-- Problems and diagnostic navigation reuse the existing Trouble and native
-- diagnostic surfaces rather than adding another editor integration.
for key, count in pairs({ ["<F8>"] = 1, ["<S-F8>"] = -1, ["<F20>"] = -1 }) do
  map({ "n", "i", "x", "s" }, key, function()
    if vim.fn.mode():match("[vVsS\22\19]") then
      -- Neovim goes back to Insert mode afterwards when the selection began there.
      vim.cmd("normal! \27")
    end
    jump_diagnostic(count)
  end, { desc = count == 1 and "Next diagnostic" or "Previous diagnostic" })
end
map("n", "<C-S-m>", "<cmd>Trouble diagnostics toggle<cr>", { desc = "Problems" })
-- The key of a panel, while typing and with a selection: Normal mode first.
map(
  { "i", "x", "s" },
  "<C-S-m>",
  "<C-\\><C-n><cmd>Trouble diagnostics toggle<cr>",
  { desc = "Problems" }
)

-- Toggle comment (Ctrl-/). Legacy terminal protocols encode the physical chord
-- as Ctrl-_, while CSI-u-capable terminals preserve Ctrl-/ distinctly.
-- The cursor stays at its text. Both ways end in the mapping of `gc`, for which
-- ts-comments.nvim has the syntax of each file type.
local toggle_comment = "<Cmd>lua require('config.keymaps.vscode.lines').toggle_comment()<CR>"
for _, key in ipairs({ "<C-/>", "<C-_>" }) do
  map("n", key, toggle_comment, { desc = "Toggle comment" })
  map_selection_command(key, "gc", { remap = true, desc = "Toggle comment" })
  map("i", key, "<C-g>u" .. toggle_comment .. "<C-g>u", { desc = "Toggle comment" })
end
map("n", "gcc", toggle_comment, { desc = "Toggle comment line" })

-- C-` mirrors VSCode's terminal toggle. C-/ is now used for commenting.
-- Separate count values so Snacks treats these as distinct terminal instances.
for key, panel in pairs({ ["<C-`>"] = { 91, "right" }, ["<M-`>"] = { 92, "bottom" } }) do
  local desc = ("Toggle terminal (%s)"):format(panel[2])
  local toggle = ("<Plug>(dot-terminal-%s)"):format(panel[2])
  map({ "n", "t" }, toggle, function()
    Snacks.terminal(nil, { count = panel[1], win = { position = panel[2] } })
  end, { desc = desc })
  map({ "n", "t" }, key, toggle, { remap = true, desc = desc })
  map({ "i", "x", "s" }, key, "<C-\\><C-n>" .. toggle, { remap = true, desc = desc })
end
