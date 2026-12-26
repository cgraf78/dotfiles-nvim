# Neovim Shdeps hook

The Neovim hook reserves the public `~/.local/bin/nvim` path for the
editor-aware launcher. It installs or links the actual editor at
`$(shdeps_install_dir)/neovim/neovim/bin/nvim`, including the native Termux
package path on Android. On Linux, the merge hook `nvim.sh` then gives the version
a folder of its own below `$(shdeps_install_dir)/neovim/versions`, from which the
launcher starts it.
