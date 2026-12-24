-- Finds the hidden lines of a Markdown document without reading all of it.
--
-- With 'conceallevel' at 2 or more, Neovim hides the lines of code fences.
-- After each change, and before it draws, it asks the highlighter about every
-- line on the screen again. For that, the highlighter searches the whole
-- document for embedded languages, and then goes through all syntax trees for
-- each line: a Markdown document has one per paragraph and table cell. In a
-- document of 250 to 400 KB, a typed key took 0.1 seconds and more to show, and
-- fast typing fell behind by up to seconds.
--
-- Only Markdown itself hides lines. So let the highlighter's own function see
-- the tree of the document alone, which Neovim updates in a millisecond. The
-- embedded languages follow in the background while Neovim draws, as in every
-- buffer that hides nothing: until then, a changed line keeps its old colors,
-- for about 0.1 seconds in a document of 250 KB.
--
-- See https://github.com/neovim/neovim/issues/39699. This is for Neovim 0.12.
-- Version 0.13 also hides parts of lines here, for which it needs the embedded
-- languages, and 0.11 keeps its state in another way.

local M = {}

-- Neovim gives up on a background search that takes 'redrawtime', and then
-- never updates the colors again. A slow document of 1 MB takes about half of
-- the default 2 seconds. Allow less when the user allows less time.
local function max_bytes()
  return 1024 * 1024 * math.min(1, vim.o.redrawtime / 2000)
end

-- Whether a language inside of this one hides lines too, as Markdown in a code
-- block of Markdown does.
local function embeds_hiding(highlighter, tree)
  for _, child in pairs(tree:children()) do
    local query = highlighter:get_query(child:lang()):query()
    if (query and query.has_conceal_line) or embeds_hiding(highlighter, child) then
      return true
    end
  end
  return false
end

local function is_supported(highlighter)
  local buf = highlighter.bufnr
  return highlighter._conceal_line
    and vim.api.nvim_buf_get_offset(buf, vim.api.nvim_buf_line_count(buf)) <= max_bytes()
    and not embeds_hiding(highlighter, highlighter.tree)
end

-- A stand-in for the syntax tree of a highlighter that knows the document's own
-- language only. It has the two methods that finding hidden lines uses.
local function own_tree(tree)
  return {
    parse = function()
      -- Without a range, this leaves the embedded languages for later.
      return tree:parse()
    end,
    for_each_tree = function(_, fn)
      for _, tstree in pairs(tree:trees()) do
        fn(tstree, tree)
      end
    end,
  }
end

function M.setup()
  local highlighter = vim.treesitter.highlighter
  local on_conceal_line, on_win = highlighter._on_conceal_line, highlighter._on_win
  local namespace = vim.api.nvim_get_namespaces()["nvim.treesitter.highlighter"]
  if vim.fn.has("nvim-0.12") == 0 or not on_conceal_line or not namespace then
    return
  end

  local function find_hidden_line(event, win, buf, row)
    local self = highlighter.active[buf]
    -- The rest of this happens for every line that is drawn.
    if not self or self._conceal_checked[row] then
      return
    end
    if not is_supported(self) then
      return on_conceal_line(event, win, buf, row)
    end
    local tree = self.tree
    self.tree = own_tree(tree)
    local ok, err = pcall(on_conceal_line, event, win, buf, row)
    self.tree = tree
    if not ok then
      error(err, 0)
    end
  end

  -- During a search in the background, Neovim draws with the syntax trees from
  -- before the change. Drawing marks hidden lines as well, so an old tree of
  -- the document would hide other lines, and for good. Use the new one, also
  -- when the document is no longer supported since the search began.
  local function start_window(event, win, buf, first, last)
    local result = on_win(event, win, buf, first, last)
    local self = highlighter.active[buf]
    if self and self.parsing and self._conceal_line then
      local query = self:get_query(self.tree:lang())
      local _, current = next(self.tree:parse())
      for _, state in ipairs(self._highlight_states) do
        if state.highlighter_query == query then
          state.tstree = current
        end
      end
    end
    return result
  end

  -- This replaces all callbacks of the highlighter, so name the others too.
  vim.api.nvim_set_decoration_provider(namespace, {
    on_start = highlighter._on_start,
    on_win = start_window,
    on_range = highlighter._on_range,
    _on_spell_nav = highlighter._on_spell_nav,
    _on_conceal_line = find_hidden_line,
  })
end

return M
