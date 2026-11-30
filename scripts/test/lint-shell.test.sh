#!/usr/bin/env bash
# Tests for scripts/lint-shell.sh: acceptance checks 2 to 6 of ticket 0011
# (docs/tickets/0011-shellcheck.md), as "ShellCheck" in docs/devops.md describes them.
#
#   npm run test:scripts        (or: bash scripts/test/lint-shell.test.sh)
#
# Each case runs the real script in a scratch git repo, or in a snapshot exported from one as the
# pre-commit hook makes it. The cases that need the real ShellCheck 0.11.0 print "skip N"
# without it; CI installs it, so they run there. The others use a shellcheck stub.
#
# Prints "ok N" for each acceptance check that passes, and "not ok N …" with the reasons
# otherwise. Exits 1 if any failed.
set -uo pipefail

repo=$(cd "$(dirname "$0")/../.." && pwd)
lint=$repo/scripts/lint-shell.sh

# Git sets GIT_DIR, GIT_INDEX_FILE, and others while it runs a hook, such as the pre-commit hook
# that runs these tests. Left set, every git command below would act on the repo being committed,
# so clear them all, and check that a fresh folder isn't in a repo.
for v in $(env | sed -n 's/^\(GIT_[A-Z_]*\)=.*/\1/p'); do
  [ "$v" = GIT_EXEC_PATH ] || unset "$v"
done
top=$(mktemp -d)
trap 'rm -rf "$top"' EXIT
if git -C "$top" rev-parse --git-dir >/dev/null 2>&1; then
  echo "not ok - a fresh folder looks like it's inside a git repo; refusing to run"
  exit 1
fi
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
unset SHELLCHECK_OPTS
failures=0
problems=()

note() { problems+=("$*"); }
expect() { # expect <description> <command…>: records a problem if the command fails
  local what=$1; shift
  "$@" >/dev/null 2>&1 || note "$what"
}
result() { # result <check number> <name>
  if [ "${#problems[@]}" -eq 0 ]; then
    echo "ok $1 - $2"
  else
    echo "not ok $1 - $2"
    printf '  - %s\n' "${problems[@]}"
    if [ -f "${T:-}/out" ]; then
      echo "  the last run (exit $rc) printed:"
      sed 's/^/    /' "$T/out" | tail -n 8
    fi
    failures=$((failures + 1))
  fi
  problems=()
}
skip() { echo "skip $1 - $2"; }

# The real ShellCheck, at the pinned version.
# The real ShellCheck, at the pinned version, found without lint-shell.sh's own probe, so a broken
# probe fails check 5 instead of skipping the cases.
pinned=$(sed -n 's/^SHELLCHECK_VERSION=//p' "$lint")
real=no
if command -v shellcheck >/dev/null && shellcheck --version 2>/dev/null | grep -qx "version: $pinned"; then real=yes; fi

# A line with a finding, SC2086 at column 4, and a clean one.
# shellcheck disable=SC2016 # the $1 is for ShellCheck to find, in the scratch scripts
BAD='cp $1 /tmp'
GOOD='echo ok'
# shellcheck disable=SC2016 # an array reference for ShellCheck to find, in the scratch hooks
ARRAY_USE='echo "${items[0]}"'

new_case() { T=$(mktemp -d "$top/case.XXXX"); rc=0; rm -f "$T/out"; }
# put <dir> <path> <line…>: writes the lines to <dir>/<path>, making its folders.
put() {
  local d=$1 p=$2; shift 2
  mkdir -p "$(dirname "$d/$p")"
  printf '%s\n' "$@" >"$d/$p"
}
# commit <dir>: commits everything in <dir>, a git repo, that isn't ignored.
commit() { git -C "$1" add -A && git -C "$1" commit -q -m "test: files"; }
mkrepo() { git init -q -b main "$1"; }
# lint_in <dir> [args…]: runs lint-shell.sh in <dir>: exit code in $rc, all output in $T/out.
lint_in() {
  local d=$1; shift
  rc=0
  (cd "$d" && bash "$lint" "$@") >"$T/out" 2>&1 || rc=$?
}
# export_tree <repo> <dir>: the repo's index as a tree, exported as the pre-commit hook does.
export_tree() {
  local tree
  tree=$(git -C "$1" write-tree) &&
    GIT_INDEX_FILE="$T/export.index" git -C "$1" read-tree "$tree" &&
    GIT_INDEX_FILE="$T/export.index" git -C "$1" checkout-index --all --prefix="$2/" &&
    rm -f "$T/export.index"
}
# count <text>: how many times the text is in $T/out (names can hold new lines, so not grep).
count() {
  local all rest
  all=$(cat "$T/out"; printf x)
  rest=${all//"$1"/}
  echo $(((${#all} - ${#rest}) / ${#1}))
}
# reported <path> [line]: the file has exactly one finding on that line (default 2).
reported() { [ "$(count "./$1:${2:-2}:")" -eq 1 ]; }
not_reported() { [ "$(count "./$1:")" -eq 0 ]; } # not_reported <path>: no finding at all

# ---- 2. A finding fails -------------------------------------------------------------------

if [ "$real" = yes ]; then
  new_case
  r=$T/r
  mkrepo "$r"
  put "$r" scripts/x.sh '#!/bin/sh' "$BAD"
  commit "$r"
  lint_in "$r"
  expect "scripts/x.sh: exit 1 (was $rc)" [ "$rc" -eq 1 ]
  expect "scripts/x.sh: a line ending [SC2086]" grep -q '^\./scripts/x\.sh:2:4: .*\[SC2086\]$' "$T/out"

  new_case
  r=$T/r
  mkrepo "$r"
  put "$r" .husky/pre-commit '# shellcheck shell=sh' "$BAD"
  commit "$r"
  lint_in "$r"
  expect "a hook: exit 1 (was $rc)" [ "$rc" -eq 1 ]
  expect "a hook: a line ending [SC2086]" grep -q '^\./\.husky/pre-commit:2:4: .*\[SC2086\]$' "$T/out"

  new_case
  r=$T/r
  mkrepo "$r"
  put "$r" scripts/ok.sh '#!/bin/sh' "$GOOD"
  put "$r" .husky/pre-commit '# shellcheck shell=sh' "$GOOD"
  commit "$r"
  lint_in "$r"
  expect "only clean files: exit 0 (was $rc)" [ "$rc" -eq 0 ]

  # Found anywhere, and the #! forms; then the same tree as a snapshot.
  new_case
  r=$T/r
  nl=$'nl\nname.sh'
  mkrepo "$r"
  printf 'node_modules/\n' >"$r/.gitignore"
  put "$r" tools/a.sh '#!/bin/sh' "$BAD"
  put "$r" app/b.bash '#!/bin/bash' "$BAD"
  put "$r" bin/c '#!/usr/bin/env bash' "$BAD"
  put "$r" bin/d '#!/bin/bash -e' "$BAD"
  put "$r" bin/e '#!/usr/bin/env -S sh -eu' "$BAD"
  put "$r" "my dir/f.sh" '#!/bin/sh' "$BAD"
  put "$r" "$nl" '#!/bin/sh' "$BAD"
  put "$r" --dash.sh '#!/bin/sh' "$BAD"
  put "$r" - '#!/bin/sh' "$BAD"
  put "$r" q.sh "$BAD"
  put "$r" forms/s1 '#!/usr/bin/env -S -- bash' "$BAD"
  put "$r" forms/s2 '#!/usr/bin/env -S -u X LC_ALL=C bash' "$BAD"
  put "$r" forms/s3 '#!/usr/bin/env -iS bash' "$BAD"
  put "$r" forms/s4 '#!/bin/busybox sh' "$BAD"
  put "$r" forms/s5 "#!/usr/bin/env -S FOO='a b' bash" "$BAD"
  put "$r" forms/s6 '#!/usr/bin/env -S "X=1 2" sh' "$BAD"
  put "$r" forms/s7 '#!/usr/bin/env -S bash\_-e' "$BAD"
  put "$r" forms/s8 '#!/usr/bin/env -S -uLC sh' "$BAD"
  put "$r" forms/s9 '#!/usr/bin/env -Sbash' "$BAD"
  put "$r" tools/node_modules '#!/bin/sh' "$BAD"
  put "$r" vendor/node_modules/m/n.sh '#!/bin/sh' "$BAD"
  commit "$r"
  git -C "$r" add -f vendor/node_modules/m/n.sh && git -C "$r" commit -q -m "test: forced"
  lint_in "$r"
  cp "$T/out" "$T/repo.out"
  expect "found anywhere: exit 1 (was $rc)" [ "$rc" -eq 1 ]
  for p in tools/a.sh app/b.bash bin/c bin/d bin/e "my dir/f.sh" "$nl" --dash.sh - forms/s1 forms/s2 forms/s3 forms/s4 forms/s5 forms/s6 forms/s7 forms/s8 forms/s9 tools/node_modules; do
    expect "found anywhere: $p reported once" reported "$p"
  done
  expect "names: q.sh, with no #! line, reports SC2148" grep -q '^\./q\.sh:1:1: .*\[SC2148\]$' "$T/out"
  expect "the force-added vendor/node_modules/m/n.sh isn't reported" not_reported vendor/node_modules/m/n.sh
  # The snapshot: the same findings, with a node_modules link to a bad script, as the hook adds.
  mkdir -p "$T/nm"
  put "$T/nm" bad.sh '#!/bin/sh' "$BAD"
  export_tree "$r" "$T/snap" || note "the snapshot: export failed"
  ln -s "$T/nm" "$T/snap/node_modules"
  expect "the snapshot has no .git" [ ! -e "$T/snap/.git" ]
  lint_in "$T/snap"
  expect "the snapshot: exit 1 (was $rc)" [ "$rc" -eq 1 ]
  expect "the snapshot: the same findings as the repo" cmp -s "$T/out" "$T/repo.out"
  expect "the snapshot: nothing from the node_modules link" not_reported node_modules/bad.sh

  # Not shell, or not checked: the run exits 0.
  new_case
  r=$T/r
  mkrepo "$r"
  printf 'node_modules/\n' >"$r/.gitignore"
  put "$r" bin/g '#!/usr/bin/env node' "$BAD"
  put "$r" bin/h '#!/bin/zsh' "$BAD"
  put "$r" z.sh '#!/bin/zsh' "$BAD"
  put "$r" notes.txt "$BAD"
  put "$r" scripts/test/fixtures/i/j.fixture '#!/bin/sh' "$BAD"
  put "$r" scripts/test/fixtures/k.sh '#!/bin/sh' "$BAD"
  put "$r" vendor/node_modules/m/n.sh '#!/bin/sh' "$BAD"
  put "$T" outside/bad.sh '#!/bin/sh' "$BAD"
  ln -s "$T/outside/bad.sh" "$r/bad.sh"
  commit "$r"
  git -C "$r" add -f vendor/node_modules/m/n.sh && git -C "$r" commit -q -m "test: forced"
  expect "not shell: vendor/node_modules/m/n.sh is tracked" git -C "$r" ls-files --error-unmatch vendor/node_modules/m/n.sh
  lint_in "$r"
  expect "not shell, not checked: exit 0 (was $rc)" [ "$rc" -eq 0 ]
  expect "not shell, not checked: no findings" [ ! -s "$T/out" ]

  # A hook is checked as sh, whatever its #! line or directive says: husky runs it with sh.
  new_case
  r=$T/r
  mkrepo "$r"
  put "$r" .husky/post-merge '#!/usr/bin/env node' "$BAD"
  put "$r" .husky/post-checkout '#!/bin/bash' 'items=(one two)' "$ARRAY_USE"
  put "$r" .husky/post-rewrite '# shellcheck shell=bash' 'items=(one two)' "$ARRAY_USE"
  commit "$r"
  lint_in "$r"
  expect "hooks: exit 1 (was $rc)" [ "$rc" -eq 1 ]
  expect "a node hook is checked as sh" grep -q '^\./\.husky/post-merge:2:4: .*\[SC2086\]$' "$T/out"
  expect "a bash hook is checked as sh" grep -q '^\./\.husky/post-checkout:2:7: .*\[SC3030\]$' "$T/out"
  expect "a hook with a bash directive is checked as sh" grep -q '^\./\.husky/post-rewrite:2:7: .*\[SC3030\]$' "$T/out"

  # Links on the path: tools/ replaced by a link to an outside folder.
  new_case
  r=$T/r
  mkrepo "$r"
  put "$r" tools/x.sh '#!/bin/sh' "$GOOD"
  commit "$r"
  put "$T" outside/x.sh '#!/bin/sh' "$BAD"
  rm -rf "$r/tools"
  ln -s "$T/outside" "$r/tools"
  lint_in "$r"
  expect "a linked folder: exit 0 (was $rc)" [ "$rc" -eq 0 ]
  expect "a linked folder: tools/x.sh isn't read" not_reported tools/x.sh

  # Ignored and untracked.
  new_case
  r=$T/r
  mkrepo "$r"
  put "$r" README.md hello
  commit "$r"
  put "$r" new.sh '#!/bin/sh' "$BAD"
  put "$r" node_modules/p.sh '#!/bin/sh' "$BAD"
  lint_in "$r"
  expect "untracked: new.sh reported" reported new.sh
  expect "untracked: node_modules/p.sh, not ignored, isn't reported" not_reported node_modules/p.sh
  printf 'new.sh\n' >"$r/.gitignore"
  lint_in "$r"
  expect "ignored: new.sh isn't reported, exit 0 (was $rc)" [ "$rc" -eq 0 ]

  # A checkout whose folder name ends in a new line.
  new_case
  r=$T/r$'\n'
  mkrepo "$r"
  put "$r" x.sh '#!/bin/sh' "$BAD"
  commit "$r"
  lint_in "$r"
  expect "a folder name ending in a new line: x.sh reported" reported x.sh

  # The snapshot is the commit: a skip-worktree file is in it; an intent-to-add one isn't.
  new_case
  r=$T/r
  mkrepo "$r"
  put "$r" s.sh '#!/bin/sh' "$BAD"
  commit "$r"
  git -C "$r" update-index --skip-worktree s.sh
  rm "$r/s.sh"
  lint_in "$r"
  expect "skip-worktree: the repo skips the missing s.sh, exit 0 (was $rc)" [ "$rc" -eq 0 ]
  export_tree "$r" "$T/snap" || note "skip-worktree: export failed"
  expect "skip-worktree: s.sh is in the export" [ -f "$T/snap/s.sh" ]
  lint_in "$T/snap"
  expect "skip-worktree: s.sh reported in the export" reported s.sh
  new_case
  r=$T/r
  mkrepo "$r"
  put "$r" README.md hello
  commit "$r"
  put "$r" n.sh '#!/bin/sh' "$GOOD"
  git -C "$r" add -N n.sh
  export_tree "$r" "$T/snap" || note "intent-to-add: export failed"
  expect "intent-to-add: n.sh isn't in the export" [ ! -e "$T/snap/n.sh" ]
  lint_in "$T/snap"
  expect "intent-to-add: the export exits 0 (was $rc)" [ "$rc" -eq 0 ]
fi

# Listing fails: a git that prints one name, then fails. The shellcheck stub records its calls.
new_case
r=$T/r
mkrepo "$r"
mkdir -p "$T/bin"
cat >"$T/bin/git" <<'EOF'
#!/usr/bin/env bash
printf 'x.sh\0'
echo "fatal: something broke" >&2
exit 1
EOF
cat >"$T/bin/shellcheck" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB_CALLS"
echo "version: 0.11.0"
EOF
chmod +x "$T/bin/"*
put "$r" x.sh '#!/bin/sh' "$BAD"
rc=0
(cd "$r" && STUB_CALLS=$T/calls PATH="$T/bin:$PATH" bash "$lint") >"$T/out" 2>&1 || rc=$?
expect "listing fails: exit 11 (was $rc)" [ "$rc" -eq 11 ]
expect "listing fails: the message" grep -q "^lint-shell: couldn't list the files to check: git ls-files: fatal: something broke" "$T/out"
expect "listing fails: shellcheck's only call is --version" [ "$(cat "$T/calls" 2>/dev/null)" = --version ]
# A realpath that fails, and a candidate that can't be opened: exit 11 too, not a skipped file.
mkdir -p "$T/rp" "$T/sc"
cp "$T/bin/shellcheck" "$T/sc/"
printf '#!/bin/sh\necho "realpath: broken" >&2\nexit 1\n' >"$T/rp/realpath"
chmod +x "$T/rp/realpath"
rm -f "$T/calls"
rc=0
(cd "$r" && STUB_CALLS=$T/calls PATH="$T/rp:$T/sc:$PATH" bash "$lint") >"$T/out" 2>&1 || rc=$?
expect "realpath fails: exit 11 (was $rc)" [ "$rc" -eq 11 ]
expect "realpath fails: the message" grep -q "^lint-shell: couldn't list the files to check: realpath x.sh: realpath: broken" "$T/out"
expect "realpath fails: shellcheck's only call is --version" [ "$(cat "$T/calls" 2>/dev/null)" = --version ]
if [ "$(id -u)" -ne 0 ]; then
  chmod 000 "$r/x.sh"
  rc=0
  (cd "$r" && STUB_CALLS=$T/calls PATH="$T/sc:$PATH" bash "$lint") >"$T/out" 2>&1 || rc=$?
  chmod 644 "$r/x.sh"
  expect "an unreadable file: exit 11 (was $rc)" [ "$rc" -eq 11 ]
  expect "an unreadable file: the message" grep -qx "lint-shell: couldn't list the files to check: can't read x.sh" "$T/out"
fi
put "$r" tools/t.sh '#!/bin/sh' "$GOOD"
git -C "$r" add tools/t.sh
if [ "$(id -u)" -ne 0 ]; then
  # A tracked file in a folder that can't be searched: -f can't see it, as for a deleted file.
  chmod 000 "$r/tools"
  rc=0
  (cd "$r" && STUB_CALLS=$T/calls PATH="$T/sc:$PATH" bash "$lint") >"$T/out" 2>&1 || rc=$?
  chmod 755 "$r/tools"
  expect "a folder that can't be searched: exit 11 (was $rc)" [ "$rc" -eq 11 ]
  expect "a folder that can't be searched: the message" grep -qx "lint-shell: couldn't list the files to check: can't read tools/t.sh: tools can't be searched" "$T/out"
fi
# A tracked file deleted in the working tree is skipped, with no error.
rm -rf "$r/tools" "$r/x.sh"
expect "a deleted file: tools/t.sh is still tracked" git -C "$r" ls-files --error-unmatch tools/t.sh
rc=0
(cd "$r" && STUB_CALLS=$T/calls PATH="$T/sc:$PATH" bash "$lint") >"$T/out" 2>&1 || rc=$?
expect "a deleted file: exit 0 (was $rc)" [ "$rc" -eq 0 ]
if [ "$real" = yes ]; then
  result 2 "a finding fails, in every kind of file, and only shell files are checked"
else
  result 2 "the listing failures (the cases that need ShellCheck $pinned skipped)"
fi

# ---- 3. A disable covers one command ----------------------------------------------------------

if [ "$real" = yes ]; then
  new_case
  r=$T/r
  mkrepo "$r"
  # shellcheck disable=SC2016 # the $1 and $2 are for ShellCheck to find
  put "$r" scripts/y.sh '#!/bin/sh' 'echo start' '# shellcheck disable=SC2086 # reason' 'cp $1 /tmp' 'cp $2 /tmp'
  commit "$r"
  lint_in "$r"
  expect "exit 1 (was $rc)" [ "$rc" -eq 1 ]
  expect "exactly one SC2086" [ "$(grep -c '\[SC2086\]$' "$T/out")" -eq 1 ]
  expect "it's for line 5" grep -q '^\./scripts/y\.sh:5:4: .*\[SC2086\]$' "$T/out"
  expect "none for line 4" [ "$(count './scripts/y.sh:4:')" -eq 0 ]
  result 3 "a disable covers one command"
else
  skip 3 "a disable covers one command: needs ShellCheck"
fi

# ---- 4. Local settings can't hide a finding, or break the version probe -----------------------

if [ "$real" = yes ]; then
  new_case
  rc=0
  (cd "$T" && SHELLCHECK_OPTS=--not-an-option bash "$lint" --version-only) >"$T/out" 2>&1 || rc=$?
  expect "SHELLCHECK_OPTS=--not-an-option: --version-only exits 0 (was $rc)" [ "$rc" -eq 0 ]
  r=$T/r
  mkrepo "$r"
  put "$r" scripts/x.sh '#!/bin/sh' "$BAD"
  put "$r" .shellcheckrc disable=SC2086
  put "$r" scripts/.shellcheckrc disable=SC2086
  commit "$r"
  rc=0
  (cd "$r" && SHELLCHECK_OPTS=--exclude=SC2086 bash "$lint") >"$T/out" 2>&1 || rc=$?
  expect "rc files and SHELLCHECK_OPTS: still exit 1 (was $rc)" [ "$rc" -eq 1 ]
  expect "rc files and SHELLCHECK_OPTS: still SC2086" grep -q '^\./scripts/x\.sh:2:4: .*\[SC2086\]$' "$T/out"
  result 4 "local settings can't hide a finding, or break the version probe"
else
  skip 4 "local settings: needs ShellCheck"
fi

# ---- 5. The version ---------------------------------------------------------------------------

new_case
r=$T/r
mkrepo "$r"
put "$r" x.sh '#!/bin/sh' "$GOOD"
commit "$r"
mkdir -p "$T/old"
cat >"$T/old/shellcheck" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB_CALLS"
echo "ShellCheck - shell script analysis tool"
echo "version: 0.9.0"
EOF
chmod +x "$T/old/shellcheck"
msg_old="lint-shell: ShellCheck 0.11.0 is required, found 0.9.0. On Ubuntu 26.04: sudo apt install shellcheck && sudo apt-mark hold shellcheck"
for mode in --version-only ""; do
  rc=0
  (cd "$r" && STUB_CALLS=$T/calls PATH="$T/old:$PATH" bash "$lint" ${mode:+"$mode"}) >"$T/out" 2>&1 || rc=$?
  expect "0.9.0 ${mode:-(check)}: exit 10 (was $rc)" [ "$rc" -eq 10 ]
  expect "0.9.0 ${mode:-(check)}: the message" [ "$(cat "$T/out")" = "$msg_old" ]
done
expect "0.9.0: the stub is called only with --version" [ "$(sort -u "$T/calls")" = --version ]
# No shellcheck at all: a PATH of links to the commands the script needs, and nothing else.
mkdir -p "$T/nosc"
for c in bash env git find sort mktemp rm cat realpath sed dirname; do
  ln -s "$(command -v "$c")" "$T/nosc/$c"
done
for mode in --version-only ""; do
  rc=0
  (cd "$r" && PATH="$T/nosc" bash "$lint" ${mode:+"$mode"}) >"$T/out" 2>&1 || rc=$?
  expect "none ${mode:-(check)}: exit 10 (was $rc)" [ "$rc" -eq 10 ]
  expect "none ${mode:-(check)}: the message" [ "$(cat "$T/out")" = "${msg_old/found 0.9.0/found none}" ]
done
if [ "$real" = yes ]; then
  rc=0
  (cd "$r" && bash "$lint" --version-only) >"$T/out" 2>&1 || rc=$?
  expect "ShellCheck $pinned: --version-only exits 0 (was $rc), printing nothing" [ "$rc/$(cat "$T/out")" = 0/ ]
fi
# Options: one at most, and only --version-only.
for args in "--bogus" "--version-only --bogus" "-- --version-only"; do
  rc=0
  # shellcheck disable=SC2086 # split on purpose: each case is a list of arguments
  (cd "$r" && bash "$lint" $args) >"$T/out" 2>&1 || rc=$?
  expect "options '$args': exit 12 (was $rc)" [ "$rc" -eq 12 ]
  expect "options '$args': the usage line" grep -q '^lint-shell: unknown option: .* (usage: lint-shell.sh \[--version-only\])$' "$T/out"
done
result 5 "the version: another one, or none, exits 10 with the install message; unknown options exit 12"

# ---- 6. .husky/_ is skipped -------------------------------------------------------------------

if [ "$real" = yes ]; then
  new_case
  r=$T/r
  mkrepo "$r"
  put "$r" README.md hello
  put "$r" .husky/_/h '#!/bin/sh' "$BAD"
  commit "$r"
  expect ".husky/_/h is tracked (no .gitignore there)" git -C "$r" ls-files --error-unmatch .husky/_/h
  lint_in "$r"
  expect "the repo: exit 0 (was $rc)" [ "$rc" -eq 0 ]
  export_tree "$r" "$T/snap" || note "export failed"
  lint_in "$T/snap"
  expect "the snapshot: exit 0 (was $rc)" [ "$rc" -eq 0 ]
  result 6 ".husky/_ is skipped"
else
  skip 6 ".husky/_ is skipped: needs ShellCheck"
fi

[ "$failures" -eq 0 ]
