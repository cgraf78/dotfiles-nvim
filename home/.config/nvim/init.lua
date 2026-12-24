local started = vim.uv.hrtime()
-- bootstrap lazy.nvim, LazyVim and your plugins
if not require("config.lazy-update-lock").await() then
  error("Timed out waiting for the scheduled Lazy plugin update to finish")
end
require("config.speed-log").setup(started)
require("config.lazy")
