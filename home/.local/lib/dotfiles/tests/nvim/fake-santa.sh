# shellcheck shell=bash
# Stands in for santa.sh of the base repository, which CI does not have. A window is a
# line in $SANTA_WINDOWS, and $HOME/window-NAME is the note about one.
_SANTA_REFUSED=''
_santa_open_window() {
  [[ -n "$_SANTA_REFUSED" && -n "${SANTA_WINDOWS:-}" ]] || return 1
  echo "$1 $_SANTA_REFUSED" >>"$SANTA_WINDOWS"
}
_santa_window_opened() {
  REPLY=0
  [[ -e "$HOME/window-$1" ]] || return 0
  rm "$HOME/window-$1"
  REPLY=1
}
_santa_advice() {
  REPLY='run dot update in a terminal'
  [[ "$1" != 1 ]] || REPLY='approve it in the window'
}
