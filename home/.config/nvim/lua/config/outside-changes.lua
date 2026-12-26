-- Keeps unsaved text when another program changes its file.
--
-- Neovim asks "[O]K, (L)oad File, ..." then. Version 0.13 watches the files, so the
-- question can come while the user types, and the next letter answers it: an "l" drops
-- the unsaved text. Before, it came when the window got the focus. Keep the text
-- instead, tell the user, and name the file in the statusline until it is loaded with
-- `:e!` or saved. Saving still asks first. Files without unsaved text load as before.

local M = {}

-- By buffer number, the files that differ from unsaved text.
local changed = {}
-- Those that the next notice names.
local pending = {}

-- How long to wait before a check that could not be made is tried again.
local retry_ms = 100

local function name(buf)
  return vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ":t")
end

-- The first two names, and how many more there are.
local function describe(bufs)
  local names = {}
  for index = 1, math.min(#bufs, 2) do
    names[index] = name(bufs[index])
  end
  return table.concat(names, ", ") .. (#bufs > 2 and (" +%d"):format(#bufs - 2) or "")
end

-- A branch switch changes many files at once. The first call names them all.
local function notify(buf)
  pending[#pending + 1] = buf
  vim.defer_fn(function()
    local bufs = vim.tbl_filter(function(item)
      return changed[item] and vim.api.nvim_buf_is_valid(item)
    end, pending)
    pending = {}
    if #bufs > 0 then
      vim.notify(
        describe(bufs) .. " changed on disk.\nUnsaved text is kept. :e! loads the file.",
        vim.log.levels.WARN
      )
    end
  end, 100)
end

local function on_change(args)
  if vim.v.fcs_reason ~= "conflict" then
    -- Without unsaved text, let Neovim do what it always does.
    vim.v.fcs_choice = "ask"
    return
  end
  vim.v.fcs_choice = ""
  if not changed[args.buf] then
    changed[args.buf] = true
    notify(args.buf)
  end
end

local function forget(args)
  changed[args.buf] = nil
end

-- Neovim 0.13 checks a file with `vim.cmd.checktime(BUFFER)` as soon as it changes.
-- While an autocommand runs it does not ask `on_change`, but the user. Which-key waits
-- for keys in one, and format on save for the formatter. So wait until it is over.
-- Files without unsaved text raise no question.
local function check_later()
  local checktime = vim.cmd.checktime
  local waiting = {}
  local function is_asked()
    local ignored = vim.opt.eventignore:get()
    return vim.fn.state("x") == ""
      and not vim.tbl_contains(ignored, "all")
      and not vim.tbl_contains(ignored, "FileChangedShell")
  end
  local function check(buf, ...)
    if type(buf) ~= "number" or not vim.api.nvim_buf_is_valid(buf) or not vim.bo[buf].modified then
      return checktime(buf, ...)
    end
    if is_asked() then
      return checktime(buf, ...)
    end
    if waiting[buf] then
      return
    end
    waiting[buf] = true
    vim.defer_fn(function()
      waiting[buf] = nil
      -- A file that is gone is an error, which its watcher has handled.
      pcall(check, buf)
    end, retry_ms)
  end
  vim.cmd.checktime = check
end

--- What the statusline shows: the files that differ from unsaved text, or "".
function M.status()
  if next(changed) == nil then
    return ""
  end
  local bufs = vim.tbl_filter(vim.api.nvim_buf_is_valid, vim.tbl_keys(changed))
  if #bufs == 0 then
    return ""
  end
  local current = vim.api.nvim_get_current_buf()
  table.sort(bufs, function(a, b)
    if (a == current) ~= (b == current) then
      return a == current
    end
    return a < b
  end)
  -- A `%` in a name would be a command of the statusline.
  return "changed on disk: " .. describe(bufs):gsub("%%", "%%%%")
end

function M.setup()
  local group = vim.api.nvim_create_augroup("config_outside_changes", { clear = true })
  vim.api.nvim_create_autocmd("FileChangedShell", { group = group, callback = on_change })
  -- Loaded again, closed, or another file from now on.
  vim.api.nvim_create_autocmd(
    { "BufReadPost", "BufUnload", "BufFilePost" },
    { group = group, callback = forget }
  )
  vim.api.nvim_create_autocmd("BufWritePost", {
    group = group,
    callback = function(args)
      -- Also comes when the user did not want to save after all, and when the text went
      -- to another file.
      if not vim.bo[args.buf].modified then
        forget(args)
      end
    end,
  })
  if vim.fn.has("nvim-0.13") == 1 then
    check_later()
  end
end

return M
