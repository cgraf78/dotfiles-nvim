local treesitter = require("config.treesitter")

return {
  {
    "nvim-treesitter/nvim-treesitter",
    -- Before the first query loads, whether or not this plugin ever does:
    -- Neovim's bundled parsers and the command line popup use queries too.
    init = treesitter.setup,
    -- Deliberately replaces LazyVim's step, which does not wait for the
    -- rebuild; see config.treesitter. nvim-test exempts this one override.
    build = treesitter.build,
  },
}
