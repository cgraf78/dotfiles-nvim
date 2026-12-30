local M = {}

local function stopinsert_if_needed()
  if vim.fn.mode():match("[iR]") then
    vim.cmd("stopinsert")
  end
end

local function clear_selection_if_needed()
  if vim.fn.mode():match("[vVsS]") then
    -- `<Esc>` would go back to Insert mode when the selection began there.
    vim.api.nvim_feedkeys(vim.keycode("<C-\\><C-n>"), "x", false)
  end
end

local function prepare_symbol_action()
  stopinsert_if_needed()
  clear_selection_if_needed()
end

-- These aliases should feel like VSCode keys without downgrading the richer
-- LazyVim extras already enabled in this config. Prefer the configured rename
-- and picker UX when those plugins are present, then fall back to core LSP so
-- the shortcuts still work in minimal/headless setups.
local function try_inc_rename()
  local ok, inc_rename = pcall(require, "inc_rename")
  if not ok then
    return false
  end

  local command = (inc_rename.config and inc_rename.config.cmd_name) or "IncRename"
  -- inc-rename is intentionally command-line driven: prefill the command so
  -- the new name is editable and previewed before any workspace edit applies.
  vim.api.nvim_feedkeys(":" .. command .. " " .. vim.fn.expand("<cword>"), "n", false)
  return true
end

local function try_telescope_lsp(name, opts)
  local ok, telescope = pcall(require, "telescope.builtin")
  local picker = ok and telescope[name]
  if type(picker) ~= "function" then
    return false
  end

  picker(opts)
  return true
end

function M.rename_symbol()
  prepare_symbol_action()
  if try_inc_rename() then
    return
  end
  vim.lsp.buf.rename()
end

-- The one way to a definition: `gd`, F12 and Ctrl-click all end here.
function M.follow_definition()
  local ok, navigation = pcall(require, "nvim_workspace.navigation")
  if ok and navigation.finds_in_file then
    navigation.follow()
    return
  end
  -- An update can bring this config before the plugin. Until then, these keys do what they
  -- did before.
  if #vim.lsp.get_clients({ bufnr = 0, method = "textDocument/definition" }) == 0 then
    pcall(vim.cmd, "normal! gd")
    pcall(vim.cmd, "normal! zv")
  elseif not try_telescope_lsp("lsp_definitions", { reuse_win = true }) then
    vim.lsp.buf.definition()
  end
end

function M.go_to_definition()
  -- Also `ni`: Normal mode for one command, after Ctrl-O.
  if not vim.fn.mode(1):match("^n?[iR]") then
    clear_selection_if_needed()
    M.follow_definition()
    return
  end

  -- Neovim leaves Insert mode only after this mapping, and goes one character back then.
  -- That is right behind a word, and wrong in front of one.
  local window, cursor = vim.api.nvim_get_current_win(), vim.api.nvim_win_get_cursor(0)
  local on_word = vim.fn.match(vim.api.nvim_get_current_line(), "\\%" .. cursor[2] + 1 .. "c\\k")
    >= 0
  vim.cmd("stopinsert")
  vim.schedule(function()
    if vim.api.nvim_get_current_win() ~= window then
      return
    end
    if on_word then
      vim.api.nvim_win_set_cursor(window, cursor)
    end
    M.follow_definition()
  end)
end

--- `on_list` for several definitions: the picker that the other lists of symbols have.
function M.pick_definition(list)
  local ok, pickers = pcall(require, "telescope.pickers")
  if not ok then
    vim.fn.setqflist({}, " ", { title = list.title, items = list.items })
    vim.cmd("botright copen")
    return
  end
  local config = require("telescope.config").values
  pickers
    .new({}, {
      prompt_title = "LSP Definitions",
      finder = require("telescope.finders").new_table({
        results = list.items,
        entry_maker = require("telescope.make_entry").gen_from_quickfix({}),
      }),
      previewer = config.qflist_previewer({}),
      sorter = config.generic_sorter({}),
      push_cursor_on_edit = true,
      push_tagstack_on_edit = true,
    })
    :find()
end

function M.find_references()
  prepare_symbol_action()
  if try_telescope_lsp("lsp_references") then
    return
  end
  vim.lsp.buf.references()
end

function M.code_action()
  stopinsert_if_needed()
  vim.lsp.buf.code_action()
end

return M
