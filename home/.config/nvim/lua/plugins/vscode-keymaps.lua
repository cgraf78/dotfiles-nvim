-- The VSCode-style keymaps in config/keymaps/vscode.lua are set on VeryLazy,
-- over the stub mappings lazy.nvim installs for each plugin spec key. When a
-- plugin later loads, lazy.nvim replaces every one of its spec keys with the
-- real mapping, which silently reverted the VSCode binding on first use.
-- Dropping the conflicting spec keys (lazy.nvim's `{ lhs, false, mode = ... }`
-- form) lets the VSCode bindings win; each plugin's other keys are untouched.
--
-- `optional = true` keeps these fragments from adding a plugin whose LazyVim
-- extra is not enabled. A later spec that re-adds one of these keys would win
-- again; nvim-test's plugin-load check reports that.
return {
  -- Ctrl-A selects all, and Ctrl-X cuts a selection or the line. Dial keeps its g-prefixed
  -- Ctrl-A and Ctrl-X, which raise and lower a number.
  {
    "monaqa/dial.nvim",
    optional = true,
    keys = {
      { "<C-a>", false, mode = { "n", "v" } },
      { "<C-x>", false, mode = { "n", "v" } },
    },
  },

  -- <leader>sr replaces in the current file; workspace replace is <leader>sR.
  {
    "MagicDuck/grug-far.nvim",
    optional = true,
    keys = {
      { "<leader>sr", false, mode = { "n", "x" } },
    },
  },

  -- <leader>sR is workspace replace, so Telescope's resume key is dropped.
  {
    "nvim-telescope/telescope.nvim",
    optional = true,
    keys = {
      { "<leader>sR", false },
    },
  },

  -- p and P paste at the cursor (before it), as VS Code does, or behind the paste
  -- before: config/keymaps/vscode/paste.lua calls Yanky.
  {
    "gbprod/yanky.nvim",
    optional = true,
    keys = {
      { "p", false, mode = { "n", "x" } },
      { "P", false, mode = { "n", "x" } },
    },
  },

  -- Without a popup to scroll, Ctrl-B goes a page up while typing, too. It would insert a
  -- character that one cannot see.
  {
    "folke/noice.nvim",
    optional = true,
    keys = function(_, keys)
      for _, key in ipairs(keys) do
        if key[1]:lower() == "<c-b>" then
          local scroll = key[2]
          key[2] = function()
            local rest = scroll()
            return rest and vim.fn.mode() == "i" and "<PageUp>" or rest
          end
        end
      end
      return keys
    end,
  },

  -- Ctrl-Y is redo in Insert mode, too. blink.cmp maps its keys in each buffer, which
  -- would win. Enter and Tab accept a completion. Ctrl-P opens a picker while no menu is
  -- open: plugins/workspace.lua.
  {
    "saghen/blink.cmp",
    optional = true,
    opts = { keymap = { ["<C-y>"] = false, ["<C-p>"] = false } },
  },
}
