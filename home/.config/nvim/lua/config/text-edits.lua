-- Applies many text edits to a Markdown buffer without freezing Neovim.
--
-- Formatting on save changes a document through one
-- `vim.lsp.util.apply_text_edits` call with one edit per changed spot. Two
-- costs of Neovim's Markdown highlighting then repeat for every edit:
--
-- - With 'conceallevel' at 2 or more, Neovim asks the highlighter whether the
--   changed line is hidden, and the highlighter first parses the document
--   again.
-- - Every paragraph is a syntax tree of its own, and each edit moves them all.
--
-- Both grow with the document as well, so `:wq` on a 230 KB document with 330
-- unaligned tables took half a minute. Nothing is drawn between the edits, so
-- none of that work is needed: show hidden lines and drop the trees first, and
-- let the next redraw parse the finished text once.
--
-- The first cost is https://github.com/neovim/neovim/issues/39699.

local M = {}

-- Parsing a large document again costs about as much as this many edits.
local min_edits = 5

local namespace = vim.api.nvim_create_namespace("config.text-edits")
local original = nil

local function markdown_parser(buf)
  if not vim.treesitter.highlighter.active[buf] then
    return nil
  end
  local parser = vim.treesitter.get_parser(buf, nil, { error = false })
  return parser and parser:lang() == "markdown" and parser or nil
end

-- Plugins that own 'conceallevel' watch OptionSet and would set it back.
local function set_conceallevel(level)
  vim.cmd("noautocmd setlocal conceallevel=" .. level)
end

-- Show the hidden lines of a window, and return a function that undoes it.
--
-- Neovim places the text anew when an edit comes while those lines show, so
-- the view has to be put back as well. An extmark follows its first line, which
-- edits above can move.
local function show_lines(win, buf)
  local level = vim.wo[win].conceallevel
  if level < 2 then
    return function() end
  end

  local view, remembered
  vim.api.nvim_win_call(win, function()
    view = vim.fn.winsaveview()
    -- The column that `j` and `k` aim for, if it is not the cursor's own.
    remembered = view.curswant ~= vim.fn.virtcol(".") - 1 and view.curswant or nil
    set_conceallevel(0)
  end)
  local top = vim.api.nvim_buf_set_extmark(buf, namespace, view.topline - 1, 0, {
    right_gravity = false,
  })

  return function()
    local row = vim.api.nvim_buf_get_extmark_by_id(buf, namespace, top, {})[1]
    vim.api.nvim_buf_del_extmark(buf, namespace, top)
    if not vim.api.nvim_win_is_valid(win) then
      return
    end
    vim.api.nvim_win_call(win, function()
      set_conceallevel(level)
      if vim.api.nvim_win_get_buf(win) == buf then
        vim.fn.winrestview({ topline = row and row + 1, curswant = remembered })
      end
    end)
  end
end

local function with_lines_shown(buf, apply)
  local restores = {}
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    restores[#restores + 1] = show_lines(win, buf)
  end

  local ok, err = pcall(apply)

  for _, restore in ipairs(restores) do
    restore()
  end
  if not ok then
    error(err, 0)
  end
end

function M.apply(text_edits, bufnr, position_encoding, change_annotations, ...)
  -- Later Neovim versions add options after the annotations.
  local options = { n = select("#", ...), ... }
  local function apply()
    original(
      text_edits,
      bufnr,
      position_encoding,
      change_annotations,
      unpack(options, 1, options.n)
    )
  end

  -- Annotated edits may ask for confirmation, which draws the screen.
  local annotated = change_annotations and next(change_annotations) ~= nil
  local parser = not annotated and #text_edits >= min_edits and markdown_parser(bufnr)
  if not parser then
    return apply()
  end

  -- This runs the callbacks of plugins. A broken one must not stop the edits,
  -- and with trees left over they are only slower.
  pcall(parser.invalidate, parser, true)
  with_lines_shown(bufnr, apply)
end

function M.setup()
  if original then
    return
  end
  original = vim.lsp.util.apply_text_edits
  vim.lsp.util.apply_text_edits = M.apply
end

return M
