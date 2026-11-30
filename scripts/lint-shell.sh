#!/usr/bin/env bash
# Runs ShellCheck on every shell script in the repo, wherever it is.
#
#   bash scripts/lint-shell.sh                  # from the root of a checkout or of a snapshot
#   bash scripts/lint-shell.sh --version-only   # only check that ShellCheck is the pinned version
#
# Spec: "ShellCheck" in docs/devops.md (ticket 0011, docs/tickets/0011-shellcheck.md).
#
# The candidates are the files in the folder it runs in: in a checkout (a .git at the root), the
# tracked files and the untracked ones that aren't ignored; in the pre-commit hook's snapshot
# (no .git), every regular file. A candidate is checked if its name ends in .sh or .bash, if it's
# directly in .husky/ (husky runs those with sh -e, so they're checked as sh), or if its #! line
# runs sh, bash, dash, ksh, or busybox sh. A #! line for anything else excludes a file outside .husky/. Never checked:
# scripts/test/fixtures/ (wrong on purpose), .husky/_/ (husky's own), anything inside a
# node_modules folder, and anything reached through a symlink.
#
# Exit codes: ShellCheck's own (0 no findings, 1 findings, 2 to 4 its errors); 10 ShellCheck is
# missing or not the pinned version; 11 the files couldn't be listed; 12 an unknown option.
set -uo pipefail

# The pinned version. Changing it means changing CI's download and checksum
# (.github/workflows/ci.yml) and the dev machine's ShellCheck in the same PR.
SHELLCHECK_VERSION=0.11.0

# ShellCheck reads extra options from SHELLCHECK_OPTS and .shellcheckrc files; both are ignored
# here (env -u, --norc), so a local setting can't hide a finding that CI reports.
check_version() {
  local found=none out line
  if command -v shellcheck >/dev/null 2>&1; then
    out=$(env -u SHELLCHECK_OPTS shellcheck --version 2>/dev/null)
    found=unknown
    while IFS= read -r line; do
      case $line in
        "version: "*) found=${line#version: } ;;
      esac
    done <<<"$out"
  fi
  if [ "$found" != "$SHELLCHECK_VERSION" ]; then
    echo "lint-shell: ShellCheck $SHELLCHECK_VERSION is required, found $found. On Ubuntu 26.04: sudo apt install shellcheck && sudo apt-mark hold shellcheck" >&2
    exit 10
  fi
}

usage_failed() {
  echo "lint-shell: unknown option: $1 (usage: lint-shell.sh [--version-only])" >&2
  exit 12
}
[ $# -le 1 ] || usage_failed "$2"
case "${1-}" in
  "") ;;
  --version-only)
    check_version
    exit 0
    ;;
  *) usage_failed "$1" ;;
esac
check_version

# A partial list would pass files it never checked, so any failure stops here.
list_failed() {
  echo "lint-shell: couldn't list the files to check: $*" >&2
  exit 11
}

tmp=$(mktemp -d) || list_failed "mktemp couldn't make a temporary folder"
trap 'rm -rf "$tmp"' EXIT

if [ -e .git ]; then
  git ls-files -z --cached --others --exclude-standard >"$tmp/list" 2>"$tmp/err" ||
    list_failed "git ls-files: $(cat "$tmp/err")"
else
  find . -name node_modules \( -type d -o -type l \) -prune -o -type f -print0 >"$tmp/list" 2>"$tmp/err" ||
    list_failed "find: $(cat "$tmp/err")"
fi
# Sorted, so both modes report in the same order; unique, since git lists a path in a merge
# conflict once per stage.
LC_ALL=C sort -zu "$tmp/list" >"$tmp/sorted" 2>"$tmp/err" || list_failed "sort: $(cat "$tmp/err")"
mapfile -d '' -t candidates <"$tmp/sorted"

# Kept whole, even a folder name that ends in a new line, which $(…) alone would drop.
root=$(pwd -P && printf x)
root=${root%x}
root=${root%$'\n'}

# split_words <text>: sets the caller's words to the text's words, split on spaces and tabs, with
# the quotes env -S reads: '...' keeps what's inside, and in "..." and outside quotes a backslash
# keeps the next character, except that \_ outside quotes ends a word, as a space does. So
# #!/usr/bin/env -S FOO='a b' bash has the words -S, FOO=a b, and bash, and
# #!/usr/bin/env -S bash\_-e has -S, bash, and -e. Nothing is evaluated.
split_words() {
  local s=$1 w='' c='' q='' have=no k=0
  words=()
  while [ "$k" -lt "${#s}" ]; do
    c=${s:k:1}
    k=$((k + 1))
    if [ "$q" = "'" ]; then
      if [ "$c" = "'" ]; then q=; else w+=$c; fi
    elif [ "$q" = '"' ]; then
      case $c in
        '"') q= ;;
        \\) w+=${s:k:1}; k=$((k + 1)) ;;
        *) w+=$c ;;
      esac
    else
      case $c in
        ' ' | $'\t')
          if [ "$have" = yes ]; then words+=("$w"); w=; have=no; fi
          ;;
        "'" | '"') q=$c; have=yes ;;
        \\)
          if [ "${s:k:1}" = _ ]; then
            if [ "$have" = yes ]; then words+=("$w"); w=; have=no; fi
          else
            w+=${s:k:1}
            have=yes
          fi
          k=$((k + 1))
          ;;
        *) w+=$c; have=yes ;;
      esac
    fi
  done
  if [ "$have" = yes ]; then words+=("$w"); fi
}

# is_shell_shebang <first line>: whether a #! line runs a shell ShellCheck supports. The program
# is the last part of the first word's path; for env, the first word after it that isn't an
# option, an option's argument (-u NAME, -C DIR, -a ARG0), or an assignment (NAME=value).
is_shell_shebang() {
  local words prog i=1 w j o extra
  split_words "${1#\#!}"
  [ "${#words[@]}" -gt 0 ] || return 1
  prog=${words[0]##*/}
  if [ "$prog" = env ]; then
    prog=
    while [ "$i" -lt "${#words[@]}" ]; do
      w=${words[i]}
      i=$((i + 1))
      case $w in
        --unset | --chdir | --argv0) i=$((i + 1)) ;; # the next word is its argument
        --* | -) ;;
        -*)
          # Short options, read left to right: -u, -C, and -a take an argument, the rest of the
          # word if there is any (-uLC), or else the next word (-u LC). -S takes the rest of the
          # word as the start of its string (-Sbash), which then comes next.
          j=1
          while [ "$j" -lt "${#w}" ]; do
            o=${w:j:1}
            j=$((j + 1))
            case $o in
              u | C | a)
                [ "$j" -lt "${#w}" ] || i=$((i + 1))
                break
                ;;
              S)
                if [ "$j" -lt "${#w}" ]; then
                  IFS=$' \t' read -r -a extra <<<"${w:j}"
                  words=("${words[@]:0:i}" "${extra[@]}" "${words[@]:i}")
                fi
                break
                ;;
            esac
          done
          ;;
        *=*) ;;
        *)
          prog=${w##*/}
          break
          ;;
      esac
    done
  fi
  case $prog in
    sh | bash | dash | ksh) return 0 ;;
    busybox) [ "$i" -lt "${#words[@]}" ] && [ "${words[i]##*/}" = sh ] ;;
    *) return 1 ;;
  esac
}

files=() hooks=()
for p in "${candidates[@]}"; do
  p=${p#./}
  case $p in
    node_modules/* | */node_modules/*) continue ;;
    scripts/test/fixtures/* | .husky/_/*) continue ;;
  esac
  if [ ! -f "./$p" ] && [ ! -L "./$p" ]; then
    # Not there: a tracked file deleted in the working tree is fine to skip, but not one hidden
    # by a folder on its path that can't be searched, which looks the same to -f.
    pre=. rest=$p
    while [ "${rest#*/}" != "$rest" ]; do
      pre=$pre/${rest%%/*}
      rest=${rest#*/}
      [ -d "$pre" ] || break
      [ -x "$pre" ] || list_failed "can't read $p: ${pre#./} can't be searched"
    done
    continue
  fi
  # A regular file, reached through no symlink: not its own name, not a folder on its path.
  [ ! -L "./$p" ] || continue
  # A regular file always resolves, so a realpath that fails would skip it unchecked: stop.
  real=$(realpath -e -- "./$p" 2>"$tmp/err" && printf x) || list_failed "realpath $p: $(cat "$tmp/err")"
  real=${real%x}
  [ "${real%$'\n'}" = "$root/$p" ] || continue

  # The first line, or as much of it as there is: read's status is 1 at the end of a file
  # without a new line, too, so only a file that can't be opened is a failure.
  first=
  opened=no
  { opened=yes; IFS= read -r -n 512 first || true; } 2>/dev/null <"./$p"
  [ "$opened" = yes ] || list_failed "can't read $p"
  first=${first%$'\r'}

  case $p in
    .husky/*/*) ;;
    .husky/*)
      hooks+=("./$p") # husky runs it with sh -e, whatever its first line
      continue
      ;;
  esac
  if [ "${first:0:2}" = '#!' ]; then
    is_shell_shebang "$first" && files+=("./$p")
  else
    case $p in
      *.sh | *.bash) files+=("./$p") ;;
    esac
  fi
done

[ "${#files[@]}" -gt 0 ] || [ "${#hooks[@]}" -gt 0 ] || exit 0
rm -rf "$tmp"
trap - EXIT
status=0
if [ "${#files[@]}" -gt 0 ]; then
  env -u SHELLCHECK_OPTS shellcheck --norc --format=gcc -- "${files[@]}" || status=$?
fi
# The hooks are checked as sh, whatever their #! line or directive says: husky runs them with sh.
if [ "${#hooks[@]}" -gt 0 ]; then
  rc=0
  env -u SHELLCHECK_OPTS shellcheck --norc --format=gcc --shell=sh -- "${hooks[@]}" || rc=$?
  [ "$rc" -le "$status" ] || status=$rc
fi
exit "$status"
