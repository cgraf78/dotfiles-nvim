-- Finds the hidden text of a Markdown document without reading all of it.
--
-- For Neovim 0.12:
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
-- See https://github.com/neovim/neovim/issues/39699.
--
-- For Neovim 0.13:
--
-- It wraps lines at the width they have without their hidden parts, so it needs
-- the embedded languages before it draws. `embedded-languages.lua` makes that
-- quick after a change. When the screen moves, Neovim asks about each new line
-- on its own, and each time goes through all syntax trees of the document. A jump
-- in a document of 100 KB took 0.2 seconds. So let it go through the few syntax
-- trees of that line alone.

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

-- The syntax trees between two rows, in the order in which Neovim goes through them.
local function trees_between(language_tree, first, last, found)
  local regions = language_tree._regions
  for i, tree in pairs(language_tree:trees()) do
    -- A large document has thousands of trees, and asking each for its rows takes longer.
    local ranges = regions and regions[i]
    local top, bottom
    if ranges and ranges[1] then
      top, bottom = ranges[1][1], ranges[#ranges][4]
    else
      top, _, bottom = tree:root():range()
    end
    if top <= last and bottom >= first then
      found[#found + 1] = { tree, language_tree }
    end
  end
  for _, child in pairs(language_tree:children()) do
    trees_between(child, first, last, found)
  end
  return found
end

-- A stand-in for the syntax tree of a highlighter that goes through the trees of the
-- rows it last parsed only. It has the two methods that finding hidden text uses.
local function nearby_tree(highlighter)
  local tree, near = highlighter.tree, {}
  local stand_in = {}

  -- `range` is the first row, and the one after the last. Do not parse more than that:
  -- Neovim redraws rows it has drawn without colors when it parses them later itself.
  function stand_in:parse(range)
    -- Meanwhile the highlighter learns about new languages from the real tree.
    highlighter.tree = tree
    tree:parse(range)
    highlighter.tree = stand_in
    near = trees_between(tree, range[1], range[2], {})
  end

  function stand_in:for_each_tree(fn)
    for _, pair in ipairs(near) do
      fn(pair[1], pair[2])
    end
  end

  return stand_in
end

-- Call `fn` while `stand_in` is in the place of the highlighter's syntax tree.
local function with_tree(highlighter, stand_in, fn, ...)
  local tree = highlighter.tree
  highlighter.tree = stand_in
  local ok, err = pcall(fn, ...)
  highlighter.tree = tree
  if not ok then
    error(err, 0)
  end
end

-- This replaces all callbacks of the highlighter, so it names the others too.
local function set_callbacks(namespace, callbacks)
  local highlighter = vim.treesitter.highlighter
  vim.api.nvim_set_decoration_provider(
    namespace,
    vim.tbl_extend("keep", callbacks, {
      on_start = highlighter._on_start,
      on_win = highlighter._on_win,
      on_range = highlighter._on_range,
      _on_spell_nav = highlighter._on_spell_nav,
    })
  )
end

local function setup_0_13(namespace)
  local highlighter = vim.treesitter.highlighter
  local on_conceal = highlighter._on_conceal

  local function find_hidden_text(event, win, buf, row)
    local self = highlighter.active[buf]
    -- The rest of this happens for every line that is drawn.
    local checked = self and self._conceal_checked
    if not self or checked and checked[row] then
      return
    end
    if not checked or self.tree:lang() ~= "markdown" then
      return on_conceal(event, win, buf, row)
    end
    with_tree(self, nearby_tree(self), on_conceal, event, win, buf, row)
  end

  set_callbacks(namespace, { _on_conceal_line = find_hidden_text, _on_conceal = find_hidden_text })
end

local function setup_0_12(namespace)
  local highlighter = vim.treesitter.highlighter
  local on_conceal_line, on_win = highlighter._on_conceal_line, highlighter._on_win

  local function find_hidden_line(event, win, buf, row)
    local self = highlighter.active[buf]
    -- The rest of this happens for every line that is drawn.
    if not self or self._conceal_checked[row] then
      return
    end
    if not is_supported(self) then
      return on_conceal_line(event, win, buf, row)
    end
    with_tree(self, own_tree(self.tree), on_conceal_line, event, win, buf, row)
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

  set_callbacks(namespace, { on_win = start_window, _on_conceal_line = find_hidden_line })
end

--- The version of Neovim whose way of finding hidden text this one has: "0.12", "0.13",
--- "older" for one that hides no lines, or nil for a way that this module does not know.
function M.way()
  if vim.fn.has("nvim-0.12") == 0 then
    return "older"
  end
  local highlighter = vim.treesitter.highlighter
  if not vim.api.nvim_get_namespaces()["nvim.treesitter.highlighter"] then
    return nil
  end
  if highlighter._on_conceal then
    return require("config.embedded-languages").is_known() and "0.13" or nil
  end
  return highlighter._on_conceal_line and "0.12" or nil
end

--- Whether typing in a large document is fast in this Neovim. This opens a small one and
--- looks for all that is used here and in `embedded-languages.lua`. It is for `dot doctor`,
--- whose Neovim stops before the configuration has called `setup()`.
function M.works()
  local way = M.way()
  if way ~= "0.13" then
    return way ~= nil
  end
  for _, lang in ipairs({ "markdown", "markdown_inline" }) do
    local ok, added = pcall(vim.treesitter.language.add, lang)
    if not (ok and added) then
      -- Without a parser there is nothing that could be slow.
      return true
    end
  end
  M.setup()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "text `code`" })
  local ok, works = pcall(function()
    vim.treesitter.start(buf, "markdown")
    local highlighter = vim.treesitter.highlighter.active[buf]
    local tree = highlighter.tree
    tree:parse(true)
    local child = tree:children().markdown_inline
    return highlighter._conceal_checked ~= nil
      and require("config.embedded-languages").fits(tree, child)
  end)
  vim.api.nvim_buf_delete(buf, { force = true })
  return ok and works
end

local is_set_up = false

function M.setup()
  if is_set_up then
    return
  end
  is_set_up = true
  local way = M.way()
  local namespace = vim.api.nvim_get_namespaces()["nvim.treesitter.highlighter"]
  if way == "0.12" then
    setup_0_12(namespace)
  elseif way == "0.13" then
    require("config.embedded-languages").setup()
    setup_0_13(namespace)
  end
end

return M
