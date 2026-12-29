-- Keymaps are automatically loaded on the VeryLazy event
-- Default keymaps that are always set: https://github.com/LazyVim/LazyVim/blob/main/lua/lazyvim/config/keymaps.lua

-- VSCode-style editing mappings are editor-owned, so every profile with this
-- config gets them. LazyVim.try reports a broken domain as an error instead of
-- silently dropping it, while the mappings below (and Termnav's refresh) still
-- load.
LazyVim.try(function()
  require("config.keymaps.vscode")
end, { msg = "Failed loading VSCode-style keymaps" })

local map = vim.keymap.set

-- Exit insert/terminal mode
map("i", "kj", "<Esc>", { desc = "Exit insert mode" })
map("t", "kj", [[<C-\><C-n>]], { desc = "Exit terminal mode" })

-- `Q` repeats the last macro, also for each selected line, as before Neovim 0.13, which
-- adds cursors with it by default. Its `<C-LeftMouse>` still does.
local last_macro =
  [[reg_recorded() == "" ? "<Esc>" : mode() ==# "V" ? ":normal! @" .. reg_recorded() .. "<CR>" : "@" .. reg_recorded()]]
map({ "n", "x" }, "Q", last_macro, { expr = true, silent = true, desc = "Repeat last macro" })

-- Yank history. In tmux this key arrives as it is, through extended keys. Do not map a
-- sequence that begins with Esc for it: every Esc would then wait for the next key.
local function open_yank_history()
  -- LazyVim.pick.picker can be nil (no picker resolved yet / minimal session);
  -- guard so <C-S-v> falls through to the YankyRingHistory command instead of
  -- erroring on a nil index.
  local picker = LazyVim.pick.picker and LazyVim.pick.picker.name
  if picker == "telescope" then
    require("telescope").extensions.yank_history.yank_history({})
  elseif picker == "snacks" then
    Snacks.picker.yanky() ---@diagnostic disable-line: undefined-field
  else
    vim.cmd([[YankyRingHistory]])
  end
end
map({ "n", "x", "i" }, "<C-S-v>", open_yank_history, { desc = "Open Yank History" })
map("s", "<C-S-v>", function()
  -- As from Visual mode, so that a choice replaces the selection.
  vim.cmd("normal! \7")
  open_yank_history()
end, { desc = "Open Yank History" })

-- Join lines without cursor jump. As keys, so that a `J` that fails says why and ends a macro, as Neovim's own does.
map("n", "J", function()
  local cursor = vim.api.nvim_win_get_cursor(0)
  return ("J<Cmd>call cursor(%d, %d)<CR>"):format(cursor[1], cursor[2] + 1)
end, { expr = true, desc = "Join lines (keep cursor)" })

-- Termnav installed its mappings during the earlier autocmd phase. LazyVim's
-- VeryLazy defaults load this file later, so refresh only the mappings here;
-- navigation policy and all outer-scope routing remain in Termnav.
require("config.termnav").refresh_mappings()
