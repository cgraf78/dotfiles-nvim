# Neovim launcher

`home/.local/bin/nvim` asks the inherited Termnav adapter to reuse a suitable
pane, then starts the Shdeps-managed Neovim binary when no reusable pane exists.

On Linux, `dot update` gives each version of Neovim a folder of its own,
`~/.local/share/neovim/versions/VERSION`, so an update does not touch an editor
that runs. The launcher starts a new version after the first update that finds no
editor open, because only then plugins and parsers are updated too. The last two
versions stay. To stay on one of them, write its name into a file; to follow the
updates again, remove the file. A version that is gone cannot be chosen. If the
files of a version are damaged, close its editors, remove its folder, and run
`dot update`.

```bash
echo v0.12.2 >~/.config/nvim/keep-version
```

`home/.local/bin/ripgrep-link-host` adapts ripgrep's argument-free hostname
hook to the inherited `termnav link-host` command. It stays with the editor
ripgrep fragment that selects it.

Ripgrep emits `nvim-remote://host/path:line:column` diagnostic links. Termnav
routes a local host back to the local editor and retains a remote host for
authenticated remote opening. Keeping this scheme distinct from literal
`file://` targets preserves filenames such as `report:2026` while still
passing search-result coordinates to Neovim.
