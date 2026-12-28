#!/usr/bin/env bash
# clean-env.sh — run a test with a short list of variables and nothing else.
#
# A test that inherits the environment of whoever runs it can see that person's
# credentials, and a fixture that logs what it receives then prints them. So
# nothing is inherited unless it is named here.
#
#   . "$(dirname "$0")/nvim/clean-env.sh" || exit 1   first command of a suite
#
# A suite is started again through `env -i` because unsetting is not enough:
# exported functions, variables with names that Bash cannot address and
# /proc/PID/environ would keep their values. `exec` keeps the process ID, so
# TEST_ENV_CLEAN_PID proves that this very process was started clean, and the
# mark of a parent never counts.
#
# HOME names a directory that can hold a login, and a live account. So no suite
# keeps it, see the end of this file.
#
# To let a test switch through, add its exact name. Never add a prefix: a new
# setting that names a credential would come with it. Keep this file compatible
# with Bash 3.2.

_clean_env_names=(
  # Shell, user and language. SHLVL must stay: without it Bash can take a
  # child for a remote login and load ~/.bashrc, which sets everything again.
  CDPATH COLORTERM HOME LANG LANGUAGE LC_ALL LC_COLLATE LC_CTYPE LC_MESSAGES
  LC_MONETARY LC_NUMERIC LC_TIME LOCALE_ARCHIVE LOCPATH LOGNAME NO_COLOR PATH
  SHELL SHLVL TERM TMPDIR TZ USER
  # Where a tool manager keeps the programs behind its shims.
  ASDF_DATA_DIR MISE_DATA_DIR VOLTA_HOME
  # Platform.
  ANDROID_DATA ANDROID_ROOT DEVELOPER_DIR PREFIX SDKROOT TERMUX_VERSION
  TERMUX_EXEC__PROC_SELF_EXE WSL_DISTRO_NAME WSL_INTEROP
  # Continuous integration.
  CI GITHUB_ACTIONS RUNNER_OS RUNNER_TEMP
  # What `dot test` and its caller give a suite, much of it to keep live
  # services out.
  BROWSER DBUS_SESSION_BUS_ADDRESS DOT_RUN_BOUNDED DOT_TEST DOT_TEST_DOT_ROOT
  DOT_TEST_HOST_HOME DOT_TEST_JOBS DOT_TEST_NO_COLOR DOT_TEST_PARALLEL
  DOT_TEST_REPORTER DOT_TEST_RESULT_FILE DOT_TEST_SOURCE_HOME DOT_TEST_STYLE
  DOT_TEST_SYSTEM_GIT DOT_TEST_SYSTEM_TMPDIR DOT_TEST_TIMEOUT
  HERDR_CLIENT_SOCKET_PATH HERDR_SOCKET_PATH MISE_CACHE_DIR MISE_STATE_DIR
  TMUX_TMPDIR XDG_CACHE_HOME XDG_CONFIG_HOME XDG_DATA_HOME XDG_RUNTIME_DIR
  XDG_STATE_HOME
  # How `dot test` finds the processes of a suite: markers and descriptor
  # numbers. Without them a process that outlives its suite is not stopped.
  DOT_OWNED_SESSION_BOUNDARY_V1 DOT_OWNED_SESSION_CONTROL_FDS_V1
  DOT_OWNED_SESSION_LEASE_FDS_V1
  # What test/run adds, and the switches of these tests.
  NVIM_DOCTOR_CASE_DEADLINE NVIM_DOCTOR_PROBE_TIMEOUT
  NVIM_STARTUP_BUDGET_SECONDS NVIM_TEST_BIN NVIM_TEST_CACHE_HOME
  NVIM_TEST_DATA_HOME NVIM_TEST_GRAPH_INVENTORY NVIM_TEST_GRAPH_MARKER
  NVIM_TEST_REUSE NVIM_TEST_STATE_HOME SSH_CONNECTION
  # The way to GitHub, from which nvim-test clones the plugins.
  ALL_PROXY HTTP_PROXY HTTPS_PROXY NO_PROXY all_proxy http_proxy https_proxy
  no_proxy
)

# Collects the arguments of `env -i` in _clean_env: `NAME=value`, then what the
# test starts through.
_clean_env_collect() {
  local exported name preload temporary=${TMPDIR:-/tmp}

  exported=$'\n'$(compgen -e)$'\n' || return
  _clean_env=("TEST_ENV_CLEAN_PID=$$")
  for name in "${_clean_env_names[@]}"; do
    case "$name" in
      *TOKEN* | *KEY* | *SECRET* | *CREDENTIAL* | *PASS* | *AUTH* | *_PAT | *NETRC*)
        printf 'clean-env.sh: %s looks like a credential\n' "$name" >&2
        return 1
        ;;
    esac
    [[ "$exported" == *$'\n'"$name"$'\n'* ]] || continue
    # `dot test` gives each suite folders of its own by these, in its temporary
    # one. From a shell, they can name those of its user.
    [[ $name != XDG_* || ${!name} == "${temporary%/}"/* ]] || continue
    case "$name" in
      # The address of a proxy can hold a user name and a password.
      *_PROXY | *_proxy) [[ "${!name}" != *@* ]] || continue ;;
    esac
    _clean_env[${#_clean_env[@]}]="$name=${!name}"
  done
  # Termux starts programs through this library. Keep it, but no other preload.
  for preload in $(printf '%s' "${LD_PRELOAD:-}" | tr ':' ' '); do
    case "$preload" in
      /*/libtermux-exec*.so)
        _clean_env[${#_clean_env[@]}]="LD_PRELOAD=$preload"
        break
        ;;
    esac
  done
  # A test cannot become root. Where sudo asks for no password, a stand-in for it
  # that a test forgot, or that a program does not use, would otherwise change the
  # machine of whoever runs the tests. Linux only, by setpriv. Try it first: a
  # refusal must not keep a test from starting. For root, nothing changes.
  if ((EUID != 0)) && setpriv --no-new-privs env >/dev/null 2>&1; then
    _clean_env+=(setpriv --no-new-privs)
  fi
}

if [[ "${TEST_ENV_CLEAN_PID:-}" != "$$" ]]; then
  # The options of `bash -eux SUITE` belong to the suite.
  _clean_env_options=$-
  _clean_env_options=${_clean_env_options//[!eux]/}
  # A trace would print the address of a proxy, with its login.
  { set +x; } 2>/dev/null
  _clean_env_collect || exit 1
  # A suite loads its files from beside itself, also after it has changed the
  # directory. So a relative path would end here with files that are missing.
  _clean_env_suite=$0
  [[ $0 == /* || ! -f $PWD/$0 ]] || _clean_env_suite=$PWD/$0
  exec env -i "${_clean_env[@]}" "$BASH" \
    ${_clean_env_options:+"-$_clean_env_options"} "$_clean_env_suite" "$@" || exit
fi
unset TEST_ENV_CLEAN_PID _clean_env _clean_env_names
unset -f _clean_env_collect

# No suite works in the HOME of its caller, by `dot test` or by hand. When each
# suite left that HOME by itself, one that had lost its setup file went on there,
# and wrote its fixtures into a live account. So from its first command on, a
# suite has a HOME below which nothing can exist, and helpers.sh replaces it with
# an empty folder. A suite reads the caller's files through these two, as `dot
# test` names them: the tree with the sources, and the home with what is installed.
export DOT_TEST_SOURCE_HOME="${DOT_TEST_SOURCE_HOME:-${HOME:-}}"
export DOT_TEST_HOST_HOME="${DOT_TEST_HOST_HOME:-${HOME:-}}"
export HOME=/dev/null
# Nor does it stay in the directory of its caller, which can be that HOME: a
# fixture path that is empty by mistake means the current directory. Without
# OLDPWD, a `cd -` does not lead back there either.
cd / || exit 1
unset OLDPWD
