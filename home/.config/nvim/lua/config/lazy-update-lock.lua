local M = {}

local uv = vim.uv or vim.loop
local timeout_ms = 5 * 60 * 1000

-- How long startup waits on the lock; `dot doctor` treats an older lock as stale.
M.timeout_ms = timeout_ms

--- @return string
function M.path()
  return vim.fn.stdpath("data") .. "/lazy/lazy.nvim.update.lock"
end

-- Whether the update that made the lock is gone. A reboot or a kill leaves the lock behind,
-- and it stays until the next update. Its number can belong to another program by now: then
-- wait as if the update were running.
local function is_left_behind(path)
  local owner = io.open(path .. "/owner")
  if not owner then
    return false
  end
  local pid = tonumber(owner:read("*a"):match("pid\t(%d+)\n"))
  owner:close()
  if not pid then
    return false
  end
  local _, _, code = uv.kill(pid, 0)
  return code == "ESRCH"
end

--- Wait for a scheduled Lazy update before allowing this Neovim to load it.
--- @return boolean
function M.await()
  local path = M.path()
  if vim.env.NVIM_LAZY_UPDATE == "1" or not uv.fs_stat(path) then
    return true
  end

  -- The screen is still empty here, and can stay so for minutes.
  if #vim.api.nvim_list_uis() > 0 then
    vim.api.nvim_echo({ { "Neovim starts when the update of its plugins is done ..." } }, false, {})
    vim.cmd.redraw()
  end
  return vim.wait(timeout_ms, function()
    return not uv.fs_stat(path) or is_left_behind(path)
  end, 50)
end

return M
