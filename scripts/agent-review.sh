#!/usr/bin/env bash
# Reviews a branch's commits since main with five agent reviewers at once, read-only, in one
# throwaway clone, and saves their reports. It doesn't judge the findings: the agent that runs it
# does (the next-ticket skill, step 3).
#
#   scripts/agent-review.sh [--base <ref>]     # from the repo root of a branch's checkout
#
# Spec: docs/features/0010-agent-pr-reviews.md; the step numbers below are its. The reviewers:
# codex (its default model), claude (its default), and opencode once per model in refine-ticket's
# candidate list.
#
# Exit codes: 0 at least one reviewer finished and nothing was written; 1 none finished;
# 2 uncommitted changes; 3 nothing to review; 4 something was written during the run; 5 opencode's
# permissions aren't read-only; 6 the checkout's head moved; 7 the setup failed before any
# reviewer started; 130 or 143 interrupted (INT or TERM). 4 wins over 6, 6 over 5, and all three
# over 0 and 1.
set -uo pipefail

# Git's variables that say where the repo is (GIT_DIR, GIT_INDEX_FILE, and the others git lists),
# set when this runs from a git hook, would point every git command at the repo being committed,
# the clone's included. Other git variables, such as the author's name, are kept.
for v in $(git rev-parse --local-env-vars 2>/dev/null); do unset "$v"; done

self_dir=$(cd "$(dirname "$0")" && pwd)
prompt_file=$self_dir/agent-review/opencode.md
models_file=$self_dir/../.agents/skills/refine-ticket/reviewers.md
POLICY_PATH=.agents/skills/refine-ticket/opencode-reviewer.json
REVIEW_TIME=${AGENT_REVIEW_TIME:-15m}

say() { echo "agent-review: $*" >&2; }
run=
setup_failed() { # setup_failed <message>: exit 7, with the run folder removed
  say "$*"
  [ -z "$run" ] || rm -rf "$run"
  exit 7
}

base_ref=origin/main
case $# in
  0) ;;
  2)
    [ "$1" = --base ] || setup_failed "usage: agent-review.sh [--base <ref>]"
    base_ref=$2
    ;;
  *) setup_failed "usage: agent-review.sh [--base <ref>]" ;;
esac

# ---- 1. Pin what's reviewed -------------------------------------------------------------------

head=$(git rev-parse --verify -q HEAD) || setup_failed "no HEAD: run it in a branch's checkout"
ref=$(git rev-parse --verify -q "$base_ref^{commit}") || setup_failed "--base $base_ref doesn't name a commit"
main=$(git rev-parse --verify -q "origin/main^{commit}") || setup_failed "no origin/main"
base=$(git merge-base "$ref" "$head") || setup_failed "no merge base of $base_ref and HEAD"
checkout=$(pwd -P)

# -unormal, so a status.showUntrackedFiles=no setting can't hide a new file.
if [ -n "$(git --no-optional-locks status --porcelain --untracked-files=normal)" ]; then
  say "commit first: the reviewers see only commits"
  exit 2
fi
if [ "$base" = "$head" ]; then
  say "nothing to review"
  exit 3
fi

# The reviewers' names, and each opencode name's model.
models=()
if [ -f "$models_file" ]; then
  # shellcheck disable=SC2016 # the backticks are sed's, around each model in the list
  while IFS= read -r m; do models+=("$m"); done < <(
    sed -n '/^## opencode.s candidate models/,/^## /s/^[0-9][0-9]*\. `\([^`]*\)`.*/\1/p' "$models_file")
fi
[ "${#models[@]}" -gt 0 ] || setup_failed "no opencode models in $models_file"
names=(codex claude)
declare -A model_of=()
for m in "${models[@]}"; do
  n=opencode-$(printf '%s' "${m#*/}" | tr -c 'A-Za-z0-9._-' -)
  [ -z "${model_of[$n]+x}" ] || setup_failed "two models get the reviewer name $n: ${model_of[$n]} and $m"
  names+=("$n")
  model_of[$n]=$m
done

# ---- 2. The run folder ------------------------------------------------------------------------

# A relative XDG_STATE_HOME is ignored, as the XDG spec says: it would put the run folder in the
# checkout, and every path after a cd would point somewhere else.
state_home=${XDG_STATE_HOME:-}
case $state_home in /*) ;; *) state_home=$HOME/.local/state ;; esac
state=$state_home/agent-review
mkdir -p "$state" 2>/dev/null || setup_failed "couldn't make $state"
candidate=$state/$(date -u +%Y%m%dT%H%M%SZ)-$$
mkdir "$candidate" 2>/dev/null || setup_failed "couldn't make the run folder $candidate"
run=$candidate
clone=$run/repo

# Interrupted from here on: stop the reviewers (each stops its own child, see review), remove the
# clone, and exit. Set before the clone, so an interrupt during setup cleans up too.
# shellcheck disable=SC2329 # called from the traps below
interrupted() { # interrupted <signal> <status>
  local j
  for j in $(jobs -p); do kill -TERM "$j" 2>/dev/null; done
  wait
  rm -rf "$clone"
  say "interrupted ($1): the reviewers were stopped, and the clone removed; the reports so far are in $run"
  exit "$2"
}
trap 'interrupted INT 130' INT
trap 'interrupted TERM 143' TERM

# ---- 3. The clone ---------------------------------------------------------------------------

git clone -q --no-local --no-checkout . "$clone" 2>"$run/clone.err" ||
  setup_failed "the clone failed: $(cat "$run/clone.err")"
if ! git -C "$clone" checkout -q --detach "$head" 2>"$run/clone.err"; then
  if ! git -C "$clone" cat-file -e "$head^{commit}" 2>/dev/null; then
    say "the checkout moved before the review started: $head is gone"
    rm -rf "$run"
    exit 6
  fi
  setup_failed "the clone couldn't check out $head: $(cat "$run/clone.err")"
fi
git -C "$clone" remote remove origin 2>/dev/null || setup_failed "couldn't remove the clone's remote"
[ "$(git -C "$clone" rev-parse HEAD)" = "$head" ] || setup_failed "the clone's HEAD isn't $head"

# ---- 4. opencode's permissions, from main, outside the clone ------------------------------------

# opencode runs with OPENCODE_DISABLE_PROJECT_CONFIG=1 and OPENCODE_CONFIG=<this file>, so it
# reads no config from the branch: no opencode.json, and no .opencode/ plugins, which would run as
# the user when opencode starts. The clone stays exactly the commit.
git show "$main:$POLICY_PATH" >"$run/policy.json" 2>"$run/clone.err" ||
  setup_failed "couldn't read $POLICY_PATH from origin/main: $(cat "$run/clone.err")"
policy_hash=$(sha256sum <"$run/policy.json")
opencode_env=(env -u GH_TOKEN -u GITHUB_TOKEN OPENCODE_DISABLE_PROJECT_CONFIG=1 "OPENCODE_CONFIG=$run/policy.json")

# ---- 5. Before (the baseline comes before anything else runs in the clone) ----------------------

st() { git -C "$1" --no-optional-locks status --porcelain --ignored --untracked-files=normal; }
# hash_files <out>: the SHA-256 and path of every regular file in the clone, its .git included
# (.git/index aside, which a reviewer's own git status may refresh), NUL-terminated. By content,
# not by time: git "freshens" a pack it already has by touching it, which changes nothing.
hash_files() {
  (cd "$clone" && find . -type f ! -path ./.git/index -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum -z --) >"$1"
}
# list_entries <out>: every entry in the clone but .git/index, with its type, mode, and link
# target, so a new symlink, folder, or FIFO, or a chmod, shows too.
list_entries() {
  (cd "$clone" && find . ! -path ./.git/index -printf '%y %m %p -> %l\0' | LC_ALL=C sort -z) >"$1"
}
st "$clone" >"$run/clone.before" || setup_failed "git status failed in the clone"
st "$checkout" >"$run/checkout.before" || setup_failed "git status failed in the checkout"
hash_files "$run/files.before" || setup_failed "couldn't read the clone's files"
list_entries "$run/entries.before" || setup_failed "couldn't list the clone's files"

# ---- 6. The policy opencode will really use ----------------------------------------------------

# After the defaults, the last "* * deny" must be followed only by denies and by allows of read,
# grep, glob, and list. jq 1.6 or later (IN).
opencode_ok=yes
policy_unsafe=no
if ! command -v opencode >/dev/null; then
  opencode_ok=no
elif ! (cd "$clone" && "${opencode_env[@]}" timeout --kill-after=10s 2m \
  opencode debug agents --standalone </dev/null >"$run/opencode-agents.json" 2>"$run/opencode-agents.err"); then
  opencode_ok=no
elif ! jq -e 'map(select(.id == "plan")) | length == 1' "$run/opencode-agents.json" >/dev/null 2>&1; then
  opencode_ok=no
elif ! jq -e '
    (map(select(.id == "plan"))[0].permissions | map([.action, .resource, .effect])) as $r
    | ([$r | to_entries[] | select(.value == ["*", "*", "deny"]) | .key] | last) as $i
    | $i != null and ($r[$i + 1:] | all(.[2] == "deny" or (.[2] == "allow" and (.[0] | IN("read", "grep", "glob", "list")))))
  ' "$run/opencode-agents.json" >/dev/null 2>&1; then
  policy_unsafe=yes
fi

# ---- 7. The diff for opencode, outside the clone --------------------------------------------

git -C "$clone" diff "$base" "$head" >"$run/diff.patch" 2>"$run/clone.err" ||
  setup_failed "couldn't make the diff: $(cat "$run/clone.err")"

# ---- 8. The reviewers -----------------------------------------------------------------------

# review <name>: runs one reviewer from the clone, with its time limit, and records its status.
# On TERM (from an interrupt), it stops its own child first, whether or not $! is known yet.
review() {
  local n=$1 rc=0 t0 t1 pid
  # shellcheck disable=SC2154 # $BASHPID is bash's, the subshell's own pid
  trap 'pkill -TERM -P "$BASHPID" 2>/dev/null; exit 143' TERM
  local cmd=()
  case $n in
    codex)
      cmd=(env -u GH_TOKEN -u GITHUB_TOKEN timeout --kill-after=1m "$REVIEW_TIME"
        codex review -c 'sandbox_mode="read-only"' -c 'approval_policy="never"' --base "$base") ;;
    claude)
      # --setting-sources user: no project or local settings, so no hook from the branch runs.
      cmd=(env -u GH_TOKEN -u GITHUB_TOKEN timeout --kill-after=1m "$REVIEW_TIME"
        claude -p "/code-review high $base...$head" --effort high --setting-sources user
        --permission-mode plan --strict-mcp-config) ;;
    *)
      cmd=("${opencode_env[@]}" timeout --kill-after=1m "$REVIEW_TIME"
        opencode run --standalone --agent plan -m "${model_of[$n]}" -f "$run/diff.patch" "$(cat "$prompt_file")") ;;
  esac
  t0=$(date +%s)
  (cd "$clone" && exec "${cmd[@]}") </dev/null >"$run/$n.out" 2>"$run/$n.err" &
  pid=$!
  wait "$pid" || rc=$?
  t1=$(date +%s)
  case $rc in
    0) echo finished ;;
    124 | 137) echo "timed out" ;;
    *) echo "failed (exit $rc)" ;;
  esac >"$run/$n.status"
  echo "$((t1 - t0))s" >"$run/$n.time"
}

if [ "$policy_unsafe" = no ]; then
  for n in "${names[@]}"; do
    if [ "${n#opencode-}" != "$n" ] && [ "$opencode_ok" = no ]; then
      echo "failed (opencode's policy couldn't be checked)" >"$run/$n.status"
      echo "0s" >"$run/$n.time"
      continue
    fi
    if [ "${n#opencode-}" != "$n" ] && [ ! -f "$prompt_file" ]; then
      echo "failed (no $prompt_file)" >"$run/$n.status"
      echo "0s" >"$run/$n.time"
      continue
    fi
    review "$n" &
  done
  wait
fi
trap - INT TERM

# ---- 9. After -------------------------------------------------------------------------------

writes=()
# A check that can't run is a failed check, not a clean one.
hash_files "$run/files.after" || writes+=("clone: couldn't hash its files afterwards")
# Each record is "<64 hex digits>  ./<path>".
declare -A before_hash=() after_hash=()
while IFS= read -r -d '' line; do before_hash[${line:66}]=${line:0:64}; done <"$run/files.before"
while IFS= read -r -d '' line; do after_hash[${line:66}]=${line:0:64}; done <"$run/files.after"
for f in "${!after_hash[@]}"; do
  [ "${before_hash[$f]-}" = "${after_hash[$f]}" ] || writes+=("clone: ${f#./} was written")
done
for f in "${!before_hash[@]}"; do
  [ -n "${after_hash[$f]+x}" ] || writes+=("clone: ${f#./} was deleted")
done
if list_entries "$run/entries.after"; then
  while IFS= read -r -d '' e; do
    writes+=("clone: new or changed entry: $e")
  done < <(LC_ALL=C comm -z -13 "$run/entries.before" "$run/entries.after")
  while IFS= read -r -d '' e; do
    writes+=("clone: removed or changed entry: $e")
  done < <(LC_ALL=C comm -z -23 "$run/entries.before" "$run/entries.after")
else
  writes+=("clone: couldn't list its files afterwards")
fi
if ! st "$clone" >"$run/clone.after"; then
  writes+=("clone: git status failed afterwards")
elif ! cmp -s "$run/clone.before" "$run/clone.after"; then
  writes+=("clone: git status changed: $(diff "$run/clone.before" "$run/clone.after" | sed -n 's/^[<>] //p' | tr '\n' ' ')")
fi
[ "$(sha256sum <"$run/policy.json")" = "$policy_hash" ] || writes+=("run folder: policy.json changed")

moved=
now=$(git -C "$checkout" rev-parse -q --verify HEAD 2>/dev/null || echo none)
st "$checkout" >"$run/checkout.after" || writes+=("checkout: git status failed afterwards")
if [ "$now" = "$head" ]; then
  if ! cmp -s "$run/checkout.before" "$run/checkout.after"; then
    writes+=("checkout: git status changed: $(diff "$run/checkout.before" "$run/checkout.after" | sed -n 's/^[<>] //p' | tr '\n' ' ')")
  fi
else
  # A commit can change the rest of the status (git add -f of an ignored file), but it never
  # makes a new untracked file.
  new_untracked=$(LC_ALL=C comm -13 <(grep '^?? ' "$run/checkout.before" | LC_ALL=C sort) \
    <(grep '^?? ' "$run/checkout.after" | LC_ALL=C sort) | tr '\n' ' ')
  [ -z "$new_untracked" ] || writes+=("checkout: new untracked files while HEAD moved: $new_untracked")
  moved="the checkout moved during the run: the review is of $head, and HEAD is now $now"
fi

# ---- 10. The summary ------------------------------------------------------------------------

finished=0
{
  echo "# Agent review"
  echo
  echo "| Reviewer | Model | Status | Time | Report |"
  echo "|---|---|---|---|---|"
  for n in "${names[@]}"; do
    case $n in
      codex) model=$(sed -n 's/^model: *//p' "$run/codex.err" 2>/dev/null | head -n 1) ;;
      claude) model=default ;;
      *) model=${model_of[$n]} ;;
    esac
    status=$(cat "$run/$n.status" 2>/dev/null || echo "not started")
    [ "$status" != finished ] || finished=$((finished + 1))
    echo "| $n | ${model:-unknown} | $status | $(cat "$run/$n.time" 2>/dev/null || echo -) | $run/$n.out |"
  done
  echo
  echo "Base: $base"
  echo "Head: $head"
  [ -z "$moved" ] || { echo; echo "$moved"; }
  if [ "$policy_unsafe" = yes ]; then
    echo
    echo "opencode's permissions on origin/main aren't read-only: no reviewer ran. See $run/opencode-agents.json."
  fi
  if [ "${#writes[@]}" -gt 0 ]; then
    echo
    echo "Something was written during the run (by a reviewer, or by something else in the checkout):"
    printf -- '- %s\n' "${writes[@]}"
  fi
} >"$run/summary.md"
cat "$run/summary.md"
echo
echo "Run folder: $run"

# ---- 11. Cleanup ----------------------------------------------------------------------------

rm -rf "$clone"

[ "${#writes[@]}" -eq 0 ] || exit 4
[ -z "$moved" ] || exit 6
[ "$policy_unsafe" = no ] || exit 5
[ "$finished" -gt 0 ] || exit 1
exit 0
