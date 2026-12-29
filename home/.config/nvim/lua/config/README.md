# Neovim config modules

`lua/config/` holds editor-owned policy and small helper APIs consumed by
plugin specs. Reusable integrations stay behind dependency-owned interfaces;
for example, `termnav.lua`, `remote-open.lua`, `nvim-workspace.lua`, and
`dot-runtime.lua` adapt those providers without copying their implementation.
`session.lua` holds the environment checks shared by `remote-open.lua` and
`clipboard.lua`: whether an overlay declared the host remote (used by
`remote-open.lua`), and whether the terminal is VS Code's (used by both).

`treesitter.lua` keeps Tree-sitter queries usable with the installed parsers.
It skips single patterns in plugin queries that a parser rejects, checks every
query for `dot doctor`, and replaces LazyVim's nvim-treesitter build step with
one that waits. `treesitter-sync.lua` is the script behind that step and the
scheduled update; it runs in a bare Neovim, not as a module.

`lazy-update.lua` updates the plugins for the scheduled update and makes Neovim
exit with an error when one could not be updated.

`text-edits.lua` keeps formatting a large document fast. It wraps
`vim.lsp.util.apply_text_edits`, which formatters and language servers both
use, so that Neovim does not go through all diagnostics after each edit, and
parses a Markdown document once after all edits.

`hidden-lines.lua` keeps typing in a large Markdown document fast. Neovim looks
for hidden text, such as code fences, before it shows a typed key. In Neovim 0.12
this limits that search to the language of the document itself. In 0.13, where
hidden text decides how lines wrap, `embedded-languages.lua` searches only the
blocks again that have changed. Both replace internal functions of Neovim. The
suite `nvim-hidden-lines-test` fails for a Neovim that works in another way, and
`dot doctor` warns about it.

`outside-changes.lua` keeps unsaved text when another program changes its file.
Neovim would ask what to do, also in the middle of typing, and the next letter
would be the answer. A notice and the statusline name the file until it is loaded
with `:e!` or saved, which asks first.

`which-key.lua` keeps commands such as `gcc` working when they are typed with
pauses in a file with a language server. which-key reads the keys after `g` only
while its own mapping is newer than the other mappings of the file that start with
`g`, so it sets it again after Snacks has added those for the language server.

`rainbow-strategy.lua` keeps rainbow-delimiters from coloring a file twice when it
is opened.

`private-files.lua` keeps the credential files of GitHub CLI (`~/.config/gh`) out
of Neovim's undo, swap, backup, and ShaDa files. An editor that has opened one
writes no ShaDa when it quits, because the text can be in a register. A token
pasted into another file stays in that file's undo history.

`speed-log.lua` records in `stdpath("state")/speed/log.jsonl` how long Neovim
kept its user waiting at start, after a key, and when quitting, with the code
that ran and how busy the machine was. It names code files of Neovim, its
plugins, and this configuration, but no other files and no text, and nothing
leaves the machine. `vim.g.speed_log = false` turns it off.

LazyVim loads `options.lua`, `autocmds.lua`, and `keymaps.lua` by convention.
Keep this lower-profile directory independent of LSP, Mason, debugger,
formatter, and linter policy. `dotfiles-dev` contributes those modules when the
`dev` profile is selected.
