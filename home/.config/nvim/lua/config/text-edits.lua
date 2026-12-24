-- Applies many text edits to a buffer without freezing Neovim.
--
-- Formatting on save changes a document through one
-- `vim.lsp.util.apply_text_edits` call with one edit per changed spot. Some
-- work of Neovim then repeats for every edit, though nothing is drawn between
-- them.
--
-- In any buffer, Neovim reads the marks of all shown diagnostics again and tries
-- to put back those that the edit removed. 900 edits with 900 lint findings took three
-- seconds. Set the list of marks to put back aside until the edits are done.
-- The marks themselves stay and move with the text.
--
-- In a Markdown buffer, two costs of the highlighting repeat:
--
-- - With 'conceallevel' at 2 or more, Neovim asks the highlighter whether the
--   changed line is hidden, and the highlighter first parses the document
--   again.
-- - Every paragraph is a syntax tree of its own, and each edit moves them all.
--
-- Both grow with the document as well, so `:wq` on a 230 KB document with 330
-- unaligned tables took half a minute. Show hidden lines and drop the trees
-- first, and let the next redraw parse the finished text once.
--
-- The cost of hidden lines is https://github.com/neovim/neovim/issues/39699.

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

-- Find a table that a function refers to by a name, itself or through the
-- functions it calls.
local function find_upvalue(fn, name, depth)
  for i = 1, debug.getinfo(fn, "u").nups do
    local upvalue, value = debug.getupvalue(fn, i)
    if upvalue == name and type(value) == "table" then
      return value
    end
    local found = depth > 1 and type(value) == "function" and find_upvalue(value, name, depth - 1)
    if found then
      return found
    end
  end
  return nil
end

-- Neovim's list of diagnostic marks to put back, by buffer and namespace. It is
-- private, but the built-in functions that hide diagnostics empty it. Without
-- it, edits are only slower.
local function saved_marks()
  -- Neovim 0.13 has the functions themselves in `_handlers`.
  local handlers = rawget(vim.diagnostic, "_handlers") or vim.diagnostic.handlers
  for _, name in ipairs({ "virtual_text", "underline", "virtual_lines" }) do
    local hide = type(handlers[name]) == "table" and handlers[name].hide
    local found = type(hide) == "function" and find_upvalue(hide, "diagnostic_cache_extmarks", 2)
    if found then
      return found
    end
  end
  return nil
end

-- Set the marks to put back in a buffer aside, and return a function that
-- undoes it.
local function set_marks_aside(buf)
  local saved = saved_marks()
  local marks = saved and rawget(saved, buf)
  if not marks then
    return function() end
  end

  saved[buf] = {}
  return function()
    if vim.api.nvim_buf_is_valid(buf) then
      -- Keep what was shown anew in the meantime.
      saved[buf] = vim.tbl_extend("force", marks, rawget(saved, buf) or {})
    end
  end
end

-- Run `apply`, then every function in `restores`, even if `apply` fails.
local function run_and_restore(apply, restores)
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
  if annotated or #text_edits < min_edits then
    return apply()
  end

  local restores = {}
  local parser = markdown_parser(bufnr)
  if parser then
    -- This runs the callbacks of plugins. A broken one must not stop the edits,
    -- and with trees left over they are only slower.
    pcall(parser.invalidate, parser, true)
    for _, win in ipairs(vim.fn.win_findbuf(bufnr)) do
      restores[#restores + 1] = show_lines(win, bufnr)
    end
  end
  -- Last, because an error above would leave them aside.
  restores[#restores + 1] = set_marks_aside(bufnr)
  run_and_restore(apply, restores)
end

function M.setup()
  if original then
    return
  end
  original = vim.lsp.util.apply_text_edits
  vim.lsp.util.apply_text_edits = M.apply
end

return M
