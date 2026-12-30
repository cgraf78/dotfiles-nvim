local M = {}

local function follow_item()
  local mouse = vim.fn.getmousepos()
  if not vim.fn.mode(1):match("^ni") then
    require("nvim_workspace.navigation").goto_mouse(mouse)
    return
  end
  -- After Ctrl-O. Insert mode would come back, and that ends the wait for a server.
  vim.cmd("stopinsert")
  vim.schedule(function()
    require("nvim_workspace.navigation").goto_mouse(mouse)
  end)
end

function M.setup()
  -- Terminals default Ctrl-click to tag lookup, which bypasses LSP. Route it
  -- through nvim-workspace so local and remote sessions share the same
  -- definition/root policy.
  vim.keymap.set("n", "<C-LeftMouse>", follow_item, { desc = "Follow Item" })
  -- The first click has done it. Without these, Neovim looks for a tag at the others.
  for _, count in ipairs({ 2, 3, 4 }) do
    vim.keymap.set({ "n", "i", "x", "s" }, ("<C-%d-LeftMouse>"):format(count), "<Nop>")
  end
  vim.keymap.set(
    { "i", "x", "s" },
    "<C-LeftMouse>",
    "<C-\\><C-n><C-LeftMouse>",
    { remap = true, desc = "Follow Item" }
  )
  -- In every file, also before its language server is there. LazyVim's own, which comes
  -- with the server, is off in plugins/editor.lua.
  vim.keymap.set("n", "gd", function()
    require("config.keymaps.vscode.lsp").go_to_definition()
  end, { desc = "Goto Definition" })
end

return M
