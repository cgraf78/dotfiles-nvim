# shellcheck shell=bash
# What the install hook beside this file, the merge hook nvim.sh, and the health check
# need to know about a Neovim: whether it may start, and which one the launcher starts.

# Whether program $1 may start. A Mac can refuse one until its user approves it, and
# starting it then opens a dialog in the middle of somebody's work. So ask Santa, which
# decides that. Return 2 when it refuses, and 3 when it gives no answer. Only a clear yes
# may start a program, but only a clear no may take one away: a Santa that is busy must
# not change what the user has.
_neovim_allowed() {
  local santactl decision limit=()
  # Homebrew's is a link to a place that Santa allows, and this can be called through one.
  [[ "$OSTYPE" == darwin* && -x "$1" && ! -L "$1" ]] || return 0
  santactl=$(command -v santactl) || santactl=/usr/local/bin/santactl
  [[ -x "$santactl" ]] || return 0
  # It takes 0.3 seconds. Perl is a time limit for a Santa that hangs.
  # shellcheck disable=SC2016 # Perl expands it.
  [[ ! -x /usr/bin/perl ]] || limit=(/usr/bin/perl -e 'alarm 10; exec @ARGV')
  decision=$(${limit[@]+"${limit[@]}"} "$santactl" fileinfo --key 'Expected Decision' "$1" 2>/dev/null) || :
  case "$decision" in
    Allowed*) ;;
    Blocked*) return 2 ;;
    *) return 3 ;;
  esac
}

# Whether program $1 starts, as version $2 if given. Executability alone is not
# enough: a link can point to a package that is gone, and a build can be too new
# for the system. Return 2 or 3 as _neovim_allowed does, without starting it.
_neovim_runs() {
  local reported
  [[ -x "$1" && ! -d "$1" ]] || return 1
  _neovim_allowed "$1" || return
  reported=$("$1" --version 2>/dev/null) || return 1
  [[ -z "${2:-}" || "${reported%%$'\n'*}" == "NVIM $2" ]]
}

# Print the version in FOLDER that the launcher starts, by the rules of ~/.local/bin/nvim.
_neovim_launched() {
  local kept="" version
  { read -r kept <"$HOME/.config/nvim/keep-version"; } 2>/dev/null || :
  [[ "$kept" == [v0-9]* || "$kept" == homebrew ]] || kept=""
  for version in "$kept" "v$kept" current; do
    if [[ -n "$version" && -x "$1/$version/bin/nvim" ]]; then
      printf '%s\n' "$version"
      return
    fi
  done
}

# Whether `nvim` may start, for a program that starts it by itself. dotfiles-dev uses
# this, too.
_neovim_may_launch() {
  local versions=$HOME/.local/share/neovim/versions
  [[ "$OSTYPE" == darwin* && -d "$versions" ]] || return 0
  _neovim_allowed "$versions/$(_neovim_launched "$versions")/bin/nvim"
}

# Print the checksum of file $1.
_neovim_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum <"$1"
  else
    shasum -a 256 <"$1"
  fi | awk '{ print $1 }'
}

# Rename $1 to $2, also when that is a link to a folder.
_neovim_rename() {
  if [[ "$OSTYPE" == darwin* ]]; then
    mv -fh "$1" "$2"
  else
    mv -fT "$1" "$2"
  fi
}
