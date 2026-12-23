# Neovim update hook

`home/.local/lib/dotfiles/merge-hooks.d/nvim.sh` updates Lazy-managed plugins
only when Neovim is installed, idle, and already initialized. Its lock is
owner-checked and safely reclaimed after interrupted updates.

Every run then rebuilds outdated Tree-sitter parsers and waits for them. If a
rebuild fails and the new queries need it, nvim-treesitter goes back to its
previous commit and the hook fails.
