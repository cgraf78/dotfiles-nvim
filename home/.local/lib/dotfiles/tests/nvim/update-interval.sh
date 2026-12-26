# shellcheck shell=bash
# When the update hook may skip asking for new plugins, and when it must not.

# Each run gets its own PATH in a subshell on purpose.
# shellcheck disable=SC2030,SC2031
nvim_test_update_interval() {
  # shellcheck disable=SC2034 # Read dynamically by Dot's platform matcher.
  local PREFIX=
  local home bin config data root site stamp log repo case_name setting
  home=$(_tmpdir)/interval-home
  bin=$home/bin
  config=$home/.config/nvim
  data=$home/data
  root=$data/nvim/lazy
  site=$data/nvim/site
  stamp=$root/lazy.nvim.updated
  log=$home/nvim.log
  mkdir -p "$bin" "$config/lua/plugins" "$home/overlay" "$root/lazy.nvim/.git" \
    "$root/branch.nvim/.git/refs/heads" "$root/nvim-treesitter/.git" "$site/parser" "$site/parser-info"
  : >"$config/init.lua"
  echo 'return {}' >"$home/overlay/extra.lua"
  ln -s "$home/overlay/extra.lua" "$config/lua/plugins/extra.lua"
  mkdir -p "$config/lua/config"
  echo 'set number' >"$config/old.vim"
  # The hook is a part of the key. Load a copy that a case below can change.
  cp "$(_nvim_repo_root)/home/.local/lib/dotfiles/merge-hooks.d/nvim.sh" "$home/hook.sh"
  # shellcheck source=/dev/null
  . "$home/hook.sh"
  : >"$config/lua/config/treesitter-sync.lua"
  # A disabled plugin is in the lock file but has no folder.
  echo '{ "disabled.nvim": { "commit": "3" } }' >"$config/lazy-lock.json"
  echo 1111111111111111111111111111111111111111 >"$root/lazy.nvim/.git/HEAD"
  echo 4444444444444444444444444444444444444444 >"$root/nvim-treesitter/.git/HEAD"
  echo 'ref: refs/heads/main' >"$root/branch.nvim/.git/HEAD"
  echo 2222222222222222222222222222222222222222 >"$root/branch.nvim/.git/refs/heads/main"
  # nvim-treesitter writes the revision without a newline.
  : >"$site/parser/lua.so"
  printf aaaa >"$site/parser-info/lua.revision"
  # The commit of this branch is only in packed-refs.
  repo=$root/packed.nvim
  git init -q "$repo"
  git -C "$repo" -c user.name=t -c user.email=t@example.invalid \
    commit -q --allow-empty -m one
  git -C "$repo" pack-refs --all
  {
    printf '#!%s\n' "${BASH:-$(command -v bash)}"
    cat <<'NVIM'
case " $* " in
  *" --version "*) echo "${DOT_TEST_NVIM_VERSION:-NVIM v0.0.0}" ;;
  *" --clean "*) printf '%s' "${DOT_TEST_PARSERS:-}" ;;
  *)
    echo update >>"$DOT_TEST_NVIM_LOG"
    [ -z "${DOT_TEST_NEW_COMMIT:-}" ] || echo "$DOT_TEST_NEW_COMMIT" >"$DOT_TEST_NEW_HEAD"
    [ "${DOT_TEST_UPDATE_STATUS:-0}" != KILL ] || kill -KILL "$PPID" $$
    exit "${DOT_TEST_UPDATE_STATUS:-0}"
    ;;
esac
NVIM
  } >"$bin/nvim"
  printf '#!%s\nexit 1\n' "${BASH:-$(command -v bash)}" >"$bin/pgrep"
  chmod +x "$bin/nvim" "$bin/pgrep"

  # Print "full" when the hook asked for new plugins, or "skip". Its worker is as
  # strict as Dot's. Arguments are environment settings.
  # shellcheck disable=SC2329 # Called in a command substitution.
  _run_update() {
    : >"$log"
    (
      set -euo pipefail
      unset DOT_FORCE DOT_QUIET
      export HOME="$home" XDG_DATA_HOME="$data" PATH="$bin:$PATH" DOT_TEST_NVIM_LOG="$log"
      for setting in "$@"; do export "${setting?}"; done
      merge
    ) >/dev/null 2>&1 &
    # Collected here, a killed run is no news for Bash.
    local result=skip rc=0
    wait $! 2>/dev/null || rc=$?
    [[ ! -s "$log" ]] || result=full
    echo "$result$([[ "$rc" -eq 0 ]] || echo " failed")"
  }
  # Print the hook's decision alone, which takes a tenth of the time of a run.
  # shellcheck disable=SC2329 # Called in a command substitution.
  _decide() {
    (
      set -euo pipefail
      unset DOT_FORCE DOT_QUIET
      export PATH="$bin:$PATH"
      for setting in "$@"; do export "${setting?}"; done
      if _nvim_update_is_recent "$stamp" "$config" "$root"; then echo skip; else echo full; fi
    ) 2>/dev/null
  }
  # Record the present state as complete, and check that it counts.
  _complete() {
    PATH="$bin:$PATH" _nvim_update_record "$stamp" "$config" "$root" "$(date +%s)"
    [[ $(_decide) == skip ]] || nvim_test_fail "update interval: $1 starts after a complete run"
  }
  _age_record() {
    { echo "$(($(date +%s) - $1))" && tail -n +2 "$stamp"; } >"$stamp.new" && mv "$stamp.new" "$stamp"
  }

  _assert_eq "update interval: the first run is a full one" full "$(_run_update)"
  _assert_eq "update interval: the next one is skipped" skip "$(_run_update)"
  _assert_eq "update interval: no temporary record stays" "" "$(find "$root" -name '*.tmp.*')"
  _assert_eq "update interval: the record is private to the user" "$stamp" \
    "$(find "$stamp" -perm 600)"

  _assert_eq "update interval: a manual forced update is a full one" full "$(_run_update DOT_FORCE=1)"
  _assert_eq "update interval: the forced update of cron is not" skip \
    "$(_run_update DOT_FORCE=1 DOT_QUIET=1)"
  _assert_eq "update interval: DOT_FORCE=0 forces nothing" skip "$(_decide DOT_FORCE=0)"
  _assert_eq "update interval: DOT_QUIET=0 is a manual update" full "$(_decide DOT_FORCE=1 DOT_QUIET=0)"

  # Shdeps installs from a folder when the host cannot reach GitHub.
  _age_record $((48 * 3600))
  _assert_eq "update interval: without GitHub nothing is asked, also when it is due" skip \
    "$(_run_update SHDEPS_RELEASE_DIR=/folder)"
  _assert_eq "update interval: nor by a forced update" skip \
    "$(_run_update SHDEPS_RELEASE_DIR=/folder DOT_FORCE=1)"
  _assert_eq "update interval: an empty folder setting changes nothing" full \
    "$(_run_update SHDEPS_RELEASE_DIR=)"
  _age_record $((48 * 3600))
  _assert_eq "update interval: the next update with GitHub is a full one" full "$(_run_update)"

  _age_record $((23 * 3600))
  _assert_eq "update interval: a record of 23 hours still counts" skip "$(_decide)"
  # Cron comes a few seconds early or late.
  _age_record $((24 * 3600 - 60))
  _assert_eq "update interval: cron's run one day later is a full one" full "$(_decide)"
  _age_record -3600
  _assert_eq "update interval: a record from the future does not count" full "$(_decide)"

  # Each of these changes makes the next run a full one.
  # shellcheck disable=SC2329 # Called through "$case_name".
  {
    config_file() { echo '-- new' >>"$config/init.lua"; }
    overlay_file() { echo '-- new' >>"$home/overlay/extra.lua"; }
    vim_file() { echo 'set nonumber' >>"$config/old.vim"; }
    hook() { echo '# new' >>"$home/hook.sh"; }
    odd_name() { : >"$config/lua/plugins/two"$'\n'"lines.lua"; }
    no_odd_name() { rm "$config/lua/plugins/two"$'\n'"lines.lua"; }
    new_file() { : >"$config/lua/plugins/new.lua"; }
    lock_file() { echo '{}' >"$config/lazy-lock.json"; }
    moved_plugin() { echo 5555555555555555555555555555555555555555 >"$root/lazy.nvim/.git/HEAD"; }
    moved_branch() { echo 6666666666666666666666666666666666666666 >"$root/branch.nvim/.git/refs/heads/main"; }
    moved_packed() {
      git -C "$repo" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m two
      git -C "$repo" pack-refs --all
    }
    missing_plugin() { mv "$root/branch.nvim" "$home/branch.nvim"; }
    returned_plugin() { mv "$home/branch.nvim" "$root/branch.nvim"; }
    new_plugin() { mkdir -p "$root/new.nvim/.git" && echo 7777777777777777777777777777777777777777 >"$root/new.nvim/.git/HEAD"; }
    changed_revision() { printf bbbb >"$site/parser-info/lua.revision"; }
    missing_revision() { rm "$site/parser-info/lua.revision"; }
    new_parser() { : >"$site/parser/vim.so"; }
    missing_parser() { rm "$site/parser/vim.so"; }
    empty_record() { : >"$stamp"; }
    cut_record() { head -n 2 "$stamp" >"$stamp.new" && mv "$stamp.new" "$stamp"; }
    broken_record() { echo 'tomorrow' >"$stamp"; }
  }
  for case_name in config_file overlay_file vim_file hook new_file lock_file moved_plugin moved_branch \
    moved_packed missing_plugin returned_plugin new_plugin changed_revision missing_revision \
    new_parser missing_parser empty_record cut_record broken_record; do
    _complete "$case_name"
    "$case_name"
    _assert_eq "update interval: $case_name leads to a full run" full "$(_decide)"
  done
  _complete version
  _assert_eq "update interval: a new Neovim leads to a full run" full \
    "$(_decide DOT_TEST_NVIM_VERSION='NVIM v9.9.9')"
  # What cannot be read never counts, whatever the record says.
  odd_name
  PATH="$bin:$PATH" _nvim_update_record "$stamp" "$config" "$root" "$(date +%s)"
  _assert_eq "update interval: a file that cannot be hashed leads to a full run" full "$(_decide)"
  no_odd_name
  # Root can read everything.
  if [[ $(id -u) -ne 0 ]]; then
    _complete unreadable_folder
    mkdir -m 0 "$config/closed"
    _assert_eq "update interval: an unreadable folder leads to a full run" full "$(_decide)"
    rmdir "$config/closed"
  fi
  # A folder that is no checkout, as after a broken installation.
  mkdir "$root/broken.nvim"
  PATH="$bin:$PATH" _nvim_update_record "$stamp" "$config" "$root" "$(date +%s)"
  _assert_eq "update interval: a broken plugin folder is never skipped" full "$(_decide)"
  rmdir "$root/broken.nvim"

  # The update itself moves plugins. The record holds what it left behind.
  _assert_eq "update interval: an update that brought something counts" "full skip" \
    "$(_run_update DOT_FORCE=1 DOT_TEST_NEW_HEAD="$root/lazy.nvim/.git/HEAD" \
      DOT_TEST_NEW_COMMIT=8888888888888888888888888888888888888888) $(_run_update)"

  _assert_eq "update interval: so does one that rewrote the lock file" "full skip" \
    "$(_run_update DOT_FORCE=1 DOT_TEST_NEW_HEAD="$config/lazy-lock.json" \
      DOT_TEST_NEW_COMMIT='{ "new.nvim": { "commit": "9" } }') $(_run_update)"
  _assert_eq "update interval: a file changed during the update leads to a full run" "full full" \
    "$(_run_update DOT_FORCE=1 DOT_TEST_NEW_HEAD="$config/init.lua" \
      DOT_TEST_NEW_COMMIT='-- edited') $(_run_update)"

  # A record that cannot be written is no error, only no record.
  mkdir "$home/broken"
  printf '#!%s\nexit 1\n' "${BASH:-$(command -v bash)}" >"$home/broken/mktemp"
  chmod +x "$home/broken/mktemp"
  : >"$stamp.tmp.killed"
  _assert_eq "update interval: a run without a record succeeds, and the next is full" "full full" \
    "$(_run_update DOT_FORCE=1 PATH="$home/broken:$bin:$PATH") $(_run_update)"
  _assert_eq "update interval: a killed run's temporary record goes" "" "$(find "$root" -name '*.tmp.*')"
  rm "$stamp"
  mkdir "$stamp"
  _assert_eq "update interval: a folder in the record's place is replaced" "full skip" \
    "$(_run_update) $(_run_update)"

  # What did not end well is never complete, also not in the shadow of an older
  # complete run.
  for case_name in DOT_TEST_UPDATE_STATUS=1 DOT_TEST_UPDATE_STATUS=KILL 'DOT_TEST_PARSERS=lua: not rebuilt'; do
    _complete "$case_name"
    _run_update DOT_FORCE=1 "$case_name" >/dev/null
    # A killed run leaves its lock, which only its own process could release.
    _assert_eq "update interval: after $case_name the next run is a full one" full "$(_run_update)"
  done
}
