# shellcheck shell=bash

# Neovim is launcher-owned in dotfiles: ~/.local/bin/nvim is not the editor
# binary, it is the tmux-aware wrapper that decides whether a simple file open
# should reuse an existing Neovim pane before delegating to the real editor.
#
# That makes Neovim a special shdeps case, like Git. A normal pkg dep links its
# command directly into SHDEPS_BIN_DIR, which would overwrite or compete with the
# launcher path. This hook keeps that public path reserved for dotfiles.
#
# It installs the version that neovim-build.lock names, up as well as
# down, into a folder of its own:
#
#   $(shdeps_install_dir)/neovim/versions/VERSION
#
# It never touches the folder of another version, from which an editor may run.
# The merge hook nvim.sh decides when the launcher starts the new one. Where a Mac
# refuses it until the user approves it, Homebrew's Neovim is the one that starts.
# Termux brings its own version, and the hook links it at the fixed place
#
#   $(shdeps_install_dir)/neovim/neovim/bin/nvim

# shellcheck source=start.sh
. "${BASH_SOURCE[0]%/*}/start.sh" || return

_NEOVIM_LOCK=${BASH_SOURCE[0]%/*}/neovim-build.lock

_neovim_real_bin() {
  printf '%s/neovim/neovim/bin/nvim\n' "$(shdeps_install_dir)"
}

# Set NEOVIM_VERSIONS to the folder of the versions, NEOVIM_PIN to the version of
# the lock file, and NEOVIM_FILE and NEOVIM_SHA to the build for this machine.
_neovim_pin() {
  local tag extra system=linux
  [[ "$OSTYPE" != darwin* ]] || system=macos
  NEOVIM_VERSIONS=$(shdeps_install_dir)/neovim/versions
  IFS=' ' read -r NEOVIM_PIN _ tag extra <"$_NEOVIM_LOCK" || return 1
  [[ "$NEOVIM_PIN" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ && "$tag" == "$NEOVIM_PIN" && -z "$extra" ]] || return 1
  case "$(uname -m)" in
    x86_64 | amd64) system+=-x86_64 ;;
    aarch64 | arm64) system+=-arm64 ;;
    *) return 1 ;;
  esac
  NEOVIM_FILE=nvim-$system.tar.gz
  NEOVIM_SHA=$(awk -v build="$system" '$1 == build && NF == 2 { print $2 }' "$_NEOVIM_LOCK") || return 1
  [[ "$NEOVIM_SHA" =~ ^[0-9a-f]{64}$ ]]
}

# With SHDEPS_RELEASE_DIR, Shdeps takes releases from a local folder instead of
# GitHub, for a machine without internet access, and so does this hook. Set REPLY
# to the place of the pinned build there, or fail when Shdeps downloads.
_neovim_folder_file() {
  [[ -n "${SHDEPS_RELEASE_DIR:-}" ]] || return 1
  REPLY=${SHDEPS_RELEASE_DIR%/}/neovim/neovim/$NEOVIM_PIN/$NEOVIM_FILE
}

# Set REPLY to the program that the launcher starts without `keep-version`. One about
# which Santa gives no answer counts: it is in use.
_neovim_started() {
  local rc
  for REPLY in "$NEOVIM_VERSIONS/current/bin/nvim" "$(_neovim_real_bin)"; do
    rc=0
    _neovim_runs "$REPLY" || rc=$?
    ((rc != 0 && rc != 3)) || return 0
  done
  return 1
}

_neovim_termux_bin() {
  # Termux owns its Android/Bionic package prefix. Keep the public launcher in
  # dotfiles while linking the package-managed binary behind it.
  local prefix=${PREFIX:-}
  local bin
  [[ -n "$prefix" ]] || return 1
  bin="$prefix/bin/nvim"
  [[ -x "$bin" && ! -d "$bin" ]] || return 1
  printf '%s\n' "$bin"
}

# Say why the pinned build was not installed: $1. With $2, the file itself is the
# reason, and the next updates, one every half hour, do not download it again soon.
_neovim_give_up() {
  shdeps_warn "  Neovim: $NEOVIM_PIN $1"
  [[ -z "${2:-}" ]] || printf '%s\n' "$NEOVIM_PIN $NEOVIM_SHA" "$1" >"$NEOVIM_VERSIONS/.failed"
  return 1
}

# Install the pinned build beside the other versions. Whatever fails here leaves
# those as they are, and says so in one line. In a subshell for its trap.
_neovim_install_pinned() (
  allowed=0
  if ! _neovim_pin; then
    shdeps_warn "  Neovim: neovim-build.lock names no build for this machine"
    return 1
  fi
  # It can be here already and wait. Shdeps still asks for it when nothing else starts,
  # or with --reinstall.
  _neovim_allowed "$NEOVIM_VERSIONS/$NEOVIM_PIN/bin/nvim" || allowed=$?
  if ((allowed)); then
    _neovim_started || _neovim_wait "$allowed"
    return
  fi
  if [[ -z "${SHDEPS_RELEASE_DIR:-}" && -n "$(find "$NEOVIM_VERSIONS/.failed" -mmin -360 2>/dev/null)" ]]; then
    { read -r failed && read -r reason; } <"$NEOVIM_VERSIONS/.failed"
    if [[ "$failed" == "$NEOVIM_PIN $NEOVIM_SHA" ]]; then
      _neovim_give_up "$reason; the next download is 6 hours after the last"
      return
    fi
  fi
  # Updates run one at a time, so a leftover with this name is from a killed one.
  staged=$NEOVIM_VERSIONS/.download
  if ! { rm -rf "$staged" && mkdir -p "$staged/new"; } 2>/dev/null; then
    _neovim_give_up "was not installed: $NEOVIM_VERSIONS cannot be written"
    return
  fi
  trap 'rm -rf "$staged"' EXIT
  if _neovim_folder_file; then
    if ! cp "$REPLY" "$staged/$NEOVIM_FILE" 2>/dev/null; then
      _neovim_give_up "is not in the release folder"
      return
    fi
  elif ! error=$(curl --proto '=https' --proto-redir '=https' --fail --location --silent --show-error \
    --connect-timeout 10 --speed-limit 1024 --speed-time 30 --max-time 240 --output "$staged/$NEOVIM_FILE" \
    "https://github.com/neovim/neovim/releases/download/$NEOVIM_PIN/$NEOVIM_FILE" 2>&1); then
    _neovim_give_up "could not be downloaded: ${error##*$'\n'}"
    return
  fi
  if [[ "$(_neovim_sha256 "$staged/$NEOVIM_FILE")" != "$NEOVIM_SHA" ]]; then
    _neovim_give_up "was not installed: its checksum is not the one in neovim-build.lock" for-now
    return
  fi
  # -o: as root, too, the files belong to who installs them.
  if ! tar -xzo -f "$staged/$NEOVIM_FILE" -C "$staged/new" --strip-components=1 2>/dev/null; then
    _neovim_give_up "could not be unpacked; is the disk full?"
    return
  fi
  # One that may not start stays here until it is approved. The merge hook says so.
  _neovim_runs "$staged/new/bin/nvim" "$NEOVIM_PIN" || allowed=$?
  if ((allowed == 1)); then
    _neovim_give_up "was not installed: it does not start on this machine" for-now
    return
  fi
  # A folder of this version that is there is damaged, or `exists` had found it.
  if [[ -e "$NEOVIM_VERSIONS/$NEOVIM_PIN" ]]; then
    _neovim_rename "$NEOVIM_VERSIONS/$NEOVIM_PIN" "$staged/damaged" 2>/dev/null || :
  fi
  if ! _neovim_rename "$staged/new" "$NEOVIM_VERSIONS/$NEOVIM_PIN" 2>/dev/null; then
    _neovim_give_up "was not installed: $NEOVIM_VERSIONS cannot be written"
    return
  fi
  _neovim_started && return
  # The first Neovim of a host has nothing to wait for.
  if ((allowed)); then
    _neovim_wait "$allowed"
  else
    ln -sfn "$NEOVIM_PIN" "$NEOVIM_VERSIONS/current"
  fi
)

# The pinned build is here and may not start, for reason $1 of _neovim_allowed, and
# nothing else does.
_neovim_wait() {
  if (($1 == 3)); then
    _neovim_give_up "waits: Santa did not say whether it may start"
  else
    _neovim_use_homebrew || _neovim_give_up "waits for its approval, and Homebrew has no Neovim that starts"
  fi
}

# Let the launcher start Homebrew's Neovim, on a Mac that refuses the pinned one and has
# no other.
_neovim_use_homebrew() {
  local prefix
  brew list neovim >/dev/null 2>&1 || shdeps_pkg_install_for_mgr brew:neovim || return 1
  prefix=$(brew --prefix neovim 2>/dev/null) && _neovim_runs "$prefix/bin/nvim" || return 1
  mkdir -p "$NEOVIM_VERSIONS/homebrew/bin" &&
    ln -sf "$prefix/bin/nvim" "$NEOVIM_VERSIONS/homebrew/bin/nvim" &&
    ln -sfn homebrew "$NEOVIM_VERSIONS/current"
}

exists() {
  local rc=0
  if shdeps_platform_match android; then
    _neovim_runs "$(_neovim_real_bin)"
    return
  fi
  _neovim_pin || return 1
  _neovim_runs "$NEOVIM_VERSIONS/$NEOVIM_PIN/bin/nvim" "$NEOVIM_PIN" || rc=$?
  case $rc in
    0 | 3) return 0 ;;
    # It is here and waits for its approval. Another download would not change that.
    2) _neovim_started && return 0 ;;
  esac
  # Whoever filled the folder left Neovim out, so the version that is here stays.
  _neovim_folder_file && [[ ! -e "$REPLY" ]] && _neovim_started
}

version() {
  local rc=0
  if shdeps_platform_match android; then
    REPLY=$(_neovim_real_bin)
    _neovim_runs "$REPLY" || return 1
  else
    _neovim_pin && _neovim_runs "$NEOVIM_VERSIONS/$NEOVIM_PIN/bin/nvim" "$NEOVIM_PIN" || rc=$?
    if ((rc == 0 || rc == 3)); then
      # It is installed, even if the launcher starts it only after a later update.
      printf '%s\n' "$NEOVIM_PIN"
      return 0
    fi
    _neovim_started && _neovim_allowed "$REPLY" || return 1
  fi
  "$REPLY" --version 2>/dev/null | awk 'NR == 1 { print $2; exit }'
}

install() {
  local target termux_bin
  if ! shdeps_platform_match android; then
    _neovim_install_pinned
    return
  fi
  target=$(_neovim_real_bin)
  mkdir -p "$(dirname "$target")" || return 1
  shdeps_pkg_install_for_mgr apt:neovim || return 1
  termux_bin=$(_neovim_termux_bin) || return 1
  ln -sf "$termux_bin" "$target"
}

uninstall() {
  # Only remove the private real-binary tree and its versions. The public
  # ~/.local/bin/nvim launcher belongs to dotfiles and must survive dependency
  # cleanup.
  rm -rf "$(shdeps_install_dir)/neovim/neovim" "$(shdeps_install_dir)/neovim/versions"
}
