# Neovim launcher

`home/.local/bin/nvim` asks the inherited Termnav adapter to reuse a suitable
pane, then starts the Shdeps-managed Neovim binary when no reusable pane exists.

Every host uses the one version of Neovim that
`home/.config/shdeps/hooks.d/neovim/neovim-build.lock` names, with a checksum for
each system. `dot update` installs it, also when it is older than the one before.
Only Termux brings its own version.

Each version has a folder of its own, `~/.local/share/neovim/versions/VERSION`, so
an update does not touch an editor that runs. The launcher starts a new version
after the first update that finds no editor open, because only then plugins and
parsers are updated too. The version that was in use before stays. To go back to it
on this host, write its name into a file; to use the common version again, remove the
file. A version that is gone cannot be chosen. If files of a version are damaged,
close its editors, remove its folder, and run `dot update`.

```bash
echo v0.12.2 >~/.config/nvim/keep-version
```

A Mac with Santa may refuse a new version until you approve it. `dot update` then
warns with its SHA-256, and the version before goes on. Run `dot update` in a terminal
to get Santa's window, and approve the version there. The next update without an open
editor starts the new version. An update from cron never opens that window.
Where there is no version before, as on a new Mac, starting `nvim` opens it, too.

To change the version of all hosts, run `tools/pin-neovim`, which writes the lock
file for the latest release, or for the version it is given. Give the lock file a
pull request of its own: CI then runs the installed editor with the new version,
and the same configuration has already passed with the old one. CI skips
`dot test editor-surfaces`, so run it with the new version before the merge
(`NVIM_TEST_BIN` names its program). `tools/pin-neovim --check` tells whether there
is a newer release.

`home/.local/bin/ripgrep-link-host` adapts ripgrep's argument-free hostname
hook to the inherited `termnav link-host` command. It stays with the editor
ripgrep fragment that selects it.

Ripgrep emits `nvim-remote://host/path:line:column` diagnostic links. Termnav
routes a local host back to the local editor and retains a remote host for
authenticated remote opening. Keeping this scheme distinct from literal
`file://` targets preserves filenames such as `report:2026` while still
passing search-result coordinates to Neovim.
