-- The `global` strategy of rainbow-delimiters, without coloring a file twice.
--
-- Loading the plugin attaches it to the open buffer, and the FileType event
-- that lazy.nvim then repeats attaches it again. The second time counts as a
-- reset: the plugin drops the syntax tree and parses again, which already
-- colors the whole file through the `changedtree` callback, and then its
-- `on_reset` colors the whole file once more. Neovim is blocked for each pass,
-- more than a second for a file of 17,000 lines.

local global = require("rainbow-delimiters.strategy.global")

return {
  on_attach = global.on_attach,
  on_detach = global.on_detach,
  on_reset = function() end,
}
