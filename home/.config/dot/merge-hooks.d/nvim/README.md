# Neovim Merge Hook

The `nvim` merge hook updates Lazy-managed plugins about once a day as part of
`dot update`, after Shdeps has converged the Neovim runtime. It uses headless
Neovim, so it never adds network or update work to interactive startup.

Asking every plugin's server for news takes seconds, and cron starts an update
every half hour. So the hook records each complete run in `lazy.nvim.updated`
next to Lazy's plugin folders, and skips its work while that record is less than
a day old and nothing that the result depends on has changed: the Neovim
version, the hook, the Lua, JSON and Vim files of the configuration with the lock
file, the commit of each plugin folder, and the revision of each parser. A run
that failed, was killed, could not rebuild a parser, or during which somebody
changed the configuration is not recorded, so the next `dot update` does all of
it again. Neither is one that rebuilt parsers: the next run checks the result.
`dot update -f` runs in full. `dot update --quiet -f` does not, because cron
calls it like that; delete the record to force a run there.

The hook skips a host without `~/.config/nvim/init.lua`, an installed Lazy
runtime, a usable `nvim` command, or `pgrep` for safe process inspection. It
also skips while one of this user's Neovim processes is active, ignoring defunct
ones. With `SHDEPS_RELEASE_DIR` set, Shdeps installs from a local folder because
the host cannot reach GitHub; the hook then leaves plugins and parsers as they
are, also with `-f`, and records nothing. When it runs, an atomic lock next
to Lazy's shared data tree makes new interactive Neovim processes wait before
loading Lazy, preventing a check-then-act race even when their XDG state homes
differ. A later `dot update` reclaims a lock only after atomically claiming its
owner record and confirming the recorded process identity has exited; otherwise
the next run retries after the editor exits or another updater releases the
lock.

Headless `Lazy! update` exits with success whatever happened. The hook therefore
runs it through `~/.config/nvim/lua/config/lazy-update.lua`, which names the
plugins that are missing or whose update failed and quits with an error, also
when the update itself breaks off. The hook then fails, so `dot update` reports
it, but the parser rebuild below still runs. lazy.nvim does not retry a failed
build, and does not notice one that fails without output.

Updating nvim-treesitter changes its queries at once, but the compiled parsers
only after a rebuild, and a query that names a node type its parser lacks fails
entirely. So after each Lazy update, changed or not, the hook runs
`~/.config/nvim/lua/config/treesitter-sync.lua` under the same lock. It rebuilds
outdated parsers in a staging directory, within a deadline, and loads every
query against them before publishing. When a rebuild fails and the new queries
need it, the script checks out the plugin's previous commit and the hook fails,
so `dot update` reports it. If the old parser still fits, the hook only logs the
failure. The next run retries either way.

The executable implementation lives at
`~/.local/lib/dotfiles/merge-hooks.d/nvim.sh`.
