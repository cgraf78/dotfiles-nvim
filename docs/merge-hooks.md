# Neovim update hook

`home/.local/lib/dotfiles/merge-hooks.d/nvim.sh` updates Lazy-managed plugins
only when Neovim is installed, idle, and already initialized. Its lock is
owner-checked and safely reclaimed after interrupted updates.

A complete update counts for a day. Until then `dot update` skips the hook's
work, unless the Neovim version, the configuration with its lock file, a
plugin folder, or a parser has changed. `dot update -f` does all of it at once.

Every update then rebuilds outdated Tree-sitter parsers and waits for them. If a
rebuild fails and the new queries need it, nvim-treesitter goes back to its
previous commit and the hook fails.

A host that installs its programs from a local folder (`SHDEPS_RELEASE_DIR`)
keeps its plugins and parsers as they are, because it cannot reach GitHub.
