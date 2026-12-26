# Neovim Shdeps hook

The Neovim hook reserves the public `~/.local/bin/nvim` path for the
editor-aware launcher. On Linux it installs the version that `neovim-build.lock`
names into a folder of its own below `$(shdeps_install_dir)/neovim/versions`. The
merge hook `nvim.sh` then lets the launcher start it. Homebrew and Termux bring
their own version, and the hook links it at
`$(shdeps_install_dir)/neovim/neovim/bin/nvim`.

## What the checksums in `neovim-build.lock` prove

They come from GitHub, which computes them when Neovim's release job uploads the
files. A host that installs the pinned version therefore has, byte for byte, the
file that the release had when the pin was written, and with which our tests ran.
A file that was changed, replaced, or cut off since then is refused.

They do not prove who built the file, or that it was built from Neovim's source.
Neovim publishes neither signatures nor attestations (looked up for v0.13.0), so
`gh attestation verify` finds nothing to check. Its releases are not immutable
either: whoever can write to that repository can replace a file before we pin it.
So a new pin trusts the Neovim project and GitHub at that moment, once, and not
again with each update.
