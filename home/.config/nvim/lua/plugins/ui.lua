return {
  -- LazyVim records which of its news it has shown in lazyvim.json, which is
  -- tracked here: showing them would change the checkout on every host after an
  -- update. `:lua LazyVim.news.lazyvim()` still opens them.
  { "LazyVim/LazyVim", opts = { news = { lazyvim = false } } },

  -- Overlay configs can set vim.g.disable_bufferline to hide the tab bar.
  {
    "akinsho/bufferline.nvim",
    enabled = not vim.g.disable_bufferline,
    opts = { options = { always_show_bufferline = true } },
  },

  {
    "MeanderingProgrammer/render-markdown.nvim",
    ft = "markdown",
    dependencies = { "nvim-treesitter/nvim-treesitter", "nvim-tree/nvim-web-devicons" },
    opts = {},
  },

  {
    "HiPhish/rainbow-delimiters.nvim",
    event = "BufReadPost",
    init = function()
      vim.g.rainbow_delimiters = { strategy = { [""] = "config.rainbow-strategy" } }
    end,
  },
}
