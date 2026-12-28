# shellcheck shell=bash
# Update Lazy-managed Neovim plugins after dot has converged dependencies.
#
# This hook runs from `dot update`, including the existing unattended cron
# path. It holds a lock beside Lazy's shared data tree while updating, so a
# Neovim that starts in the interval after process inspection waits before it
# can load the changing runtime files.
#
# Updating nvim-treesitter changes its queries at once but not the compiled
# parsers they must match, so every update also rebuilds outdated parsers and waits
# for them. That covers parsers an earlier failed run left behind. When a rebuild
# fails and the new queries need it, the plugin goes back to its old commit.
#
# Asking every plugin's server for news takes seconds, and cron starts an update
# every half hour. So after a complete run the hook does it again only after a
# day, or as soon as something it depends on has changed.

_nvim_lazy_process_start() {
  LC_ALL=C TZ=UTC0 ps -o lstart= -p "$1" 2>/dev/null
}

_nvim_lazy_lock_mtime() {
  stat -c '%Y' "$1" 2>/dev/null || stat -f '%m' "$1" 2>/dev/null
}

_nvim_lazy_lock_is_initializing() {
  local mtime now
  mtime="$(_nvim_lazy_lock_mtime "$1")" || return 1
  now=$(date +%s) || return 1
  ((now - mtime < 5))
}

_nvim_lazy_lock_read_owner() {
  local owner="$1" key value
  [[ -f "$owner" && ! -L "$owner" ]] || return 1

  NVIM_LAZY_LOCK_OWNER_PID=""
  NVIM_LAZY_LOCK_OWNER_START=""
  NVIM_LAZY_LOCK_OWNER_TOKEN=""
  while IFS=$'\t' read -r key value; do
    case "$key" in
      pid) NVIM_LAZY_LOCK_OWNER_PID="$value" ;;
      start) NVIM_LAZY_LOCK_OWNER_START="$value" ;;
      token) NVIM_LAZY_LOCK_OWNER_TOKEN="$value" ;;
    esac
  done <"$owner"

  [[ "$NVIM_LAZY_LOCK_OWNER_PID" =~ ^[1-9][0-9]*$ ]] || return 1
  [[ -n "$NVIM_LAZY_LOCK_OWNER_START" && -n "$NVIM_LAZY_LOCK_OWNER_TOKEN" ]]
}

_nvim_lazy_lock_owner_is_active() {
  local start
  kill -0 "$NVIM_LAZY_LOCK_OWNER_PID" 2>/dev/null || return 1
  start="$(_nvim_lazy_process_start "$NVIM_LAZY_LOCK_OWNER_PID")" || return 1
  [[ "$start" == "$NVIM_LAZY_LOCK_OWNER_START" ]]
}

_nvim_lazy_lock_reclaim_empty() {
  local lock="$1" guard="$1/reclaim.d"

  if [[ -d "$guard" && ! -L "$guard" ]]; then
    _nvim_lazy_lock_is_initializing "$guard" && return 1
    rmdir "$guard" 2>/dev/null || return 1
  elif [[ -e "$guard" || -L "$guard" ]]; then
    return 1
  elif ! mkdir "$guard" 2>/dev/null; then
    return 1
  else
    rmdir "$guard" 2>/dev/null || return 1
  fi

  rmdir "$lock" 2>/dev/null
}

_nvim_lazy_lock_claim_owner() {
  local source="$1" claim
  [[ -f "$source" && ! -L "$source" ]] || return 1
  claim="${source}.reclaim.${BASHPID:-$$}.${RANDOM}"
  mv "$source" "$claim" 2>/dev/null || return 1
  REPLY="$claim"
}

_nvim_lazy_lock_reclaim_stale() {
  local lock="$1" source claim
  local -a sources=("$lock/owner" "$lock"/owner.reclaim.* "$lock"/owner.tmp.*)

  # Claim first, then validate the moved record. A contender that observed an
  # old owner cannot delete a replacement lock another contender created.
  for source in "${sources[@]}"; do
    [[ -f "$source" && ! -L "$source" ]] || continue
    _nvim_lazy_lock_claim_owner "$source" || return 1
    claim="$REPLY"
    if _nvim_lazy_lock_read_owner "$claim" && _nvim_lazy_lock_owner_is_active; then
      mv "$claim" "$source" 2>/dev/null || true
      return 1
    fi
    rm "$claim" || return 1
    rmdir "$lock" 2>/dev/null
    return
  done

  _nvim_lazy_lock_reclaim_empty "$lock"
}

_nvim_lazy_lock_write_owner() {
  local lock="$1" pid start token owner temp
  pid="${BASHPID:-$$}"
  start="$(_nvim_lazy_process_start "$pid")" || return 1
  token="$pid.${SECONDS}.${RANDOM}"
  owner="$lock/owner"
  temp="$lock/owner.tmp.$pid.$RANDOM"

  (
    umask 077
    {
      printf 'pid\t%s\n' "$pid"
      printf 'start\t%s\n' "$start"
      printf 'token\t%s\n' "$token"
    } >"$temp"
  ) || {
    rm -f "$temp"
    return 1
  }
  mv "$temp" "$owner" || {
    rm -f "$temp"
    return 1
  }
  chmod 600 "$owner" 2>/dev/null || true
  NVIM_LAZY_LOCK_PID="$pid"
  NVIM_LAZY_LOCK_TOKEN="$token"
}

_nvim_lazy_lock_release() {
  local lock="${NVIM_LAZY_LOCK_DIR:-}"
  [[ -n "$lock" && -n "${NVIM_LAZY_LOCK_PID:-}" && -n "${NVIM_LAZY_LOCK_TOKEN:-}" ]] || return 0
  _nvim_lazy_lock_read_owner "$lock/owner" || return 0
  [[ "$NVIM_LAZY_LOCK_OWNER_PID" == "$NVIM_LAZY_LOCK_PID" ]] || return 0
  [[ "$NVIM_LAZY_LOCK_OWNER_TOKEN" == "$NVIM_LAZY_LOCK_TOKEN" ]] || return 0

  rm -f "$lock/owner"
  rmdir "$lock" 2>/dev/null || true
  unset NVIM_LAZY_LOCK_DIR NVIM_LAZY_LOCK_PID NVIM_LAZY_LOCK_TOKEN
}

_nvim_lazy_lock_install_traps() {
  trap '_nvim_lazy_lock_release' EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 131' QUIT
  trap 'exit 143' TERM
}

_nvim_lazy_lock_acquire() {
  local lock="$1" attempt=0

  while ((attempt < 3)); do
    if mkdir "$lock" 2>/dev/null; then
      chmod 700 "$lock" 2>/dev/null || true
      if _nvim_lazy_lock_write_owner "$lock"; then
        NVIM_LAZY_LOCK_DIR="$lock"
        _nvim_lazy_lock_install_traps
        return 0
      fi
      rmdir "$lock" 2>/dev/null || true
      return 1
    fi

    [[ -d "$lock" && ! -L "$lock" ]] || return 1
    if _nvim_lazy_lock_read_owner "$lock/owner" && _nvim_lazy_lock_owner_is_active; then
      return 1
    fi
    if ! _nvim_lazy_lock_read_owner "$lock/owner" && _nvim_lazy_lock_is_initializing "$lock"; then
      return 1
    fi
    _nvim_lazy_lock_reclaim_stale "$lock" || return 1
    attempt=$((attempt + 1))
  done
  return 1
}

# Print the version that all hosts use.
_nvim_version_pinned() {
  local version=""
  { read -r version _ <"$HOME/.config/shdeps/hooks.d/neovim/neovim-build.lock"; } 2>/dev/null || :
  [[ ! "$version" =~ ^v[0-9.]+$ ]] || printf '%s\n' "$version"
}

# Choose the version that the launcher starts: the one that neovim-build.lock
# names, once Shdeps has put it into ROOT/versions. The link `current` names it.
# A new one waits as `next`, because an editor must not start with plugins and
# parsers of the version before while another one keeps them from being updated.
_nvim_version_publish() {
  local root="$1" versions="$1/versions" version current before program rc=0
  [[ -d "$root" ]] || return 0
  # shellcheck source=../../../../.config/shdeps/hooks.d/neovim/start.sh
  . "$HOME/.config/shdeps/hooks.d/neovim/start.sh" || return 1
  _nvim_version_adopt "$root" || return 1

  # Decide anew each time: the one that waits may have been withdrawn since.
  [[ ! -L "$versions/next" ]] || rm "$versions/next" || return 1
  version=$(_nvim_version_pinned)
  current=$(readlink "$versions/current") || current=""
  [[ -n "$version" && "$current" != "$version" ]] || return 0
  _neovim_runs "$versions/$version/bin/nvim" "$version" || rc=$?
  if ((rc == 2)); then
    # It waits for its approval, and what the launcher starts now goes on. If Santa refuses
    # that, too, it is the turn of the one before. Without any, this one becomes current as
    # well: the user approves it when it starts.
    for program in "$versions/$current" "$root/neovim"; do
      rc=0
      _neovim_runs "$program/bin/nvim" || rc=$?
      ((rc != 0 && rc != 3)) || return 0
    done
    before=$(readlink "$versions/previous") || before=""
    rc=0
    _neovim_runs "$versions/$before/bin/nvim" || rc=$?
    # Without an answer, the next update decides.
    ((rc != 3)) || return 0
    ((rc)) || version=$before
    rc=0
  fi
  # Shdeps may have failed to install or to repair it, too.
  ((rc == 0)) || return 0
  ln -s "$version" "$versions/next" || return 1
  # The first one has nothing to wait for.
  [[ -d "$versions/current" || -x "$root/neovim/bin/nvim" ]] || _nvim_version_use "$root"
}

# Say which version waits for its approval, and fail when the one that the launcher starts
# may not start. FOLDER
_nvim_approval() {
  local versions="$1" launched pinned="" waiting="" opened=0 rc=0 advice="approve it in Santa" then=""
  # The Shdeps hook of this update may have opened Santa's window.
  if _neovim_santa; then
    _santa_window_opened neovim
    opened=$REPLY
  fi
  launched=$(_neovim_launched "$versions")
  if [[ -z "$launched" || "$launched" == current ]]; then
    launched=$(readlink "$versions/current") || launched=""
    pinned=$(_nvim_version_pinned)
  fi
  _neovim_allowed "$versions/$launched/bin/nvim" || rc=$?
  if ((rc == 2)) || [[ -n "$pinned" && "$pinned" != "$launched" ]]; then
    _neovim_waiting "$versions" "$pinned"
    waiting=$REPLY
  fi
  if [[ -n "$waiting" ]]; then
    if _neovim_santa; then
      _santa_advice "$opened"
      advice=$REPLY
    elif [[ "$waiting" == "$launched" ]]; then
      advice="start nvim to be asked"
    fi
    ((rc == 2)) || then="; until then, ${launched:-the one before} stays in use"
    # dot puts the name of this hook in front.
    dot_hook_warn "$waiting waits: $advice (SHA-256 $(
      _neovim_sha256 "$versions/$waiting/bin/nvim"
    ))$then"
  elif ((rc == 2)); then
    dot_hook_log "  Neovim: Santa refuses $launched; $pinned starts after an update while no editor is open"
  fi
  ((rc != 3)) ||
    dot_hook_log "  Neovim: Santa does not say whether $launched may start; plugins are not updated"
  return "$rc"
}

# Before there were folders for versions, Neovim was in ROOT/neovim. Give that one
# a folder, too: it stays the current version until the next one starts, and is the
# way back. The copy is of hard links and takes no space. _nvim_version_prune
# removes the original.
_nvim_version_adopt() {
  local root="$1" installed="$1/neovim/bin/nvim" versions="$1/versions" version new
  # A link leads to one of the system, which is no version of ours.
  [[ -f "$installed" && ! -L "$installed" && ! -L "$root/neovim" ]] || return 0
  _neovim_allowed "$installed" || return 0
  version=$("$installed" --version 2>/dev/null) || version=""
  version=${version%%$'\n'*}
  version=${version#NVIM }
  if [[ ! "$version" =~ ^v[0-9][0-9A-Za-z.+-]*$ ]]; then
    dot_hook_warn "the version in $root/neovim does not start"
    return 0
  fi
  # A folder appears complete or not at all, and an editor may run from it. So one
  # that is there never changes.
  if [[ ! -d "$versions/$version" ]]; then
    # Updates run one at a time, so a leftover with this name is from a killed one.
    new="$versions/.new"
    rm -rf "$new" && mkdir -p "$new" || return 1
    cp -al "$root/neovim/." "$new/" 2>/dev/null || cp -a "$root/neovim/." "$new/" || return 1
    _neovim_rename "$new" "$versions/$version" || return 1
  fi
  [[ -d "$versions/current" ]] || ln -sfn "$version" "$versions/current"
}

# Print the version that keep-version names, if it is here. FOLDER
_nvim_version_kept() {
  local kept=""
  { read -r kept <"$HOME/.config/nvim/keep-version"; } 2>/dev/null || :
  [[ -n "$kept" ]] || return 0
  # Only the name of a version, as the launcher does, and not that of a link.
  if [[ "$kept" == [v0-9]* && -x "$1/$kept/bin/nvim" ]]; then
    printf '%s\n' "$kept"
  elif [[ -x "$1/v$kept/bin/nvim" ]]; then
    printf '%s\n' "v$kept"
  else
    dot_hook_warn "keep-version names $kept, which is not here; using the current version"
  fi
}

# Let the launcher start the version that waits, if any, and remove old ones. ROOT
_nvim_version_use() {
  local versions="$1/versions" kept current next before
  [[ -d "$versions" ]] || return 0
  kept=$(_nvim_version_kept "$versions")
  current=$(readlink "$versions/current") || current=""
  next=$(readlink "$versions/next") || next=$current
  # The link `previous` is the way back: what the user had until now. It is set
  # first, so that a killed update never leaves it out.
  for before in "$kept" "$current"; do
    [[ -n "$before" && "$before" != "$next" && -d "$versions/$before" ]] || continue
    ln -sfn "$before" "$versions/.previous" &&
      _neovim_rename "$versions/.previous" "$versions/previous" || return 1
    break
  done
  [[ ! -L "$versions/next" ]] || _neovim_rename "$versions/next" "$versions/current" || return 1
  _nvim_version_prune "$versions" "$kept"
}

# Remove each version but the current one, the one before it, KEPT, the pinned one,
# which may still wait for its approval, and those from which an editor runs. FOLDER [KEPT]
_nvim_version_prune() {
  local versions version before process name exe stay original
  # As the system names the program of a process, also when HOME is a link.
  versions=$(cd "$1" && pwd -P) || return 1
  original=${versions%/*}/neovim
  version=$(readlink "$versions/current") || return 0
  before=$(readlink "$versions/previous") || before=""
  stay=" $version $before ${2:-} $(_nvim_version_pinned) "

  # Without /proc, nobody says from which folder an editor of another account runs.
  # The user has none open now.
  [[ -d /proc/self ]] || ! pgrep -a -x nvim >/dev/null 2>&1 || return 0

  for process in /proc/[0-9]*; do
    { read -r name <"$process/comm"; } 2>/dev/null && [[ "$name" == nvim ]] || continue
    if exe=$(readlink "$process/exe"); then
      exe=${exe%/bin/nvim}
      [[ "$exe" != "$versions"/* ]] || stay+="${exe##*/} "
      [[ "$exe" != "$original" ]] || stay+="$original "
    elif { read -r -d '' exe <"$process/cmdline"; } 2>/dev/null; then
      # An editor of another account may run from here. A later update tells. One
      # that has ended and waits for its parent has no command line.
      return 0
    fi
  done
  # In two steps, so that a killed update leaves no half folder that looks complete.
  # A killed installation leaves the other one.
  rm -rf "$versions/.old" "$versions/.download" || return 1
  if [[ ! -L "$original" && "$stay" != *" $original "* ]]; then
    [[ ! -e "$original" ]] || _neovim_rename "$original" "$versions/.old" || return 1
    # Other tools look for Neovim there.
    ln -s versions/current "$original" && rm -rf "$versions/.old" || return 1
  fi
  # Without the version before, nobody knows which one is the way back: the host has
  # not changed its version since this link exists, or an update was killed between
  # the two links. Then all stay until the next change.
  [[ -n "$before" && "$before" != "$version" ]] || return 0
  for version in "$versions"/*; do
    [[ -d "$version" && ! -L "$version" && "$stay" != *" ${version##*/} "* ]] || continue
    _neovim_rename "$version" "$versions/.old" && rm -rf "$versions/.old" || return 1
  done
}

# Whether the plugin tree is free to change: true only when it is certain that no
# editor runs. A defunct nvim has exited and holds no files; it only waits for
# its parent to collect it, which a long-lived parent may not do for hours. Other
# users' editors have plugin trees of their own. Counting them would let accounts
# whose updates are scheduled for the same minute make each other skip.
_nvim_idle() {
  local pids pid state rc=0 all=()
  # On a Mac, pgrep leaves out the programs from which it was started, and so the editor
  # in whose terminal this update runs. There, -a counts them too.
  [[ "$OSTYPE" != darwin* ]] || all=(-a)
  pids=$(pgrep ${all[@]+"${all[@]}"} -u "$(id -u)" -x nvim 2>/dev/null) || rc=$?
  [[ "$rc" -ne 1 ]] || return 0
  [[ "$rc" -eq 0 && -n "$pids" ]] || return 1

  for pid in $pids; do
    state=$(LC_ALL=C ps -o stat= -p "$pid" 2>/dev/null) || state=""
    case "$state" in
      *Z*) ;;
      # No state: it exited since pgrep, unless ps itself failed.
      '') ! kill -0 "$pid" 2>/dev/null || return 1 ;;
      *) return 1 ;;
    esac
  done
}

# The startup command that updates the plugins. A module that cannot load fails
# the hook too, since Neovim would otherwise go on and exit with success.
_NVIM_UPDATE_PLUGINS='lua local ok, update = pcall(require, "config.lazy-update"); if ok then update.run() else print(update) vim.cmd("cquit") end'

# A complete run counts for a day. Cron does not start on the second, so with the
# full 24 hours each day's run would come one slot later than the last.
_NVIM_UPDATE_INTERVAL=$((24 * 3600 - 600))

# Whether somebody asked for a full run. `dot update --cron --force`, the form
# that cron uses, also sets both variables; so does `dot update --quiet --force`.
_nvim_update_forced() {
  case "${DOT_FORCE:-0}" in *[!0]*) ;; *) return 1 ;; esac
  case "${DOT_QUIET:-0}" in *[!0]*) return 1 ;; esac
}

# Print what an update reads before it starts: CONFIG_DIR [FIND_TEST...]. That is
# the Neovim version, this hook, and the configuration. The tests narrow down the
# configuration files. Fails when something cannot be read.
_nvim_update_inputs() {
  local config="$1" files
  shift
  NVIM_LAUNCHER_FORCE_NEW=1 nvim --version 2>/dev/null || return 1
  files=$(find -L "$config" -type f \( -name '*.lua' -o -name '*.json' -o -name '*.vim' \) \
    ${@+"$@"} 2>/dev/null) || return 1
  files=$(printf '%s\n' "${BASH_SOURCE[0]}" "$files" | LC_ALL=C sort)
  printf '%s\n' "$files"
  printf '%s\n' "$files" | git hash-object --no-filters --stdin-paths 2>/dev/null
}

# Print what the result of an update depends on: CONFIG_DIR LAZY_ROOT. Those are
# its inputs with the lock file, the commit of each plugin folder, and the
# revision of each parser, so one that is missing, new, or moved shows too. The
# lock file alone does not tell: it also lists disabled plugins, which have no
# folder. Fails when something cannot be read, so that the update runs.
_nvim_update_key() {
  local root="$2" site="${2%/*}/site" item head git_ref revision
  _nvim_update_inputs "$1" || return 1
  for item in "$root"/*/; do
    item=${item%/}
    [[ "$item" != *.update.lock ]] || continue
    head=""
    { read -r head <"$item/.git/HEAD"; } 2>/dev/null || return 1
    if [[ "$head" == "ref: "* ]]; then
      git_ref=${head#ref: }
      head=""
      { read -r head <"$item/.git/$git_ref"; } 2>/dev/null ||
        head=$(git -C "$item" rev-parse --verify --quiet HEAD 2>/dev/null) || return 1
    fi
    printf '%s %s\n' "${item##*/}" "$head"
  done
  # The same files by which treesitter-sync.lua finds outdated parsers. They end
  # without a newline, for which `read` reports a failure.
  for item in "$site"/parser/*; do
    [[ -e "$item" ]] || continue
    item=${item##*/}
    revision=""
    { read -r revision <"$site/parser-info/${item%.*}.revision"; } 2>/dev/null || :
    printf '%s %s\n' "$item" "$revision"
  done
}

# Whether the last complete update still counts: STAMP CONFIG_DIR LAZY_ROOT.
_nvim_update_is_recent() {
  local stamp="$1" started now key recorded
  _nvim_update_forced && return 1
  { read -r started <"$stamp"; } 2>/dev/null || return 1
  [[ "$started" =~ ^[1-9][0-9]{0,11}$ ]] || return 1
  now=$(date +%s) || return 1
  ((now >= started && now - started < _NVIM_UPDATE_INTERVAL)) || return 1
  recorded=$(tail -n +2 "$stamp") || return 1
  key=$(_nvim_update_key "$2" "$3") || return 1
  [[ -n "$key" && "$key" == "$recorded" ]]
}

# Record a complete update: STAMP CONFIG_DIR LAZY_ROOT STARTED. Without the record
# the next run does all of it again, so a failure here is no error.
_nvim_update_record() {
  local stamp="$1" key temp
  key=$(_nvim_update_key "$2" "$3") || return 0
  temp=$(mktemp "$stamp.tmp.XXXXXX" 2>/dev/null) || return 0
  if printf '%s\n%s\n' "$4" "$key" >"$temp" 2>/dev/null && mv -f "$temp" "$stamp" 2>/dev/null; then
    return 0
  fi
  rm -f "$temp"
}

# Rebuild outdated Tree-sitter parsers: PLUGIN_DIR SITE_DIR PREVIOUS LOCKED_AT.
# PREVIOUS is the plugin's commit before this update, or empty. LOCKED_AT is
# $SECONDS when the lock was taken: editors give up waiting on it after 300 s, so
# a slow plugin update leaves less time for rebuilding. Sets
# _nvim_treesitter_done to 1 when every parser fits: a rebuild that failed but can
# wait only prints a message, and the next run has to try again.
_nvim_treesitter_sync() {
  local plugin="$1" site="$2" previous="$3" budget=$((270 - (SECONDS - $4)))
  local script message rc=0
  _nvim_treesitter_done=1
  script="$HOME/.config/nvim/lua/config/treesitter-sync.lua"

  [[ -r "$script" && -d "$plugin" && -d "$site" ]] || return 0
  ((budget <= 180)) || budget=180
  ((budget >= 30)) || budget=30
  message=$(NVIM_LAUNCHER_FORCE_NEW=1 \
    NVIM_TREESITTER_SYNC_TIMEOUT="${NVIM_TREESITTER_SYNC_TIMEOUT:-$budget}" nvim --clean --headless -l "$script" \
    "$plugin" "$site" ${previous:+"$previous"}) || rc=$?
  [[ "$rc" -eq 0 && -z "$message" ]] || _nvim_treesitter_done=0
  if [[ "$rc" -ne 0 ]]; then
    dot_hook_warn "  Tree-sitter: ${message:-parser rebuild exited with status $rc}"
  elif [[ -n "$message" ]]; then
    dot_hook_log "  Tree-sitter: $message"
  fi
  return "$rc"
}

merge() {
  # The public literal probe is the only presence check this hook needs, so
  # it loads nothing from the base client's compat.sh.
  dot_tool_present nvim || return 0
  # Termux owns Neovim through its native package path. Running Lazy's
  # unattended desktop/server update during Android bootstrap is not portable.
  dot_hook_platform_match android && return 0
  local root="$HOME/.local/share/neovim"
  local config="$HOME/.config/nvim/init.lua" data lazy lock nvim_rc
  local treesitter previous locked_at stamp started inputs
  _nvim_version_publish "$root" ||
    dot_hook_warn "the installed version could not be made ready"
  command -v pgrep >/dev/null 2>&1 || return 0
  if ! _nvim_idle; then
    [[ ! -d "$root/versions" ]] || _nvim_approval "$root/versions" || :
    [[ ! -L "$root/versions/next" || -s "$HOME/.config/nvim/keep-version" ]] ||
      dot_hook_log "  Neovim: $(readlink "$root/versions/next") starts after an update while no editor is open"
    return 0
  fi
  # Now, so that this version updates its plugins and parsers below.
  _nvim_version_use "$root" ||
    dot_hook_warn "the installed version could not be made ready"
  # Below, this update starts it, too.
  [[ ! -d "$root/versions" ]] || _nvim_approval "$root/versions" || return 0
  [[ -r "$config" ]] || return 0

  # Match Neovim's stdpath defaults while rejecting relative XDG values.
  data="${XDG_DATA_HOME:-}"
  [[ "$data" = /* ]] || data="$HOME/.local/share"
  lazy="$data/nvim/lazy/lazy.nvim"
  [[ -d "$lazy" ]] || return 0
  # Shdeps installs from a local folder where GitHub is out of reach. Plugins and
  # parsers come from GitHub as well, so each request would fail or hang.
  [[ -z "${SHDEPS_RELEASE_DIR:-}" ]] || return 0
  stamp="$lazy.updated"
  ! _nvim_update_is_recent "$stamp" "${config%/*}" "${lazy%/*}" || return 0
  lock="$lazy.update.lock"
  _nvim_lazy_lock_acquire "$lock" || return 0
  locked_at=$SECONDS

  # Recheck after acquiring the lock. A Neovim that starts in the interval
  # above blocks in config.lazy-update-lock, and this probe then defers.
  if ! _nvim_idle; then
    _nvim_lazy_lock_release
    trap - EXIT HUP INT QUIT TERM
    return 0
  fi

  dot_hook_log "  Neovim"
  # A run that fails or is killed must not leave an older record behind.
  rm -rf "$stamp" "$stamp".tmp.*
  started=$(date +%s) || started=""
  # Neovim rewrites its two state files, lazy-lock.json and lazyvim.json, itself.
  inputs=$(_nvim_update_inputs "${config%/*}" ! -name 'lazy*.json') || inputs=""
  treesitter="$data/nvim/lazy/nvim-treesitter"
  previous=$(git -C "$treesitter" rev-parse HEAD 2>/dev/null) || previous=""
  nvim_rc=0
  NVIM_LAUNCHER_FORCE_NEW=1 NVIM_LAZY_UPDATE=1 nvim --headless \
    --cmd 'lua vim.g.disable_session_restore = true' \
    "+$_NVIM_UPDATE_PLUGINS" \
    '+qa' || nvim_rc=$?
  _nvim_treesitter_sync "$treesitter" "$data/nvim/site" "$previous" "$locked_at" || nvim_rc=$?
  # Neovim may have read a file before somebody changed it during the update.
  if [[ "$nvim_rc" -eq 0 && "$_nvim_treesitter_done" -eq 1 && -n "$started" && -n "$inputs" &&
    "$inputs" == "$(_nvim_update_inputs "${config%/*}" ! -name 'lazy*.json')" ]]; then
    _nvim_update_record "$stamp" "${config%/*}" "${lazy%/*}" "$started"
  fi
  _nvim_lazy_lock_release
  trap - EXIT HUP INT QUIT TERM
  return "$nvim_rc"
}
