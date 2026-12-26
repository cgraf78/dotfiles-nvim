-- Finds the embedded languages of a Markdown document without reading all of it.
--
-- A Markdown document has one syntax tree of another language for each paragraph
-- and table cell, and one for all its HTML together. Because of the latter,
-- Neovim searches the whole document for embedded languages after each change.
-- Since version 0.13 it does so before it shows a typed key, as it needs them to
-- wrap lines. In a document of 300 KB, that took 0.1 seconds for each key.
--
-- So remember what the last search found, and with the next one search only the blocks
-- again that have changed, and move the rest along with the text. This needs a query
-- whose patterns look at one block each, as those of Markdown do. Each embedded text can
-- hold further languages, such as HTML in a paragraph, so remember those with it. The
-- result is the same, in the same order.

local M = {}

local LanguageTree = require("vim.treesitter.languagetree")

-- What Neovim notes after a search of the whole document.
local everything = { { 0, 0, 0, math.huge, math.huge, math.huge } }

--- One embedded text, or a part of one. Nothing changes such a list later.
---@alias EmbeddedLanguages.Match Range6[]

-- After so many edits without a search, forget what was found. When all of a large document
-- is parsed, each edit leaves much garbage behind, and collecting it takes longer the more
-- is remembered. Neovim alone searches everything then as well.
local max_edits = 50

---@class EmbeddedLanguages.Inner
---@field row integer Where the text was then.
---@field byte integer
---@field found table<string, Range6[][]>

-- By match: the number of its pattern, if all matches of that form one text.
---@type table<EmbeddedLanguages.Match, integer>
local together = setmetatable({}, { __mode = "k" })

-- By match: what was found in this text.
---@type table<EmbeddedLanguages.Match, EmbeddedLanguages.Inner>
local inside = setmetatable({}, { __mode = "k" })

---@class EmbeddedLanguages.Change The rows that have changed, all together.
---@field first integer
---@field old_last integer The last one, as it was numbered at the last search.
---@field last integer The last one now.
---@field bytes integer How many bytes were added.

---@class EmbeddedLanguages.Memory
---@field found? table<string, EmbeddedLanguages.Match[]> What was found, by language.
---@field change? EmbeddedLanguages.Change What has changed since then.
---@field changes integer Goes up with each change.
---@field edits integer How many edits came since the last search.
---@field tick integer The highest `b:changedtick` of the edits.

---@type table<vim.treesitter.LanguageTree, EmbeddedLanguages.Memory>
local memories = setmetatable({}, { __mode = "k" })

-- Note that the rows from `first` to `old_last` are now those from `first` to `last`.
-- There can be hundreds of edits before the next search, as when a formatter runs, so
-- this must not go through what was found.
local function note_change(memory, first, old_last, last, bytes)
  memory.changes = memory.changes + 1
  local change = memory.change
  if not change then
    memory.change = { first = first, old_last = old_last, last = last, bytes = bytes }
    return
  end
  change.first = math.min(change.first, first)
  -- Below all changes so far, a row still has the number it had, but for what they added.
  local below = math.max(0, old_last - change.last)
  change.old_last = change.old_last + below
  change.last = change.last + below + last - old_last
  change.bytes = change.bytes + bytes
end

local function shifted(ranges, rows, bytes)
  return vim.tbl_map(function(range)
    return {
      range[1] + rows,
      range[2],
      range[3] + bytes,
      range[4] + rows,
      range[5],
      range[6] + bytes,
    }
  end, ranges)
end

-- What was found, without the rows that have changed, and with those below moved along.
local function moved(found, change)
  local rows = change.last - change.old_last
  local result = {}
  for lang, matches in pairs(found) do
    local kept = {}
    for _, match in ipairs(matches) do
      local row = match[1][1]
      if row < change.first then
        kept[#kept + 1] = match
      elseif row > change.old_last then
        local new = shifted(match, rows, change.bytes)
        together[new], inside[new] = together[match], inside[match]
        kept[#kept + 1] = new
      end
    end
    result[lang] = kept
  end
  return result
end

local function remember(tree)
  local memory = { changes = 0, edits = 0, tick = 0 }
  memories[tree] = memory
  tree:register_cbs({
    on_bytes = function(_, tick, start, _, _, old_rows, _, old_bytes, new_rows, _, new_bytes)
      memory.tick = math.max(memory.tick, tick)
      memory.edits = memory.edits + 1
      if memory.edits > max_edits then
        memory.found = nil
      end
      note_change(memory, start, start + old_rows, start + new_rows, new_bytes - old_bytes)
    end,
    -- An edit can change the meaning of text far from it, as a new code fence does.
    on_changedtree = function(changes)
      for _, range in ipairs(changes) do
        note_change(memory, range[1], range[4], range[4], 0)
      end
    end,
  })
  return memory
end

-- The first and the last row of the block of text that `row` is in.
local function block_rows(root, row)
  row = math.max(0, math.min(row, (root:end_())))
  local node = root:descendant_for_range(row, 0, row, 0)
  while node do
    local parent = node:parent()
    if not parent or parent:type() == "section" or parent:type() == "document" then
      break
    end
    node = parent
  end
  if not node or node:type() == "section" or node:type() == "document" then
    return row, row
  end
  local first, _, last, last_col = node:range()
  return math.min(first, row), math.max(last_col == 0 and last - 1 or last, row)
end

-- What starts in the rows from `first` to `last`, by language. In the background,
-- this pauses and goes on later.
local function search(tree, first, last, thread_state)
  local root = tree._trees[1]:root()
  local found = {}
  local started = vim.uv.hrtime()
  for pattern, match, metadata in
    tree._injection_query:iter_matches(root, tree._source, first, last + 1)
  do
    local lang, combined, ranges = tree:_get_injection(match, metadata)
    if lang and ranges[1] and ranges[1][1] >= first and ranges[1][1] <= last then
      local matches = found[lang]
      if not matches then
        matches = {}
        found[lang] = matches
      end
      matches[#matches + 1] = ranges
      together[ranges] = combined and pattern or nil
    end
    local now = vim.uv.hrtime()
    tree:_subtract_time(thread_state, now - started)
    started = vim.uv.hrtime()
  end
  return found
end

-- Put what is in the rows from `first` to `last` now in the place of what was.
local function replace(old, new, first, last)
  local merged, placed = {}, false
  for _, match in ipairs(old) do
    local row = match[1][1]
    if row >= first and not placed then
      vim.list_extend(merged, new)
      placed = true
    end
    if row < first or row > last then
      merged[#merged + 1] = match
    end
  end
  return placed and merged or vim.list_extend(merged, new)
end

-- As the function of Neovim returns it: by language, the texts to parse, each of them
-- as the list of its ranges.
local function regions(matches)
  local result, by_pattern = {}, {}
  for _, match in ipairs(matches) do
    local pattern = together[match]
    if not pattern then
      result[#result + 1] = match
    else
      local region = by_pattern[pattern]
      if not region then
        region = {}
        by_pattern[pattern] = region
        result[#result + 1] = region
      end
      vim.list_extend(region, match)
    end
  end
  return result
end

-- What is in the texts that `tree` holds, as `search_all` returns it.
local function search_texts(tree, search_all, range, thread_state)
  local all, result = tree._trees, {}
  for i, tstree in pairs(all) do
    local ranges = tree._regions[i] or tstree:included_ranges(true)
    local inner = inside[ranges]
    if not inner then
      local started = vim.uv.hrtime()
      -- Not in the background, where an edit could come between.
      tree._trees = { [i] = tstree }
      local ok, found = pcall(search_all, tree, range, {})
      tree._trees = all
      if not ok then
        error(found, 0)
      end
      inner = { row = ranges[1][1], byte = ranges[1][3], found = found }
      -- Neovim leaves texts off the screen for later. What is in an old tree does not count.
      if tree._valid_regions[i] then
        inside[ranges] = inner
      end
      tree:_subtract_time(thread_state, vim.uv.hrtime() - started)
      -- This can have paused, and somebody else has parsed the document then.
      if tree._trees ~= all then
        return search_texts(tree, search_all, range, thread_state)
      end
    end
    if next(inner.found) then
      local rows, bytes = ranges[1][1] - inner.row, ranges[1][3] - inner.byte
      for lang, found in pairs(inner.found) do
        result[lang] = result[lang] or {}
        for _, region in ipairs(found) do
          table.insert(result[lang], shifted(region, rows, bytes))
        end
      end
    end
  end
  tree._processed_injection_region = everything
  return result
end

local function is_supported(tree)
  return tree._lang == "markdown"
    and not tree._parent
    and not tree._regions
    and tree._injection_query
    and tree._source
    and tree._valid_regions
    and tree._trees
    and tree._trees[1]
    and #tree._trees == 1
end

--- Whether this Neovim has the functions that `setup()` replaces and uses.
function M.is_known()
  return LanguageTree._get_injections ~= nil
    and LanguageTree._get_injection ~= nil
    and LanguageTree._subtract_time ~= nil
    and LanguageTree.set_included_regions ~= nil
end

--- Whether `tree`, a parsed Markdown document, and `child`, one of the languages in it, have
--- the fields that this module uses. Without them it leaves the search to Neovim.
function M.fits(tree, child)
  return is_supported(tree)
    and memories[tree] ~= nil
    and tree._is_entirely_valid ~= nil
    and tree._num_valid_regions ~= nil
    and tree._num_regions ~= nil
    and tree._processed_injection_region ~= nil
    and child._parent == tree
    and child._regions ~= nil
end

function M.setup()
  local search_all = LanguageTree._get_injections

  function LanguageTree:_get_injections(range, thread_state)
    if not is_supported(self) then
      local query = self._injection_query
      if memories[self._parent] and self._regions and query and query.has_combined_injections then
        return search_texts(self, search_all, range, thread_state)
      end
      return search_all(self, range, thread_state)
    end
    local memory = memories[self] or remember(self)
    -- The preview of `:s` takes its edits back and sets the number of changes back too. A
    -- parse in the background goes on after that as if nothing had been, and does not
    -- report all that is different.
    if memory.tick > 0 then
      local tick = vim.api.nvim_buf_get_changedtick(self._source)
      if tick < memory.tick then
        memory.found, memory.tick = nil, tick
      end
    end
    local root = self._trees[1]:root()
    local rows = root:end_() + 1
    local found, change, changes = memory.found, memory.change, memory.changes
    if not found or change and change.last - change.first > rows / 2 then
      found = search(self, 0, rows, thread_state)
    elseif change then
      local first = block_rows(root, change.first - 1)
      local last = select(2, block_rows(root, change.last + 1))
      found = moved(found, change)
      local new = search(self, first, last, thread_state)
      local merged = {}
      for lang in pairs(vim.tbl_extend("keep", found, new)) do
        local matches = replace(found[lang] or {}, new[lang] or {}, first, last)
        merged[lang] = matches[1] and matches or nil
      end
      found = merged
    end
    -- The search can have paused for an edit. Then it is of no use for the next one.
    if memory.changes == changes then
      memory.found, memory.change, memory.edits = found, nil, 0
    end
    self._processed_injection_region = everything
    return vim.tbl_map(regions, found)
  end

  -- A name that meant no language can mean one from now on.
  local register = vim.treesitter.language.register
  function vim.treesitter.language.register(...)
    register(...)
    for _, memory in pairs(memories) do
      memory.found, memory.changes = nil, memory.changes + 1
    end
  end

  -- After an edit, a language tree knows only those of its texts that it had parsed. If
  -- these are all still right, Neovim takes the others for parsed too, and they stay
  -- without colors and with their hidden parts shown.
  local set_regions = LanguageTree.set_included_regions
  function LanguageTree:set_included_regions(...)
    set_regions(self, ...)
    if self._num_valid_regions ~= self._num_regions then
      self._is_entirely_valid = false
    end
  end
end

return M
