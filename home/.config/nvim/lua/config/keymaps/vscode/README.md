# VSCode-Style Keymaps

This directory backs the `config.keymaps.vscode` domain. The goal is not to
make Neovim pretend to be VSCode wholesale; it is to preserve the editing
muscle memory that matters most across terminal, tmux, and Neovim:

- Shift-arrow selection
- Ctrl/Cmd-style find, replace, copy, cut, paste, save, undo, and redo
- LSP aliases such as F2, F12, Shift-F12, and Ctrl-.
- predictable paste behavior that works with Yanky and terminal clipboards

## Design Rules

Keep the stateful selection mechanics in `selection.lua`. Other modules should
ask that module to build selection mappings instead of duplicating mode tables
or visual-mode edge cases.

Keep modules focused by user workflow:

- `filename.lua` owns what a typed file name means and how Tab completes it.
- `find.lua` owns find prompt behavior.
- `replace.lua` owns local and workspace replace commands.
- `lsp.lua` owns VSCode-style LSP aliases.
- `paste.lua` owns every paste: Ctrl-V, `p`, `P`, and the terminal's.
- `selection.lua` owns the shared selection helpers.
- `lines.lua` moves, duplicates and comments the line of the cursor.
- `pickers.lua` opens pickers while typing and goes back to it after a cancel.

A Shift selection that begins in Insert mode uses `selection.typing()`. Neovim then
goes back to Insert mode by itself when the selection ends. A mapping that must end in
Normal mode has to say `<C-\><C-n>`, because `<Esc>` goes back, too.

When a mapping must differ across normal, insert, visual, and select modes,
document the reason near the mapping. Most bugs in this area are mode-specific.

These mappings are set on VeryLazy, so a lazy-loaded plugin whose spec claims
the same key would take it back when it loads. Drop such spec keys in
`lua/plugins/vscode-keymaps.lua`; `nvim-test` loads every plugin and fails on
any mapping that changes.
