return {
  -- LazyVim's core distribution includes development services even when no
  -- language extras are selected. Keep the editor capability network- and
  -- toolchain-independent; dotfiles-dev re-enables these specs additively.
  {
    "neovim/nvim-lspconfig",
    enabled = false,
    opts = function(_, opts)
      -- Each option as a whole: merged ones would bring back parts of LazyVim's.
      opts.diagnostics =
        vim.tbl_extend("force", opts.diagnostics or {}, require("config.diagnostics").options)
      -- LazyVim maps `gd` in each file with a language server. Here it is the same
      -- everywhere, see config/keymaps/workspace.lua.
      opts.servers = opts.servers or {}
      opts.servers["*"] = opts.servers["*"] or {}
      opts.servers["*"].keys = vim.list_extend(opts.servers["*"].keys or {}, { { "gd", false } })
    end,
  },
  { "mason-org/mason.nvim", enabled = false },
  { "mason-org/mason-lspconfig.nvim", enabled = false },
  { "stevearc/conform.nvim", enabled = false },
  { "mfussenegger/nvim-lint", enabled = false },
  { "folke/lazydev.nvim", enabled = false },

  -- Disable snacks features that conflict with terminal rendering or feel laggy
  -- over SSH (smooth scroll, animations, startup dashboard).
  {
    "folke/snacks.nvim",
    opts = {
      dashboard = { enabled = false },
      scroll = { enabled = false },
      animate = { enabled = false },
    },
  },

  {
    "folke/which-key.nvim",
    -- LazyVim's options stay as they are; Snacks is loaded by now.
    opts = function()
      require("config.which-key").follow_lsp_keys()
    end,
  },

  {
    "mbbill/undotree",
    keys = {
      { "<leader>u", "<cmd>UndotreeToggle<cr>", desc = "Toggle undo tree" },
    },
  },
}
