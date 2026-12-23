-- Update every plugin for the unattended `dot update` and quit with an error
-- status if one stayed behind. Headless `Lazy! update` alone exits with success
-- whatever happened. Run by merge-hooks.d/nvim.sh.
local M = {}

-- Return the names of plugins that could not be updated; raise if that is
-- unknown because the update itself broke off.
local function update()
  local config = require("lazy.core.config")
  local failed = {}
  -- lazy.nvim installs missing plugins while it starts, so one still missing
  -- failed there, and the update below skips it. Look now: the update may add
  -- plugins to the spec that are only installed on the next start.
  for name, plugin in pairs(config.plugins) do
    if not plugin._.installed then
      failed[name] = true
    end
  end
  -- While lazy.nvim streams the output of git, as it does without a UI, it does
  -- not record that git failed. Otherwise it prints the output when git ends.
  config.options.headless.process = false
  -- What `Lazy! update` calls. Through `vim.cmd`, an error message from any other
  -- plugin's callback in the meantime would count as a failed update.
  require("lazy.manage").update({ wait = true })
  for name, plugin in pairs(config.plugins) do
    if require("lazy.core.plugin").has_errors(plugin) then
      failed[name] = true
    end
  end
  return vim.tbl_keys(failed)
end

function M.run()
  local ok, failed = pcall(update)
  if ok and #failed == 0 then
    return
  end
  if ok then
    table.sort(failed)
    failed = table.concat(failed, ", ")
  end
  io.write("\nCould not update plugins: " .. tostring(failed) .. "\n")
  vim.cmd("cquit")
end

return M
