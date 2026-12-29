local M = {}

-- which-key maps the first key of a command, such as `g`, in each file and reads the rest itself.
-- Neovim runs such a `nowait` mapping at once only while it is ahead of the file's other mappings
-- with the same start, and the newest mapping is ahead. When a language server attaches, which-key
-- sets its mappings again, but Snacks sets `gd` and the like 100 ms later. Neovim then waits after
-- `g` and takes `gc` as complete without waiting for the last key of `gcc`: the line stays as it is.

---Let which-key set its mappings of a file again, as it does when a language server attaches.
---@param buf integer
local function set_again(buf)
  local buffers = package.loaded["which-key.buf"]
  if buffers and vim.api.nvim_buf_is_valid(buf) then
    buffers.clear({ buf = buf })
    if buf == vim.api.nvim_get_current_buf() then
      -- Now, and not when which-key looks for missing mappings, up to 50 ms later.
      buffers.get()
    end
  end
end

---Keep which-key's mappings ahead of those that Snacks sets for language servers.
function M.follow_lsp_keys()
  -- Snacks asks each of its language server mappings whether it wants to be in a file, every time
  -- just before it sets them. This one never does; it only learns that they are about to change.
  Snacks.keymap.set("n", "<Plug>(dot-which-key-order)", "<Nop>", {
    lsp = {},
    enabled = function(buf)
      vim.schedule(function()
        set_again(buf)
      end)
      return false
    end,
  })
end

return M
