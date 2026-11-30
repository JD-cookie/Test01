#!/usr/bin/env bash
# Tests for scripts/agent-review.sh: acceptance checks 1 to 8 of
# docs/features/0010-agent-pr-reviews.md (9 is a real run, 10 is npm run check and CI).
#
#   npm run test:scripts        (or: bash scripts/test/agent-review.test.sh)
#
# Each case runs the real script in a scratch clone of a scratch bare origin, with stub codex,
# claude, and opencode commands first on a PATH that has no real ones (/usr/bin and /bin only).
# The stubs record their arguments, folder, HEAD, remotes, and environment, and do what the
# case's act/<name> file says, sourced. Nothing reaches the network.
#
# Prints "ok N" for each acceptance check that passes, and "not ok N …" with the reasons
# otherwise. Exits 1 if any failed.
set -uo pipefail

repo=$(cd "$(dirname "$0")/../.." && pwd)
script=$repo/scripts/agent-review.sh
POLICY_PATH=.agents/skills/refine-ticket/opencode-reviewer.json
command -v jq >/dev/null || { echo "not ok - the tests need jq"; exit 1; }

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
export GIT_ALLOW_PROTOCOL=file GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
# The reviewers must not get these.
export GH_TOKEN=test-gh-token GITHUB_TOKEN=test-github-token
unset AGENT_REVIEW_TIME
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
      sed 's/^/    /' "$T/out" | tail -n 12
    fi
    failures=$((failures + 1))
  fi
  problems=()
}

# The reviewers' names, as the script makes them from refine-ticket's candidate list.
# shellcheck disable=SC2016 # the backticks are sed's, around each model in the list
mapfile -t MODELS < <(sed -n '/^## opencode.s candidate models/,/^## /s/^[0-9][0-9]*\. `\([^`]*\)`.*/\1/p' \
  "$repo/.agents/skills/refine-ticket/reviewers.md")
OC_NAMES=()
for m in "${MODELS[@]}"; do OC_NAMES+=("opencode-$(printf '%s' "${m#*/}" | tr -c 'A-Za-z0-9._-' -)"); done

SAFE_DEBUG='[{"id":"build","permissions":[{"action":"*","resource":"*","effect":"allow"}]},
{"id":"plan","permissions":[{"action":"*","resource":"*","effect":"allow"},{"action":"edit","resource":"*","effect":"deny"},
{"action":"*","resource":"*","effect":"deny"},{"action":"read","resource":"*","effect":"allow"},
{"action":"grep","resource":"*","effect":"allow"},{"action":"glob","resource":"*","effect":"allow"},
{"action":"list","resource":"*","effect":"allow"},{"action":"browser","resource":"*","effect":"deny"}]}]'

# act <name>: the case's action for that stub, from standard input.
act() { cat >"$T/act/$1"; }

# ---- The scratch setup ------------------------------------------------------------------------

write_stubs() {
  mkdir -p "$T/bin" "$T/gitwrap" "$T/act" "$T/calls"
  # One stub for the three CLIs. Its name says which; opencode's subcommand and model say more.
  cat >"$T/bin/codex" <<'EOF'
#!/usr/bin/env bash
name=${0##*/}
if [ "$name" = opencode ]; then
  if [ "${1:-}" = debug ]; then
    name=opencode-debug
  else
    m=
    prev=
    for a in "$@"; do [ "$prev" = -m ] && m=$a; prev=$a; done
    name=opencode-${m#*/}
  fi
fi
d=$STUB_T/calls/$name
mkdir -p "$d"
printf '%s\n' "$@" >"$d/args"
echo x >>"$d/count"
pwd -P >"$d/cwd"
git rev-parse HEAD >"$d/head" 2>/dev/null
git remote >"$d/remotes" 2>/dev/null
echo "$?" >"$d/remotes.rc"
env >"$d/env"
if [ "${name#opencode-}" != "$name" ] && [ "$name" != opencode-debug ]; then
  prev=
  for a in "$@"; do [ "$prev" = -f ] && cp "$a" "$d/diff"; prev=$a; done
fi
rc=0
act=$STUB_T/act/$name
[ "${name#opencode-}" = "$name" ] || [ "$name" = opencode-debug ] || [ ! -f "$STUB_T/act/opencode-run" ] || act=$STUB_T/act/opencode-run
# shellcheck disable=SC1090 # the case's own action
[ ! -f "$act" ] || . "$act"
case $name in
  codex) echo "model: gpt-test" >&2; echo "[P1] scripts/sum.sh:7 a finding" ;;
  claude) echo "A finding at scripts/sum.sh line 7" ;;
  opencode-debug) cat "$STUB_T/debug.json" ;;
  *) echo "scripts/sum.sh:7 a finding" ;;
esac
exit "$rc"
EOF
  cp "$T/bin/codex" "$T/bin/claude"
  cp "$T/bin/codex" "$T/bin/opencode"
  # git, for the cases that act when the script clones: it runs act/git-clone first.
  cat >"$T/gitwrap/git" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = clone ] && [ -f "$STUB_T/act/git-clone" ]; then
  # shellcheck disable=SC1091 # the case's own action
  . "$STUB_T/act/git-clone"
fi
exec /usr/bin/git "$@"
EOF
  chmod +x "$T/bin/"* "$T/gitwrap/git"
  printf '%s\n' "$SAFE_DEBUG" >"$T/debug.json"
}

# setup: $T with origin.git, whose main has a README, a .gitignore, and the policy file, and the
# checkout $T/w on a branch with one commit, src/a.txt.
setup() {
  T=$(mktemp -d "$top/case.XXXX")
  rc=0
  rm -f "$T/out"
  write_stubs
  local seed=$T/seed
  git init -q -b main "$seed"
  mkdir -p "$seed/$(dirname "$POLICY_PATH")" "$seed/server"
  cp "$repo/$POLICY_PATH" "$seed/$POLICY_PATH"
  printf '*.log\nserver/.env\nnode_modules/\n' >"$seed/.gitignore"
  echo seed >"$seed/README.md"
  git -C "$seed" add -A
  git -C "$seed" commit -q -m "chore: seed"
  git clone -q --bare "$seed" "$T/origin.git"
  git clone -q "$T/origin.git" "$T/w"
  git -C "$T/w" switch -q -c feature
  mkdir -p "$T/w/src"
  echo one >"$T/w/src/a.txt"
  git -C "$T/w" add -A
  git -C "$T/w" commit -q -m "feat: a"
  BASE=$(git -C "$T/w" rev-parse main)
  HEAD_SHA=$(git -C "$T/w" rev-parse HEAD)
  export STUB_T=$T STUB_CHECKOUT=$T/w XDG_STATE_HOME=$T/state
  PATHS="$T/bin:/usr/bin:/bin"
}

# on_main <command>: runs a shell command in a fresh clone of origin's main, then commits and
# pushes what it changed, as a merged PR would.
on_main() {
  local m=$T/m.$RANDOM
  git clone -q "$T/origin.git" "$m"
  (cd "$m" && eval "$1") && git -C "$m" add -A && git -C "$m" commit -q -m "chore: on main" && git -C "$m" push -q origin main
  rm -rf "$m"
}
# commit_on_branch <command>: runs it in the checkout, then commits what it changed.
commit_on_branch() {
  (cd "$T/w" && eval "$1") && git -C "$T/w" add -A && git -C "$T/w" commit -q -m "feat: more"
  HEAD_SHA=$(git -C "$T/w" rev-parse HEAD)
}

# review [args…]: runs the script in the checkout: exit code in $rc, all output in $T/out.
review() {
  rc=0
  (cd "$T/w" && PATH=$PATHS bash "$script" "$@") >"$T/out" 2>&1 || rc=$?
}
run_dir() { find "$T/state/agent-review" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | head -n 1; }
called() { [ -d "$T/calls/$1" ]; }
no_reviewer_called() { # no reviewer at all: codex, claude, or any opencode model
  local n
  for n in codex claude "${OC_NAMES[@]}"; do ! called "$n" || return 1; done
}
args_of() { cat "$T/calls/$1/args"; }
has_arg() { grep -qxF -- "$2" "$T/calls/$1/args"; }
arg_after() { awk -v k="$2" 'p { print; exit } $0 == k { p = 1 }' "$T/calls/$1/args"; }
summary_has() { grep -qF -- "$1" "$(run_dir)/summary.md"; }
out_has() { grep -qF -- "$1" "$T/out"; }

# ---- 1. Five reviewers, same pinned diff ------------------------------------------------------

setup
review
r=$(run_dir)
expect "exit 0 (was $rc)" [ "$rc" -eq 0 ]
expect "codex: once, with review" [ "$(wc -l <"$T/calls/codex/count")/$(args_of codex | head -n 1)" = 1/review ]
expect "claude: once" [ "$(wc -l <"$T/calls/claude/count")" -eq 1 ]
expect "claude: --setting-sources user" [ "$(arg_after claude --setting-sources)" = user ]
expect "codex: sandbox_mode read-only" has_arg codex 'sandbox_mode="read-only"'
expect "codex: approval_policy never" has_arg codex 'approval_policy="never"'
expect "codex: --base is the merge base" [ "$(arg_after codex --base)" = "$BASE" ]
expect "claude: -p with /code-review high <base>...<head>" [ "$(arg_after claude -p)" = "/code-review high $BASE...$HEAD_SHA" ]
expect "claude: --effort high" [ "$(arg_after claude --effort)" = high ]
expect "claude: --permission-mode plan" [ "$(arg_after claude --permission-mode)" = plan ]
expect "claude: --strict-mcp-config" has_arg claude --strict-mcp-config
expect "opencode models in the list" [ "${#OC_NAMES[@]}" -ge 1 ]
i=0
for n in "${OC_NAMES[@]}"; do
  expect "$n: called once" [ "$(wc -l <"$T/calls/$n/count" 2>/dev/null)" = 1 ]
  expect "$n: OPENCODE_DISABLE_PROJECT_CONFIG=1, and OPENCODE_CONFIG outside the clone" \
    bash -c "grep -qx 'OPENCODE_DISABLE_PROJECT_CONFIG=1' '$T/calls/$n/env' && grep -q '^OPENCODE_CONFIG=$T/state/agent-review/[^/]*/policy.json$' '$T/calls/$n/env'"
  expect "$n: run --agent plan" [ "$(args_of "$n" | head -n 1)/$(arg_after "$n" --agent)" = run/plan ]
  expect "$n: -m ${MODELS[i]}" [ "$(arg_after "$n" -m)" = "${MODELS[i]}" ]
  expect "$n: --standalone" has_arg "$n" --standalone
  expect "$n: -f holds exactly git diff <base> <head>" cmp -s "$T/calls/$n/diff" <(git -C "$T/w" diff "$BASE" "$HEAD_SHA")
  i=$((i + 1))
done
for n in codex claude "${OC_NAMES[@]}" opencode-debug; do
  expect "$n: run from the clone" [ "$(cat "$T/calls/$n/cwd")" = "$(cd "$r" && pwd -P)/repo" ]
  expect "$n: the clone's HEAD is the pinned head" [ "$(cat "$T/calls/$n/head")" = "$HEAD_SHA" ]
  expect "$n: no GH_TOKEN or GITHUB_TOKEN" bash -c "! grep -qE '^(GH_TOKEN|GITHUB_TOKEN)=' '$T/calls/$n/env'"
done
expect "the summary names the base and the head" bash -c "grep -qx 'Base: $BASE' '$r/summary.md' && grep -qx 'Head: $HEAD_SHA' '$r/summary.md'"
expect "the summary lists every reviewer as finished" [ "$(grep -c '| finished |' "$r/summary.md")" -eq $((2 + ${#OC_NAMES[@]})) ]
expect "the summary has codex's model" summary_has "| codex | gpt-test | finished |"
expect "the summary has claude's model as default" summary_has "| claude | default | finished |"
expect "the summary has each opencode model" summary_has "| ${OC_NAMES[0]} | ${MODELS[0]} | finished |"

# A commit on the branch while the stubs run: the summary names the first head, exit 6.
setup
first=$HEAD_SHA
act codex <<'EOF'
git -C "$STUB_CHECKOUT" commit -q --allow-empty -m "test: moved"
EOF
review
expect "moved while reviewing: exit 6 (was $rc)" [ "$rc" -eq 6 ]
expect "moved while reviewing: the summary names the first head" summary_has "Head: $first"
expect "moved while reviewing: the summary says the checkout moved" summary_has "the checkout moved during the run: the review is of $first, and HEAD is now"
# The same with the commit made while opencode's policy is checked, before any reviewer.
setup
first=$HEAD_SHA
act opencode-debug <<'EOF'
git -C "$STUB_CHECKOUT" commit -q --allow-empty -m "test: moved"
EOF
review
expect "moved before the reviewers: exit 6 (was $rc)" [ "$rc" -eq 6 ]
expect "moved before the reviewers: the summary names the first head" summary_has "Head: $first"
# origin/main ahead of the branch at the start: opencode's policy is origin/main's.
setup
on_main "printf '{\"agent\":{\"plan\":{\"permission\":{\"*\":\"deny\",\"read\":\"allow\"}}}}\n' >$POLICY_PATH"
git -C "$T/w" fetch -q origin
act opencode-debug <<'EOF'
cp "$OPENCODE_CONFIG" "$STUB_T/seen-policy.json"
EOF
review
expect "main ahead: exit 0 (was $rc)" [ "$rc" -eq 0 ]
expect "main ahead: opencode's policy is origin/main's" cmp -s "$T/seen-policy.json" <(git -C "$T/origin.git" show "main:$POLICY_PATH")
# --base that doesn't resolve, and a run folder that can't be made: exit 7, no reviewer.
setup
review --base nosuchref
expect "--base nosuchref: exit 7 (was $rc)" [ "$rc" -eq 7 ]
expect "--base nosuchref: no reviewer" no_reviewer_called
setup
: >"$T/state-file"
rc=0
(cd "$T/w" && XDG_STATE_HOME=$T/state-file PATH=$PATHS bash "$script") >"$T/out" 2>&1 || rc=$?
expect "no run folder: exit 7 (was $rc)" [ "$rc" -eq 7 ]
expect "no run folder: no reviewer" no_reviewer_called
# The branch reset to its parent between the pin and the clone: exit 6, "is gone", no folder.
setup
first=$HEAD_SHA
act git-clone <<'EOF'
/usr/bin/git -C "$STUB_CHECKOUT" reset -q --hard HEAD^
EOF
PATHS="$T/gitwrap:$PATHS"
review
expect "reset before the clone: exit 6 (was $rc)" [ "$rc" -eq 6 ]
expect "reset before the clone: the message" out_has "agent-review: the checkout moved before the review started: $first is gone"
expect "reset before the clone: no run folder left" [ -z "$(run_dir)" ]
expect "reset before the clone: no reviewer" no_reviewer_called
# A commit during the run that git add -f's an ignored file: exit 6, not 4.
setup
cat >"$T/act/codex" <<'EOF'
echo x >"$STUB_CHECKOUT/debug.log"
git -C "$STUB_CHECKOUT" add -f debug.log
git -C "$STUB_CHECKOUT" commit -q -m "test: forced"
EOF
review
expect "a commit adding an ignored file: exit 6, not 4 (was $rc)" [ "$rc" -eq 6 ]
# origin/main moved after the start: the base and opencode.json are still the first ones.
setup
first_policy=$(git -C "$T/origin.git" show "main:$POLICY_PATH")
cat >"$T/act/git-clone" <<'EOF'
m=$STUB_T/mover
/usr/bin/git clone -q "$STUB_T/origin.git" "$m"
echo '{"moved": true}' >"$m/.agents/skills/refine-ticket/opencode-reviewer.json"
echo later >"$m/later.txt"
/usr/bin/git -C "$m" add -A
/usr/bin/git -C "$m" commit -q -m "chore: later"
/usr/bin/git -C "$m" push -q origin main
/usr/bin/git -C "$STUB_CHECKOUT" fetch -q origin
EOF
act opencode-debug <<'EOF'
cp "$OPENCODE_CONFIG" "$STUB_T/seen-policy.json"
EOF
PATHS="$T/gitwrap:$PATHS"
review
expect "main moved after the start: exit 0 (was $rc)" [ "$rc" -eq 0 ]
expect "main moved after the start: origin/main did move" [ "$(git -C "$T/w" rev-parse origin/main)" != "$BASE" ]
expect "main moved after the start: the first policy" [ "$(cat "$T/seen-policy.json")" = "$first_policy" ]
expect "main moved after the start: the first base" [ "$(arg_after codex --base)" = "$BASE" ]
# Two models with the same reviewer name: exit 7, no reviewer.
setup
tool=$T/tool
mkdir -p "$tool/scripts/agent-review" "$tool/.agents/skills/refine-ticket"
cp "$script" "$tool/scripts/"
cp "$repo/scripts/agent-review/opencode.md" "$tool/scripts/agent-review/"
cat >"$tool/.agents/skills/refine-ticket/reviewers.md" <<'EOF'
# Reviewer models

## opencode's candidate models

1. `a/same-model`
2. `b/same-model`

## Results
EOF
rc=0
(cd "$T/w" && PATH=$PATHS bash "$tool/scripts/agent-review.sh") >"$T/out" 2>&1 || rc=$?
expect "the same name twice: exit 7 (was $rc)" [ "$rc" -eq 7 ]
expect "the same name twice: the message" out_has "two models get the reviewer name opencode-same-model"
expect "the same name twice: no reviewer" no_reviewer_called
# A relative XDG_STATE_HOME is ignored: the run folder goes under $HOME.
setup
mkdir -p "$T/home"
rc=0
(cd "$T/w" && HOME=$T/home XDG_STATE_HOME=rel PATH=$PATHS bash "$script") >"$T/out" 2>&1 || rc=$?
expect "a relative XDG_STATE_HOME: exit 0 (was $rc)" [ "$rc" -eq 0 ]
expect "a relative XDG_STATE_HOME: the run folder is under HOME" bash -c "ls -d '$T/home/.local/state/agent-review/'*/summary.md"
expect "a relative XDG_STATE_HOME: nothing in the checkout" [ ! -e "$T/w/rel" ]
result 1 "five reviewers, the same pinned diff"

# ---- 2. The clone -----------------------------------------------------------------------------

setup
mkdir -p "$T/w/server"
echo "SECRET=1" >"$T/w/server/.env"
expect "the checkout has server/.env, ignored" bash -c "git -C '$T/w' status --porcelain --ignored | grep -qx '!! server/'"
cat >"$T/act/codex" <<'EOF'
if [ -e server/.env ]; then echo yes; else echo no; fi >"$STUB_T/env-in-clone"
EOF
review
expect "exit 0 (was $rc)" [ "$rc" -eq 0 ]
expect "the clone has no remote" [ "$(cat "$T/calls/codex/remotes.rc")/$(cat "$T/calls/codex/remotes")" = 0/ ]
expect "the checkout's ignored server/.env isn't in the clone" [ "$(cat "$T/env-in-clone")" = no ]
# The branch's own policy allows bash: the clone still gets main's.
setup
commit_on_branch "printf '{\"agent\":{\"plan\":{\"permission\":{\"*\":\"allow\",\"bash\":\"allow\"}}}}\n' >$POLICY_PATH"
act opencode-debug <<'EOF'
cp "$OPENCODE_CONFIG" "$STUB_T/seen-policy.json"
EOF
review
expect "the branch's policy: opencode's is still main's" cmp -s "$T/seen-policy.json" "$repo/$POLICY_PATH"
# main's own policy allows bash, and opencode shows it: exit 5, no reviewer.
setup
on_main "printf '{\"agent\":{\"plan\":{\"permission\":{\"*\":\"deny\",\"bash\":\"allow\"}}}}\n' >$POLICY_PATH"
git -C "$T/w" fetch -q origin
jq '(.[] | select(.id == "plan") | .permissions) += [{"action":"bash","resource":"*","effect":"allow"}]' "$T/debug.json" >"$T/debug.new"
mv "$T/debug.new" "$T/debug.json"
review
expect "main allows bash: exit 5 (was $rc)" [ "$rc" -eq 5 ]
expect "main allows bash: no reviewer" no_reviewer_called
# An "ask" after the last deny isn't read-only either.
setup
jq '(.[] | select(.id == "plan") | .permissions) += [{"action":"edit","resource":"*","effect":"ask"}]' "$T/debug.json" >"$T/debug.new"
mv "$T/debug.new" "$T/debug.json"
review
expect "an ask after the deny: exit 5 (was $rc)" [ "$rc" -eq 5 ]
result 2 "the clone: no remote, no ignored files, and main's opencode policy, checked"

# ---- 3. The base ------------------------------------------------------------------------------

setup
on_main "echo main-only >main-only.txt"
git -C "$T/w" fetch -q origin
review
r=$(run_dir)
expect "exit 0 (was $rc)" [ "$rc" -eq 0 ]
expect "the diff holds only the branch's commit" cmp -s "$r/diff.patch" <(git -C "$T/w" diff "$BASE" "$HEAD_SHA")
expect "the diff has src/a.txt" grep -q '^+++ b/src/a.txt$' "$r/diff.patch"
expect "the diff hasn't main's new file" bash -c "! grep -q main-only '$r/diff.patch'"
expect "codex's base is the merge base, not origin/main" [ "$(arg_after codex --base)" = "$BASE" ]
result 3 "the base is the merge base"

# ---- 4. A clean run isn't a write -------------------------------------------------------------

setup
commit_on_branch "cp $POLICY_PATH opencode.json"
review
expect "a tracked opencode.json the same as main's policy: exit 0 (was $rc)" [ "$rc" -eq 0 ]
result 4 "a clean run isn't a write"

# ---- 5. Refusals ------------------------------------------------------------------------------

setup
echo changed >>"$T/w/src/a.txt"
review
expect "a changed tracked file: exit 2 (was $rc)" [ "$rc" -eq 2 ]
expect "a changed tracked file: the message" out_has "agent-review: commit first: the reviewers see only commits"
expect "a changed tracked file: no reviewer" no_reviewer_called
setup
echo new >"$T/w/untracked.txt"
review
expect "an untracked file: exit 2 (was $rc)" [ "$rc" -eq 2 ]
expect "an untracked file: no reviewer" no_reviewer_called
setup
echo x >"$T/w/ignored.log"
review
expect "only an ignored file: it runs, exit 0 (was $rc)" [ "$rc" -eq 0 ]
setup
git -C "$T/w" reset -q --hard main
review
expect "no commits since the base: exit 3 (was $rc)" [ "$rc" -eq 3 ]
expect "no commits since the base: the message" out_has "agent-review: nothing to review"
expect "no commits since the base: no reviewer" no_reviewer_called
# status.showUntrackedFiles=no can't hide an untracked file.
setup
git -C "$T/w" config status.showUntrackedFiles no
echo new >"$T/w/untracked.txt"
review
expect "showUntrackedFiles=no: exit 2 (was $rc)" [ "$rc" -eq 2 ]
result 5 "refusals: uncommitted changes, and nothing to review"

# ---- 6. Failures ------------------------------------------------------------------------------

setup
act codex <<'EOF'
rc=1
EOF
act claude <<'EOF'
sleep 10
EOF
rc=0
(cd "$T/w" && AGENT_REVIEW_TIME=2s PATH=$PATHS bash "$script") >"$T/out" 2>&1 || rc=$?
r=$(run_dir)
expect "one failed, one timed out: exit 0 (was $rc)" [ "$rc" -eq 0 ]
expect "codex: failed (exit 1)" summary_has "| codex | gpt-test | failed (exit 1) |"
expect "claude: timed out" summary_has "| claude | default | timed out |"
for n in "${OC_NAMES[@]}"; do
  expect "$n's report is there" grep -q 'a finding' "$r/$n.out"
done
setup
act codex <<'EOF'
rc=1
EOF
act claude <<'EOF'
rc=1
EOF
act opencode-run <<'EOF'
rc=1
EOF
review
expect "every reviewer failed: exit 1 (was $rc)" [ "$rc" -eq 1 ]
# Interrupted: the reviewers are stopped, the clone removed, and it exits 143.
setup
act codex <<'EOF'
echo "$$" >"$STUB_T/codex.pid"
sleep 60
EOF
rc=0
(cd "$T/w" && exec env PATH="$PATHS" bash "$script") >"$T/out" 2>&1 &
p=$!
for _ in $(seq 100); do [ -s "$T/codex.pid" ] && break; sleep 0.1; done
sleep 0.5
kill -TERM "$p"
wait "$p" || rc=$?
expect "interrupted: exit 143 (was $rc)" [ "$rc" -eq 143 ]
expect "interrupted: the message" out_has "interrupted (TERM)"
expect "interrupted: the clone is gone" [ ! -e "$(run_dir)/repo" ]
expect "interrupted: the reviewer was stopped" bash -c "! kill -0 \$(cat '$T/codex.pid') 2>/dev/null"
# Interrupted during setup, while it clones: the run folder's clone is removed too.
setup
# bash runs the trap when the command it's waiting on ends, so the clone's own step finishes first.
act git-clone <<'EOF'
touch "$STUB_T/cloning"
sleep 2
EOF
rc=0
(cd "$T/w" && exec env PATH="$T/gitwrap:$PATHS" bash "$script") >"$T/out" 2>&1 &
p=$!
for _ in $(seq 100); do [ -e "$T/cloning" ] && break; sleep 0.1; done
kill -TERM "$p"
wait "$p" || rc=$?
expect "interrupted while cloning: exit 143 (was $rc)" [ "$rc" -eq 143 ]
expect "interrupted while cloning: the message" out_has "interrupted (TERM)"
expect "interrupted while cloning: no clone left" [ ! -e "$(run_dir)/repo" ]
expect "interrupted while cloning: no reviewer" no_reviewer_called
result 6 "failures: a failed reviewer and a timed-out one don't stop the others"

# ---- 7. Writes are caught ---------------------------------------------------------------------

# write_case <description> <act file> <action> <text the output names>
write_case() {
  setup
  [ "$2" = none ] || printf '%s\n' "$3" >"$T/act/$2"
  [ -z "${PRE:-}" ] || commit_on_branch "$PRE"
  review
  expect "$1: exit 4 (was $rc)" [ "$rc" -eq 4 ]
  expect "$1: the output names it ($4)" out_has "$4"
}
write_case "opencode writes a new ignored file" opencode-run 'echo x >written.log' "written.log"
write_case "codex commits in the clone" codex 'git commit -q --allow-empty -m "test: x"' ".git/"
write_case "codex appends to .git/config" codex 'printf "[x]\n\ty = 1\n" >>.git/config' ".git/config"
PRE="echo old >keep.log && git add -f keep.log" write_case "a file matching an ignore rule edited" codex 'echo more >>keep.log' "keep.log"
write_case "a tracked file deleted" claude 'rm src/a.txt' "src/a.txt"
write_case "a new opencode.json in the clone" codex 'echo "{}" >opencode.json' "opencode.json"
# shellcheck disable=SC2016 # expanded by the stub, which knows the run folder
write_case "the run folder's policy edited" opencode-run 'echo >>"$OPENCODE_CONFIG"' "policy.json changed"
write_case "a new symlink in the clone's .git" codex 'ln -s /tmp .git/hooks/pre-commit' "new or changed entry: l"
write_case "a chmod in the clone's .git" codex 'chmod +x .git/HEAD' "new or changed entry: f"
write_case "an empty folder removed from the clone's .git" codex 'rmdir .git/refs/tags' "removed or changed entry: d"
write_case "the clone's .git/config deleted" codex 'rm .git/config' ".git/config was deleted"
write_case "opencode's policy check writes in the clone" opencode-debug 'touch probe.txt' "probe.txt"
# shellcheck disable=SC2016 # expanded by the stub, which knows the checkout
write_case "claude writes a new file in the checkout" claude 'touch "$STUB_CHECKOUT/new.txt"' "checkout: git status changed"
# A pack touched, as git does when it "freshens" one it already has, isn't a write.
setup
act codex <<'EOF'
touch .git/objects/pack/*.pack
EOF
review
expect "a freshened pack: exit 0 (was $rc)" [ "$rc" -eq 0 ]
# A branch that tracks opencode.json as a symlink to a file outside the clone.
setup
echo outside >"$T/outside.json"
commit_on_branch "ln -s '$T/outside.json' opencode.json"
act opencode-debug <<'EOF'
cp "$OPENCODE_CONFIG" "$STUB_T/seen-policy.json"
EOF
review
expect "a symlinked opencode.json: exit 0 (was $rc)" [ "$rc" -eq 0 ]
expect "a symlinked opencode.json: the outside file is unchanged" [ "$(cat "$T/outside.json")" = outside ]
expect "a symlinked opencode.json: opencode's policy is main's" cmp -s "$T/seen-policy.json" "$repo/$POLICY_PATH"
# No opencode: its three reviewers fail, and the others run.
setup
rm "$T/bin/opencode"
review
expect "no opencode: exit 0 (was $rc)" [ "$rc" -eq 0 ]
expect "no opencode: codex and claude ran" bash -c "[ -d '$T/calls/codex' ] && [ -d '$T/calls/claude' ]"
expect "no opencode: each opencode reviewer failed" [ "$(grep -c "failed (opencode's policy couldn't be checked)" "$(run_dir)/summary.md")" -eq "${#OC_NAMES[@]}" ]
# A branch's opencode.json is never loaded: it stays as committed, and opencode is told to skip it.
setup
commit_on_branch "printf '{\"agent\":{\"plan\":{\"permission\":{\"*\":\"allow\"}}}}\n' >opencode.json"
act codex <<'EOF'
cp opencode.json "$STUB_T/clone-opencode.json"
EOF
review
expect "the branch's opencode.json: exit 0 (was $rc)" [ "$rc" -eq 0 ]
expect "the branch's opencode.json: the clone has it as committed" cmp -s "$T/clone-opencode.json" "$T/w/opencode.json"
# A commit during the run, and a new untracked file in the checkout: exit 4, not 6.
setup
act codex <<'EOF'
git -C "$STUB_CHECKOUT" commit -q --allow-empty -m "test: moved"
touch "$STUB_CHECKOUT/planted.sh"
EOF
review
expect "moved, with a new untracked file: exit 4 (was $rc)" [ "$rc" -eq 4 ]
expect "moved, with a new untracked file: it's named" out_has "planted.sh"
result 7 "writes are caught, in the clone and the checkout"

# ---- 8. Two runs at once ----------------------------------------------------------------------

setup
act codex <<'EOF'
sleep 1
EOF
(cd "$T/w" && PATH=$PATHS bash "$script") >"$T/out1" 2>&1 &
p1=$!
(cd "$T/w" && PATH=$PATHS bash "$script") >"$T/out2" 2>&1 &
p2=$!
rc1=0 rc2=0
wait "$p1" || rc1=$?
wait "$p2" || rc2=$?
mapfile -t dirs < <(find "$T/state/agent-review" -mindepth 1 -maxdepth 1 -type d)
expect "both exit 0 (were $rc1, $rc2)" [ "$rc1/$rc2" = 0/0 ]
expect "two run folders" [ "${#dirs[@]}" -eq 2 ]
for d in "${dirs[@]}"; do
  expect "${d##*/}: the clone is gone" [ ! -e "$d/repo" ]
  expect "${d##*/}: the reports, diff.patch, and summary.md are kept" \
    bash -c "[ -s '$d/codex.out' ] && [ -s '$d/claude.out' ] && [ -s '$d/diff.patch' ] && [ -s '$d/summary.md' ]"
done
result 8 "two runs at once"

[ "$failures" -eq 0 ]
