#!/usr/bin/env bash
# The runner's timer: a systemd user timer that runs a copy of origin/main's runner
# (scripts/agent-run.sh) every 15 minutes on the user's machine.
#
#   scripts/agent-timer.sh check      # check what install needs; write no unit and no copy
#   scripts/agent-timer.sh install    # copy origin/main's runner, write the units, start the timer
#   scripts/agent-timer.sh status     # the timer, its last run, the copy, the units, and the log
#   scripts/agent-timer.sh uninstall  # stop the timer, and remove the units and the copy
#
# The copy is origin/main's scripts/ and .agents/, taken with git archive after a fetch, so the
# checkout's branch and its local changes don't matter, and nothing comes from the runner's
# clone, which the agent edits. The units are rendered from the copy's own templates
# (scripts/agent-timer/), so they come from origin/main too. The whole design is "The timer" in
# docs/features/0007-agent-runner.md.
#
# Exit codes: 0 done, 1 failed or stopped (the message says why), 2 usage.
set -euo pipefail

# Git's own variables, set when this runs from a git hook, would point git at another repo.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_PREFIX

UNIT=jd-cookie-agent
# The placeholders the templates may use, {{NAME}}.
PLACEHOLDERS='BIN PATH XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME GH_CONFIG_DIR'

self_dir=$(cd "$(dirname "$0")" && pwd)
checkout=$(cd "$self_dir/.." && pwd)

# The runner's folders: each XDG folder is the shell's value, or its default under $HOME, as the
# runner reads them. The service gets the same values in its Environment= lines.
config_home=${XDG_CONFIG_HOME:-$HOME/.config}
data_home=${XDG_DATA_HOME:-$HOME/.local/share}
state_home=${XDG_STATE_HOME:-$HOME/.local/state}
# gh's folder, which the runner hides from the agent: the service gets the shell's, as a run by
# hand would use it.
gh_config=${GH_CONFIG_DIR:-$config_home/gh}
data=$data_home/$UNIT
bin=$data/bin
staging=$data/bin.new
old=$data/bin.old
state=$state_home/$UNIT
units_dir=   # the folder the user manager reads units from: set by path_checks
manager_env= # the user manager's environment (systemctl --user show-environment): set by path_checks
commit=      # origin/main's commit: set by fetch_main

AFTER_SWAP="The copy is updated, but the units may not be: fix the cause, then run install again"

say() { printf '%s\n' "$*"; }
die() { printf 'agent-timer: %s\n' "$*" >&2; exit 1; }
usage() {
  echo "usage: scripts/agent-timer.sh check|install|status|uninstall" >&2
  exit 2
}

# esc <value>: the value as systemd reads it inside Environment="NAME=value": a backslash and a
# double quote escaped with a backslash, and % written %%.
esc() { printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/%/%%/g'; }

# render <template> <out>: fills in the placeholders. One pass, so a value that holds "{{" is
# written as it is. An unknown placeholder fails: the template is newer than this script.
render() {
  R_BIN=$bin R_PATH=$(esc "$PATH") R_XDG_CONFIG_HOME=$(esc "$config_home") \
    R_XDG_DATA_HOME=$(esc "$data_home") R_XDG_STATE_HOME=$(esc "$state_home") \
    R_GH_CONFIG_DIR=$(esc "$gh_config") \
    awk -v known="$PLACEHOLDERS" '
      BEGIN { n = split(known, k, " "); for (i = 1; i <= n; i++) ok[k[i]] = 1 }
      {
        line = $0; out = ""
        while ((j = index(line, "{{")) > 0) {
          out = out substr(line, 1, j - 1); line = substr(line, j + 2)
          e = index(line, "}}")
          name = e ? substr(line, 1, e - 1) : ""
          if (!(name in ok)) { printf "unknown placeholder {{%s}} in %s, line %d\n", name, FILENAME, FNR > "/dev/stderr"; bad = 1; exit }
          out = out ENVIRON["R_" name]; line = substr(line, e + 2)
        }
        print out line
      }
      END { exit bad }' "$1" >"$2"
}

# The three XDG lines of the service, as install writes them from this shell's values. Kept in
# the template's order and format.
folder_lines() {
  printf 'Environment="XDG_CONFIG_HOME=%s"\n' "$(esc "$config_home")"
  printf 'Environment="XDG_DATA_HOME=%s"\n' "$(esc "$data_home")"
  printf 'Environment="XDG_STATE_HOME=%s"\n' "$(esc "$state_home")"
}

# path_checks plain|any: what every subcommand needs before it takes a lock. The XDG folders,
# where set, are absolute; no value has a line break; systemctl is there; and XDG_RUNTIME_DIR is
# set and is the user manager's, whose services the timer runs, so the locks taken here are the
# ones the timer's runs take. With "plain", also that the copy's path can go in ExecStart=.
# Prints ok: and FAIL: lines; sets units_dir.
path_checks() {
  local bad=0 n v
  for n in XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME; do
    v=${!n:-}
    if [ -n "$v" ] && [ "${v:0:1}" != / ]; then
      echo "FAIL: $n must be an absolute path: $v"; bad=1
    fi
  done
  for v in "$PATH" "$config_home" "$data_home" "$state_home" "$gh_config"; do
    case $v in *$'\n'*) echo "FAIL: PATH, an XDG folder, or GH_CONFIG_DIR has a line break, which a unit can't hold"; bad=1; break ;; esac
  done
  if [ "$1" = plain ]; then
    # ExecStart= splits on spaces and expands % and $, by other rules than Environment=.
    if [[ $bin =~ ^/[A-Za-z0-9/._-]+$ ]]; then
      echo "ok: the copy's path can go in the unit: $bin"
    else
      echo "FAIL: the data folder's path has characters the unit can't hold: $bin"; bad=1
    fi
  fi
  if ! command -v systemctl >/dev/null; then
    echo "FAIL: systemctl isn't on PATH"; return 1
  fi
  if [ -z "${XDG_RUNTIME_DIR:-}" ]; then
    echo "FAIL: XDG_RUNTIME_DIR isn't set: run this from a login session"; return 1
  fi
  if ! manager_env=$(systemctl --user show-environment 2>&1); then
    echo "FAIL: couldn't read the user manager's environment (systemctl --user show-environment): $manager_env"; return 1
  fi
  v=$(sed -n 's/^XDG_RUNTIME_DIR=//p' <<<"$manager_env")
  if [ "$v" = "$XDG_RUNTIME_DIR" ]; then
    echo "ok: XDG_RUNTIME_DIR is the user manager's: $v"
  else
    echo "FAIL: XDG_RUNTIME_DIR is $XDG_RUNTIME_DIR here but ${v:-not set} for the user manager, whose services the timer runs: the locks wouldn't be the same"
    bad=1
  fi
  # The manager's XDG_CONFIG_HOME, not the shell's: the manager is already running.
  v=$(sed -n 's/^XDG_CONFIG_HOME=//p' <<<"$manager_env")
  units_dir=${v:-$HOME/.config}/systemd/user
  return "$bad"
}

# pre <plain|any>: path_checks, quietly; on a failure, its FAIL lines and exit 1.
pre() {
  if ! path_checks "$1" >"$work/pre"; then
    sed -n 's/^FAIL: /agent-timer: /p' "$work/pre" >&2
    exit 1
  fi
}

# other_checks: the rest of what install needs, besides the copy's own check.
other_checks() {
  local bad=0 c up who
  for c in git tar flock; do
    if command -v "$c" >/dev/null; then echo "ok: $c is on PATH"; else echo "FAIL: $c isn't on PATH"; bad=1; fi
  done
  if [ -n "$units_dir" ]; then
    up=$(systemctl --user show -p UnitPath --value 2>/dev/null) || up=
    if tr ' ' '\n' <<<"$up" | grep -qxF -- "$units_dir"; then
      echo "ok: the user manager reads units from $units_dir"
    else
      echo "FAIL: the units folder $units_dir isn't in the user manager's UnitPath: ${up:-none}"; bad=1
    fi
  fi
  who=${USER:-$(id -un)}
  if [ "$(loginctl show-user "$who" -p Linger 2>/dev/null)" = Linger=yes ]; then
    echo "ok: linger is on: the timer runs while you're logged out, and after a reboot"
  else
    echo "warning: linger is off: the timer runs only while you're logged in. To change that: sudo loginctl enable-linger $who"
  fi
  return "$bad"
}

# service_folder <file> <name> <default>: the value the service gets for one of the XDG folders.
# Its last Environment= line that sets it wins, quoted (Environment="NAME=value", as install
# writes it) or not; without one, the user manager's value, or else the default. Returns 2 when it
# can't tell: a line that sets several variables, or an EnvironmentFile=.
service_folder() {
  local f=$1 n=$2 v='' set=no line b=$'\001'
  ! grep -qE '^[[:space:]]*EnvironmentFile=' "$f" || return 2
  while IFS= read -r line; do
    line=${line#*Environment=}
    case $line in
      \""$n"=*\") v=${line#\""$n"=}; v=${v%\"}; v=${v//\\\\/$b}; v=${v//\\\"/\"}; v=${v//$b/\\} ;;
      "$n="*) v=${line#"$n="} ;;
      *) return 2 ;;
    esac
    case $v in *[[:space:]\"]*) [ "${line:0:1}" = '"' ] || return 2 ;; esac
    v=${v//%%/%}
    set=yes
  done < <(grep -E "^[[:space:]]*Environment=.*[\" ]?$n=" "$f" || true)
  if [ "$set" = no ]; then
    v=$(sed -n "s/^$n=//p" <<<"$manager_env")
    v=${v:-$3}
  fi
  printf '%s\n' "$v"
}

# same_folders: stops if the installed service runs with other XDG folders than this shell's:
# status would read another copy and other logs, uninstall would remove another copy, and install
# would leave the old one behind. It never takes a path from the unit file to use: the agent can
# write that file.
same_folders() {
  local f=$units_dir/$UNIT.service n mine got def
  [ -f "$f" ] || return 0
  for n in XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME; do
    case $n in
      XDG_CONFIG_HOME) mine=$config_home; def=$HOME/.config ;;
      XDG_DATA_HOME) mine=$data_home; def=$HOME/.local/share ;;
      XDG_STATE_HOME) mine=$state_home; def=$HOME/.local/state ;;
    esac
    if ! got=$(service_folder "$f" "$n" "$def"); then
      die "can't tell which folders the installed service uses ($f has an EnvironmentFile= line, or a line that sets several variables, which install never writes): remove that line, or the file, then run this again"
    fi
    [ "$got" = "$mine" ] ||
      die "the timer was installed with other folders: $n=$got for the service, $mine here: run this with the same XDG_CONFIG_HOME, XDG_DATA_HOME, and XDG_STATE_HOME, or uninstall with them first"
  done
}

# The locks, on their own file descriptors: 8, the timer's own, held by install and uninstall
# until they exit; 9, the runner's, which a run takes too.
lock_timer() {
  exec 8>"$XDG_RUNTIME_DIR/$UNIT-timer.lock" || die "couldn't open $XDG_RUNTIME_DIR/$UNIT-timer.lock"
  flock -n 8 || die "Another install or uninstall is going."
}
lock_runner() { # lock_runner <message if a run holds it>
  exec 9>"$XDG_RUNTIME_DIR/$UNIT.lock" || die "couldn't open $XDG_RUNTIME_DIR/$UNIT.lock"
  flock -n 9 || die "$1"
}

# Commands that could leave a process behind (git's automatic maintenance) run with both lock
# descriptors closed, so nothing holds a lock after it's released.
fetch_main() {
  git -C "$checkout" -c gc.auto=0 -c maintenance.auto=false fetch -q origin '+refs/heads/main:refs/remotes/origin/main' 8>&- 9>&- || return 1
  commit=$(git -C "$checkout" rev-parse --verify -q 'refs/remotes/origin/main^{commit}' 8>&- 9>&-)
}
# extract <commit> <folder>: the commit's scripts/ and .agents/, with the archive's modes (-p),
# not the umask's, so two extractions compare equal.
extract() {
  git -C "$checkout" archive --format=tar "$1" scripts .agents 8>&- 9>&- | tar -x -p -C "$2"
}
# copy_check <folder>: the copy's own setup check, which sees the files beside the copy.
copy_check() {
  echo "the copy's setup check (scripts/agent-run.sh check):"
  bash "$1/scripts/agent-run.sh" check 8>&- 9>&-
}
# render_units <copy> <out folder>: both units, from the copy's templates.
render_units() {
  local u
  mkdir -p "$2"
  for u in service timer; do
    render "$1/scripts/agent-timer/$UNIT.$u" "$2/$UNIT.$u" || return 1
  done
}

# listing <folder>: each path's type and mode, without the folder itself (its mode isn't from
# the archive) and without what install adds (commit.txt, units/).
listing() {
  (cd "$1" && find . -mindepth 1 \( -path ./commit.txt -o -path ./units \) -prune -o -printf '%P %y %m\n' | sort)
}
# same_copy <fresh extraction> <copy>: the same contents (diff -r ignores modes) and the same
# types and modes.
same_copy() {
  diff -r "$1/scripts" "$2/scripts" >/dev/null 2>&1 &&
    diff -r "$1/.agents" "$2/.agents" >/dev/null 2>&1 &&
    [ "$(listing "$1")" = "$(listing "$2")" ]
}

# ---- The subcommands -----------------------------------------------------------------------

cmd_check() {
  local bad=0
  path_checks plain || bad=1
  other_checks || bad=1
  if fetch_main; then
    echo "ok: fetched origin/main: $commit"
    mkdir -p "$work/copy"
    if extract "$commit" "$work/copy"; then
      copy_check "$work/copy" || bad=1
      if render_units "$work/copy" "$work/units"; then
        echo "ok: origin/main's unit templates render"
      else
        echo "FAIL: couldn't render origin/main's unit templates (above): run this from an up-to-date checkout"; bad=1
      fi
    else
      echo "FAIL: couldn't extract scripts/ and .agents/ from $commit"; bad=1
    fi
  else
    echo "FAIL: couldn't fetch origin"; bad=1
  fi
  if [ "$bad" -ne 0 ]; then
    echo "check: something failed (FAIL above)"
    return 1
  fi
  echo "check: everything install needs is there"
}

cmd_install() {
  local bad=0
  pre plain
  lock_timer
  same_folders
  lock_runner "A run is going: run install again when it ends (scripts/agent-timer.sh status shows it)."
  fetch_main || die "couldn't fetch origin"
  rm -rf "$staging"
  mkdir -p "$staging"
  if ! extract "$commit" "$staging"; then
    rm -rf "$staging"
    die "couldn't extract scripts/ and .agents/ from origin/main ($commit)"
  fi
  printf '%s\n' "$commit" >"$staging/commit.txt"
  other_checks || bad=1
  copy_check "$staging" || bad=1
  if [ "$bad" -ne 0 ]; then
    rm -rf "$staging"
    die "a check failed (FAIL above): nothing was installed"
  fi
  if ! render_units "$staging" "$staging/units"; then
    rm -rf "$staging"
    die "couldn't render the units from origin/main's templates: run install from an up-to-date checkout"
  fi
  rm -rf "$old"
  [ ! -e "$bin" ] || mv "$bin" "$old"
  mv "$staging" "$bin"
  rm -rf "$old"
  { mkdir -p "$units_dir" && cp "$bin/units/$UNIT.service" "$bin/units/$UNIT.timer" "$units_dir/"; } ||
    die "couldn't write the units to $units_dir. $AFTER_SWAP"
  systemctl --user daemon-reload || die "systemctl --user daemon-reload failed. $AFTER_SWAP"
  # The first run starts at once, and must find the runner's lock free.
  flock -u 9
  exec 9>&-
  systemctl --user enable --now "$UNIT.timer" || die "systemctl --user enable --now $UNIT.timer failed. $AFTER_SWAP"
  say "installed from $commit: the timer is on (scripts/agent-timer.sh status shows it)"
}

cmd_uninstall() {
  pre any
  lock_timer
  same_folders
  # disable on a unit that doesn't exist exits 1. Without the file, stop instead, which exits 0
  # for a unit that isn't loaded: a timer still loaded without its file stops now, not only at the
  # daemon-reload below.
  if [ -f "$units_dir/$UNIT.timer" ]; then
    systemctl --user disable --now "$UNIT.timer" || die "systemctl --user disable --now $UNIT.timer failed (see above)"
  else
    systemctl --user stop "$UNIT.timer" || die "systemctl --user stop $UNIT.timer failed (see above)"
  fi
  lock_runner "A run is going: the timer is stopped, but its units and the copy are left: run uninstall again when the run ends"
  # The link enable made, also when the timer's file was removed by hand and disable was skipped.
  rm -f "$units_dir/$UNIT.service" "$units_dir/$UNIT.timer" "$units_dir/timers.target.wants/$UNIT.timer"
  rm -rf "$bin" "$staging" "$old"
  systemctl --user daemon-reload || die "systemctl --user daemon-reload failed"
  say "uninstalled: the timer is stopped, and its units and the copy are removed. The runner's clone, logs, and run folders are left."
}

cmd_status() {
  local rc log last t s u p f same own=() other=() shadow=() paths
  pre any
  same_folders

  say "== The timer"
  systemctl --user list-timers --all "$UNIT.timer" --no-pager || true
  systemctl --user show "$UNIT.service" -p ActiveState -p Result -p ExecMainStatus || true
  rc=0
  flock -n -E 200 "$XDG_RUNTIME_DIR/$UNIT.lock" true 2>/dev/null || rc=$?
  case $rc in
    0) say "no run is going" ;;
    200) say "a run is going (the timer's, or one by hand)" ;;
    *) say "couldn't probe the lock $XDG_RUNTIME_DIR/$UNIT.lock" ;;
  esac

  say "== The copy"
  if [ -f "$bin/commit.txt" ]; then
    commit=$(cat "$bin/commit.txt")
  fi
  if [ -f "$bin/commit.txt" ] && ! [[ $commit =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]]; then
    # The agent can write bin/: a value that isn't a commit id never reaches git, where one that
    # starts with - would be an option.
    say "bin/commit.txt doesn't hold a commit id: the copy and the units can't be checked: run install"
  elif [ -f "$bin/commit.txt" ]; then
    say "installed from $commit"
    if log=$(git -C "$checkout" log --oneline "$commit..refs/remotes/origin/main" -- scripts .agents 2>/dev/null); then
      if [ -n "$log" ]; then
        say "origin/main has newer commits that change the runner:"
        say "$log"
        say "run install to update"
      else
        say "up to date with origin/main (as last fetched)"
      fi
    else
      say "couldn't compare $commit with origin/main in $checkout"
    fi
    mkdir -p "$work/copy"
    if extract "$commit" "$work/copy" 2>/dev/null; then
      if same_copy "$work/copy" "$bin"; then
        say "the copy matches $commit"
      else
        say "the copy differs from $commit: run install"
      fi
      # The units install would write now: from the commit's templates, not from bin/units/,
      # which the agent can change as well as the installed files.
      same=yes
      render_units "$work/copy" "$work/units" || same=no
      for u in service timer; do
        cmp -s "$work/units/$UNIT.$u" "$units_dir/$UNIT.$u" || same=no
      done
      for u in timer service; do
        paths=$(systemctl --user show -p DropInPaths --value "$UNIT.$u" 2>/dev/null || true)
        for p in $paths; do
          # Only service.d/ and timer.d/ apply to every unit of a kind. Any other drop-in folder
          # names our units, or a prefix of their name (jd-cookie-.service.d/).
          case ${p%/*} in */service.d | */timer.d) other+=("$p") ;; *) own+=("$p") ;; esac
        done
        # The file systemd loaded: one of the same name in a folder it reads first (such as
        # user.control/) hides the installed one. Empty when the unit isn't loaded, which the
        # timer's state below shows.
        p=$(systemctl --user show -p FragmentPath --value "$UNIT.$u" 2>/dev/null || true)
        [ -z "$p" ] || [ "$p" = "$units_dir/$UNIT.$u" ] || shadow+=("$p")
      done
      [ "${#other[@]}" -eq 0 ] || say "drop-ins for every unit of a kind (not counted): ${other[*]}"
      if [ "${#shadow[@]}" -gt 0 ]; then
        say "the units differ: systemd loads ${shadow[*]} instead of the installed files; remove them, then run install"
      elif [ "${#own[@]}" -gt 0 ]; then
        say "the units differ: drop-ins change them: ${own[*]}; remove them, then run install"
      elif [ "$same" = yes ]; then
        say "the units match"
      else
        say "the units differ: run install"
      fi
    else
      say "couldn't extract $commit from $checkout: fetch it, then run status again"
    fi
  else
    say "not installed"
  fi

  t=$(systemctl --user show "$UNIT.timer" -p LoadState -p UnitFileState -p ActiveState -p NeedDaemonReload 2>/dev/null || true)
  s=$(systemctl --user show "$UNIT.service" -p LoadState -p NeedDaemonReload 2>/dev/null || true)
  prop() { sed -n "s/^$1=//p" <<<"$2"; }
  say "timer: $(tr '\n' ' ' <<<"$t")"
  say "service: $(tr '\n' ' ' <<<"$s")"
  if [ "$(prop LoadState "$t")/$(prop UnitFileState "$t")/$(prop ActiveState "$t")/$(prop NeedDaemonReload "$t")" = loaded/enabled/active/no ] &&
    [ "$(prop LoadState "$s")/$(prop NeedDaemonReload "$s")" = loaded/no ]; then
    say "the timer is on"
  else
    say "the timer isn't loaded, enabled, and active: run install"
  fi

  # The newest log of a run that did something: a run that exits on the lock (one started while
  # another runs) writes only that line.
  last=
  while IFS= read -r f; do
    if grep -qv 'another run holds the lock: exiting' "$state/logs/$f"; then last=$f; break; fi
  done < <(find "$state/logs" -maxdepth 1 -name '*.log' -printf '%f\n' 2>/dev/null | sort -r)
  if [ -n "$last" ]; then
    say "== The last run's log: $state/logs/$last (its last 40 lines)"
    tail -n 40 "$state/logs/$last"
  else
    say "== No run's log yet in $state/logs"
  fi
  say "Each run's output is in the journal too: journalctl --user -u $UNIT"
}

# ---- Main ----------------------------------------------------------------------------------

[ $# -eq 1 ] || usage
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
case $1 in
  check | install | status | uninstall) "cmd_$1" ;;
  *) usage ;;
esac
