#!/usr/bin/env bash
# The runner: builds the next ready ticket into a PR, with Claude Code in headless mode.
#
#   scripts/agent-run.sh          # one run: one step for the runner's own ticket, then exit
#   scripts/agent-run.sh check    # check the tools, the sandbox, and the App's key; change nothing
#
# One run (see docs/features/0007-agent-runner.md for the whole design):
#   1. Take the lock, so only one run works at a time on this machine.
#   2. Find its work: its own claim branches on origin (Claimed-By: runner-<machine id>).
#      An open PR means it's in review: exit. A branch with no PR means a run died while
#      building it: stop for help. Otherwise, claim the next free ready ticket and build it.
#   3. Build: the agent builds it and commits; the runner runs the checks itself, in a bwrap
#      sandbox with no network, up to 3 tries; then it pushes and opens the PR as the App.
#   4. Whenever it can't go on, it stops for help: it saves the work, pushes it, and opens a
#      draft PR with the label needs-help whose description says why.
#
# The runner keeps no state between runs: the state is the ticket's branch, its PR, and the
# PR's labels, on GitHub. It works in its own clone, never in the user's checkout, and reads
# nothing it trusts from that clone: its prompts and Claude settings come from scripts/agent-run/
# beside this script, and the commitlint config from origin/main.
#
# Exit codes: 0 done (including "nothing to do" and "stopped for help"), 1 failed: see the log.
set -euo pipefail

# Git's own variables, set when this runs from a git hook, would point every git command at
# another repo instead of the runner's clone.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_PREFIX
# Git may only use https (the repo's URL), whatever a config says: no ext:: or other transport
# that runs a command. The tests set file instead, for their local origin.
export GIT_ALLOW_PROTOCOL=${GIT_ALLOW_PROTOCOL:-https}

# ---- Constants -----------------------------------------------------------------------------

OWNER=JD-cookie
REPO=Test01
BOT_LOGIN='jd-cookie-agent[bot]'
TRIES=3                     # tries to get the checks green, then stop for help
OUTPUT_LINES=200            # lines of a failed check's output given to the fix try and the PR
KEEP_DAYS=30                # days run logs and run folders are kept (one with saved work stays)
LABEL_RUN="agent-run"       # quoted: ShellCheck reads a bare a-b as arithmetic (SC2100)
LABEL_HELP=needs-help
# The first line of a stop's PR description, which find_work recognizes.
STOP_MARK='**The runner stopped for help.**'
DESC_MAX=60000              # GitHub's limit on a PR's description is 65,536 characters
REASON_MAX=5000
# Claude's usage limit, recognized only when claude also exits non-zero (case-insensitive,
# extended regular expressions, matched against the last 20 lines of its output).
LIMIT_PATTERNS=('usage limit reached' 'hit your limit' 'limit reached.*resets')
# The last line of a stop's text, before its output: a draft PR's, and an open PR's comment's.
DRAFT_LAST_LINE='Fix what is needed by hand, then remove the needs-help label and mark this PR ready for review.'
PR_LAST_LINE='Fix what is needed by hand, then remove the needs-help label to let the runner go on. Removing it resets the round count.'

# The review step (see "Review step" in docs/features/0007-agent-runner.md).
ROUND_LIMIT=5               # rounds before needs-help; removing the label starts the count again
WAIT_LIMIT=3600             # seconds: for CI, a Qodo request, a failing push, Qodo's "busy" comment
QODO_QUIET=600              # seconds Qodo's review comment must be unchanged to count as settled
CI_WORKFLOWS='["CI", "PR title"]'  # the workflows CI waits for, as JSON
QODO_LOGIN='qodo-code-review[bot]'
QODO_REQUESTS=2             # requests for a Qodo review per PR (ticket 0012): never a third
BEHIND_MAIN="the branch is behind main, and Qodo is asked next"  # step 4's round reason
REPORT_MAX=60000            # a round's report, under GitHub's 65,536 characters
MARKER_MAX=30000            # characters of a round's encoded marker
REPLIES_MAX=20000           # bytes of the agent's .agent/replies.json
PRIOR_MAX=100000            # characters of the earlier rounds' reports in a round's prompt
REVIEW_OUT_MAX=40000        # characters of each reviewer's report in a round's prompt
MARK_PREFIX='<!-- jd-cookie-agent v1 '

# Time limits. The AGENT_RUN_*_TIME and AGENT_RUN_KILL_AFTER overrides are for the tests only.
AGENT_TIME=${AGENT_RUN_AGENT_TIME:-45m}
CHECK_TIME=${AGENT_RUN_CHECK_TIME:-20m}
TITLE_TIME=${AGENT_RUN_TITLE_TIME:-2m}
AGENT_KILL=${AGENT_RUN_KILL_AFTER:-1m}
CHECK_KILL=${AGENT_RUN_KILL_AFTER:-1m}
TITLE_KILL=${AGENT_RUN_KILL_AFTER:-10s}

# ---- Paths ---------------------------------------------------------------------------------

self_dir=$(cd "$(dirname "$0")" && pwd)
prompts=$self_dir/agent-run
token_sh=$self_dir/agent-token.sh
# The review script and the two files it reads beside itself (ticket 0010). AGENT_RUN_REVIEW
# names a stub instead, for the tests only.
review_sh=${AGENT_RUN_REVIEW:-$self_dir/agent-review.sh}
review_files=("$self_dir/agent-review.sh" "$self_dir/agent-review/opencode.md" "$self_dir/../.agents/skills/refine-ticket/reviewers.md")
data=${XDG_DATA_HOME:-$HOME/.local/share}/jd-cookie-agent
clone=$data/repo
state=${XDG_STATE_HOME:-$HOME/.local/state}/jd-cookie-agent
# The secret folders: masked in the sandbox, and denied to the agent by its Claude settings.
config=${XDG_CONFIG_HOME:-$HOME/.config}/jd-cookie-agent
gh_config=${GH_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/gh}
ssh_dir=$HOME/.ssh
npm_cache=${npm_config_cache:-$HOME/.npm}
# For the tests only: AGENT_RUN_ORIGIN (the clone's origin) and AGENT_RUN_MACHINE_ID_FILE.
origin_url=${AGENT_RUN_ORIGIN:-https://github.com/$OWNER/$REPO.git}
machine_id_file=${AGENT_RUN_MACHINE_ID_FILE:-/etc/machine-id}

# ---- Helpers -------------------------------------------------------------------------------

log() { printf '%s %s\n' "$(date -u +%H:%M:%S)" "$*"; }
fail() { log "error: $*"; exit 1; }

# Runs "$@" without the token, the credential helper, or VALKEY_URL in its environment: for
# claude, npm, the checks, and the title check.
no_token() {
  env -u GH_TOKEN -u GIT_CONFIG_COUNT -u GIT_CONFIG_KEY_0 -u GIT_CONFIG_VALUE_0 \
    -u GIT_CONFIG_KEY_1 -u GIT_CONFIG_VALUE_1 -u VALKEY_URL "$@"
}

# A new App token, for the next group of GitHub calls and pushes. git gets it through a
# credential helper set in the environment only, never in the clone's config or a file.
new_token() {
  local t
  t=$("$token_sh" 3>&1 1>&2) || fail "making the App's token failed (see above)"
  export GH_TOKEN=$t
  export GIT_CONFIG_COUNT=2
  export GIT_CONFIG_KEY_0=credential.helper GIT_CONFIG_VALUE_0=
  export GIT_CONFIG_KEY_1=credential.helper
  # shellcheck disable=SC2016 # expanded by the shell git starts for the helper, not here
  # It answers only "get" requests for https://github.com, the repo's host.
  export GIT_CONFIG_VALUE_1='!f() { [ "$1" = get ] || exit 0; ok=; while read -r l && [ -n "$l" ]; do [ "$l" = host=github.com ] && ok=1; done; [ -n "$ok" ] && { echo username=x-access-token; echo "password=$GH_TOKEN"; }; }; f'
}

# Removes the token and the credential helper from the runner's environment, so nothing runs
# with them until the next new_token.
drop_token() {
  unset GH_TOKEN GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0 GIT_CONFIG_KEY_1 GIT_CONFIG_VALUE_1
}

# gh, always against this repo's API. Logs the call (never the token) and its exit code.
gh_api() {
  local rc=0
  gh api "$@" || rc=$?
  # To stderr, so a caller's $(…) doesn't swallow it. The arguments hold no secrets.
  [ "$rc" -eq 0 ] || log "gh api $*: exit $rc" >&2
  return "$rc"
}

# The runner's own git commands in the clone. The agent can edit .git/config, so they run no
# hooks and no fsmonitor, and the config itself is rewritten (write_config) before them.
git_c() { git -C "$clone" -c core.hooksPath=/dev/null -c core.fsmonitor=false "$@"; }

# Writes the clone's .git/config and .git/info/exclude from scratch, with only what the runner
# needs: origin, and husky's hook path for the agent's own commits. Anything the agent or a
# check wrote there (an insteadOf rewrite, a push URL, an include, a hook path) is gone. It's
# written, not copied back, because a saved copy would be a file the agent could edit too.
write_config() {
  # .git must be the clone's own folder: if the agent made it a symlink, the writes below would
  # land in whatever folder it points to.
  if [ -L "$clone/.git" ] || [ ! -d "$clone/.git" ]; then
    fail "the clone's .git isn't a folder (a symlink, or missing): not using it"
  fi
  # rm first: if the agent made one a symlink, writing through it would change its target.
  [ ! -L "$clone/.git/info" ] || rm -f "$clone/.git/info"
  rm -f "$clone/.git/config" "$clone/.git/info/exclude"
  cat >"$clone/.git/config" <<EOF
[core]
	repositoryformatversion = 0
	filemode = true
	bare = false
	logallrefupdates = true
	hooksPath = .husky/_
[remote "origin"]
	url = $origin_url
	fetch = +refs/heads/*:refs/remotes/origin/*
EOF
  mkdir -p "$clone/.git/info"
  printf '%s\n' '.agent/' >"$clone/.git/info/exclude"
  # .git/commondir would point git at another folder's config, objects, and refs.
  rm -f "$clone/.git/commondir"
  local common
  common=$(git -C "$clone" rev-parse --path-format=absolute --git-common-dir) &&
    [ "$(realpath "$common")" = "$(realpath "$clone/.git")" ] ||
    fail "the clone's git folder points somewhere else ($common): not using it"
}

# Copies the agent's files (.agent/pr.md, .agent/stop.md, and a round's round.md, replies.json,
# and reviewers.json) to $agent_files, and reads them only from there. Only a regular file with one link counts: a symlink (to /proc/self/environ, say)
# or a hard link (to the App's key) would make the runner read something else. Run it with no
# token in the environment, since a file the runner reads can't then hold one.
take_agent_files() {
  rm -rf "$agent_files"
  mkdir -p "$agent_files"
  local f rc
  for f in pr.md stop.md round.md replies.json reviewers.json; do
    # node opens the file without following a symlink (O_NOFOLLOW), checks the file it opened
    # (fstat), and reads from that same descriptor, so nothing can be swapped in between a
    # check and the copy. O_NONBLOCK: opening a FIFO doesn't wait for a writer, and fstat then
    # refuses it; timeout is a last guard against anything else that blocks. Exit 2: no file.
    rc=0
    timeout 30s node -e '
      const fs = require("fs"), path = require("path");
      const [dir, name, dest] = process.argv.slice(1);
      let d;
      try { d = fs.lstatSync(dir); } catch { process.exit(2); }
      if (!d.isDirectory()) process.exit(1);
      let fd;
      try { fd = fs.openSync(path.join(dir, name), fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW | fs.constants.O_NONBLOCK); }
      catch (e) { process.exit(e.code === "ENOENT" ? 2 : 1); }
      const s = fs.fstatSync(fd);
      if (!s.isFile() || s.nlink !== 1) process.exit(1);
      fs.writeFileSync(dest, fs.readFileSync(fd));
    ' "$clone/.agent" "$f" "$agent_files/$f" || rc=$?
    if [ "$rc" -ne 0 ] && [ "$rc" -ne 2 ]; then
      rm -f "$agent_files/$f"
      log "ignoring .agent/$f: it isn't a regular file with one link"
      : >"$agent_files/$f.refused"
    fi
  done
}

# Pushes HEAD to the branch $1 without hooks: the agent can edit .husky/, and a hook it added
# would run while the token is in the environment. Prints git's output. Exit code is git's.
push_branch() {
  git_c push -q origin "HEAD:refs/heads/$1" 2>&1
}

# Fills a template's {{NAME}} placeholders. Arguments: template, destination, then NAME and a
# value, or NAME and @file to read the value from a file. Values aren't re-scanned.
fill() {
  node -e '
    const fs = require("fs");
    const [src, dest, ...pairs] = process.argv.slice(1);
    const values = {};
    for (let i = 0; i < pairs.length; i += 2) {
      const v = pairs[i + 1];
      values[pairs[i]] = v.startsWith("@") ? fs.readFileSync(v.slice(1), "utf8") : v;
    }
    const out = fs.readFileSync(src, "utf8").replace(/\{\{([A-Z_]+)\}\}/g,
      (m, k) => (k in values ? values[k] : m));
    fs.writeFileSync(dest, out);
  ' "$@"
}

# ---- The sandbox ---------------------------------------------------------------------------

# Sets SANDBOX to the command that runs a command in bwrap: the file system read-only except
# the clone, a private /tmp, and the npm cache; empty folders over the secret folders; its own
# process list and an empty network. The token, the credential helper, and VALKEY_URL are
# removed from its environment. An array, not a function, so timeout can run it.
sandbox_cmd() {
  SANDBOX=(env -u GH_TOKEN -u GIT_CONFIG_COUNT -u GIT_CONFIG_KEY_0 -u GIT_CONFIG_VALUE_0
    -u GIT_CONFIG_KEY_1 -u GIT_CONFIG_VALUE_1 -u VALKEY_URL
    bwrap --ro-bind / / --dev /dev --proc /proc)
  local d
  for d in "$config" "$gh_config" "$ssh_dir"; do
    [ -d "$d" ] && SANDBOX+=(--tmpfs "$d")
  done
  # The clone is writable, but its .git isn't: a check can't add a push URL or a hook.
  SANDBOX+=(--tmpfs /tmp --bind "$clone" "$clone")
  [ -e "$clone/.git" ] && SANDBOX+=(--ro-bind "$clone/.git" "$clone/.git")
  [ -d "$npm_cache" ] && SANDBOX+=(--bind "$npm_cache" "$npm_cache")
  SANDBOX+=(--unshare-pid --unshare-net --die-with-parent --chdir "$clone" env AGENT_RUN_IN_SANDBOX=1)
}

# ---- Checking the setup --------------------------------------------------------------------

# Prints a line per check, and returns 1 if any failed. Writes nothing outside a temporary
# folder, and changes nothing on GitHub.
setup_checks() {
  local bad=0 c tmp
  for c in claude gh node npm curl openssl flock bwrap git timeout codex opencode jq; do
    if command -v "$c" >/dev/null; then echo "ok: $c is on PATH"; else echo "FAIL: $c isn't on PATH"; bad=1; fi
  done
  # The review script needs jq's IN, from 1.6: without it every opencode reviewer fails, and the
  # review run still exits 0.
  if command -v jq >/dev/null; then
    local jqv
    jqv=$(jq --version 2>/dev/null || true)
    if [[ $jqv =~ ^jq-([0-9]+)\.([0-9]+) ]] &&
      { [ "${BASH_REMATCH[1]}" -gt 1 ] || { [ "${BASH_REMATCH[1]}" -eq 1 ] && [ "${BASH_REMATCH[2]}" -ge 6 ]; }; }; then
      echo "ok: $jqv"
    else
      echo "FAIL: jq 1.6 or later is needed, found ${jqv:-no version}"; bad=1
    fi
  fi
  # The review run's script, and the files it reads beside itself, beside this script.
  for c in "${review_files[@]}"; do
    if [ -f "$c" ]; then echo "ok: $c exists"; else echo "FAIL: $c is missing"; bad=1; fi
  done
  # The checks run ShellCheck (npm run check, and the hook on the claim commit), which must be
  # the version lint-shell.sh pins. Read from beside this script, like the prompts.
  local lint_out
  if lint_out=$(bash "$self_dir/lint-shell.sh" --version-only 2>&1); then
    echo "ok: shellcheck $(sed -n 's/^SHELLCHECK_VERSION=//p' "$self_dir/lint-shell.sh")"
  else
    echo "FAIL: $lint_out"; bad=1
  fi
  if command -v bwrap >/dev/null; then
    tmp=$(mktemp -d)
    echo probe >"$tmp/agent-run-probe-secret"
    if bwrap --ro-bind / / --dev /dev --proc /proc --tmpfs "$tmp" --unshare-pid --unshare-net \
      cat "$tmp/agent-run-probe-secret" >/dev/null 2>&1; then
      echo "FAIL: bwrap didn't hide a file (it could read $tmp/agent-run-probe-secret)"; bad=1
    else
      echo "ok: bwrap hides a masked folder"
    fi
    rm -rf "$tmp"
    # /proc/net/dev lists the sandbox's own interfaces. /sys/class/net would show the host's.
    local ifaces
    if ifaces=$(bwrap --ro-bind / / --dev /dev --proc /proc --unshare-pid --unshare-net \
      cat /proc/net/dev 2>/dev/null | awk -F: 'NR > 2 { gsub(/ /, "", $1); print $1 }'); then
      if [ "$ifaces" = lo ]; then
        echo "ok: bwrap has no network (only lo)"
      else
        echo "FAIL: bwrap's network isn't empty: $(printf '%s' "$ifaces" | tr '\n' ' ')"; bad=1
      fi
    else
      echo "FAIL: bwrap couldn't start a sandbox with --unshare-net"; bad=1
    fi
  fi
  if [ ! -f "$config/app.pem" ]; then
    echo "FAIL: the App's private key is missing: $config/app.pem"; bad=1
  elif [ "$(stat -c %a "$config/app.pem")" != 600 ]; then
    echo "FAIL: $config/app.pem has mode $(stat -c %a "$config/app.pem"): it must be 600"; bad=1
  else
    echo "ok: $config/app.pem exists, with mode 600"
  fi
  if grep -q '^APP_CLIENT_ID=.' "$config/app.env" 2>/dev/null; then
    echo "ok: $config/app.env sets APP_CLIENT_ID"
  else
    echo "FAIL: $config/app.env must set APP_CLIENT_ID"; bad=1
  fi
  if [ "$bad" -eq 0 ]; then
    local t
    if t=$("$token_sh" 3>&1 1>&2) && [ -n "$t" ]; then
      echo "ok: made a token for the App"
      # The review step's push-time call. GitHub's docs don't name the permission it needs, so a
      # missing one shows here, not in the first round.
      local code
      code=$(GH_TOKEN=$t gh api -i "repos/$OWNER/$REPO/activity?per_page=1" 2>/dev/null | awk 'NR == 1 { print $2 }') || code=
      if [ "$code" = 200 ]; then
        echo "ok: the App can read the repo's activity"
      else
        echo "FAIL: the App's token couldn't read repos/$OWNER/$REPO/activity (HTTP ${code:-error})"; bad=1
      fi
    else
      echo "FAIL: couldn't make a token for the App (see above)"; bad=1
    fi
  fi
  return "$bad"
}

# ---- The PR --------------------------------------------------------------------------------

# Creates the labels this run needs, if they don't exist yet.
ensure_labels() {
  local have name
  have=$(gh_api --paginate "repos/$OWNER/$REPO/labels?per_page=100" --jq '.[].name') ||
    fail "couldn't list the repo's labels"
  for name in "$@"; do
    # A here-string, not a pipe: grep -q stops at the first match, which under pipefail would
    # fail a long writer with SIGPIPE.
    grep -qxF -- "$name" <<<"$have" && continue
    log "creating the label $name"
    gh_api -X POST "repos/$OWNER/$REPO/labels" -f name="$name" -f color=ededed \
      -f description="Set by the runner, scripts/agent-run.sh" >/dev/null || fail "couldn't create the label $name"
  done
}

# Opens a PR from the branch $1. $2 is a file with the title, $3 a file with the body, $4 is
# true for a draft, and the rest are its labels. The title, body, and draft go in one call;
# labels are added after it.
open_pr() {
  local branch=$1 title_file=$2 body_file=$3 draft=$4
  shift 4
  new_token
  ensure_labels "$@"
  local req number label_args=()
  req=$(mktemp)
  node -e '
    const fs = require("fs");
    const [t, b, head, draft, out] = process.argv.slice(1);
    fs.writeFileSync(out, JSON.stringify({ title: fs.readFileSync(t, "utf8").trim(),
      body: fs.readFileSync(b, "utf8"), head, base: "main", draft: draft === "true" }));
  ' "$title_file" "$body_file" "$branch" "$draft" "$req"
  number=$(gh_api -X POST "repos/$OWNER/$REPO/pulls" --input "$req" --jq .number) ||
    { rm -f "$req"; fail "opening the PR failed"; }
  rm -f "$req"
  for label in "$@"; do label_args+=(-f "labels[]=$label"); done
  gh_api -X POST "repos/$OWNER/$REPO/issues/$number/labels" "${label_args[@]}" >/dev/null ||
    fail "PR #$number is open, but adding its labels failed"
  log "opened PR #$number ($(tr -d '\n' <"$title_file"))"
}

# ---- The agent and the checks --------------------------------------------------------------

# Runs the agent once. $1 is the try number, $2 the filled prompt. Its output goes to the log
# and to $run/agent-<try>.out. Returns claude's exit code (124 or 137 when it timed out).
run_agent() {
  local try=$1 prompt=$2 rc=0
  rm -rf "$clone/.agent"
  mkdir -p "$clone/.agent"
  log "try $try of $TRIES: running the agent"
  (cd "$clone" && no_token timeout --kill-after="$AGENT_KILL" "$AGENT_TIME" \
    claude -p --strict-mcp-config --settings "$run/settings.json" <"$prompt" 9>&-) \
    2>&1 | tee "$run/agent-$try.out" || rc=$?
  log "the agent exited with $rc"
  return "$rc"
}

# Prints the line of the agent's output that shows Claude's usage limit, or returns 1.
limit_line() {
  local p line
  for p in "${LIMIT_PATTERNS[@]}"; do
    if line=$(tail -n 20 "$1" | grep -iE -- "$p" | tail -n 1) && [ -n "$line" ]; then
      printf '%s\n' "$line"
      return 0
    fi
  done
  return 1
}

# Checks a title with commitlint and main's config, in the sandbox. Output goes to $2.
title_check() {
  local title=$1 out=$2
  # .agent/ is the agent's: if it made the folder or the file a symlink, writing through it would
  # change something else. So both are made fresh.
  if [ -L "$clone/.agent" ] || [ ! -d "$clone/.agent" ]; then rm -rf "$clone/.agent"; mkdir -p "$clone/.agent"; fi
  rm -rf "$clone/.agent/commitlint.config.mjs"
  git_c show origin/main:commitlint.config.mjs >"$clone/.agent/commitlint.config.mjs" ||
    { echo "couldn't read commitlint.config.mjs on origin/main" >"$out"; return 1; }
  sandbox_cmd
  # shellcheck disable=SC2016 # expanded by the sh inside the sandbox
  timeout --kill-after="$TITLE_KILL" "$TITLE_TIME" \
    "${SANDBOX[@]}" AGENT_RUN_TITLE="$title" sh -c \
    'printf "%s\n" "$AGENT_RUN_TITLE" | ./node_modules/.bin/commitlint --config .agent/commitlint.config.mjs' \
    >"$out" 2>&1 9>&-
}

# The checks after a try. Returns 0 if everything passes; otherwise leaves what failed in $1.
# $2 is "round" in a review round: then the agent's round files are checked instead of a build's
# pr.md, and pr.md is optional.
checks() {
  local out=$1 mode=${2:-build} head status rc=0
  # A fresh index from HEAD: an assume-unchanged or skip-worktree flag the agent set would
  # otherwise hide a changed file (a package.json whose check is "true") from git status.
  git_c read-tree HEAD || { echo "git read-tree HEAD failed" >"$out"; return 1; }
  status=$(git_c status --porcelain) || { echo "git status failed" >"$out"; return 1; }
  if [ -n "$status" ]; then
    { echo "The clone has changes that aren't committed. Commit them, or remove them:"; echo "$status"; } >"$out"
    return 1
  fi
  head=$(git_c rev-parse HEAD)
  log "running npm run check in the sandbox"
  sandbox_cmd
  (timeout --kill-after="$CHECK_KILL" "$CHECK_TIME" "${SANDBOX[@]}" npm run check 9>&-) >"$out" 2>&1 || rc=$?
  if [ "$rc" -ne 0 ]; then
    [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ] && echo "npm run check ran out of time ($CHECK_TIME) and was stopped." >>"$out"
    log "npm run check failed (exit $rc)"
    return 1
  fi
  if [ "$mode" = round ]; then
    round_files_ok "$out" || return 1
  else
    build_files_ok "$out" || return 1
  fi
  status=$(git_c status --porcelain)
  if [ -n "$status" ] || [ "$(git_c rev-parse HEAD)" != "$head" ]; then
    { echo "The checks changed the clone, so they didn't test what would be pushed:"; echo "$status"; } >"$out"
    return 1
  fi
  return 0
}

# A build's pr.md: a title, and a body that starts with the Ticket line.
build_files_ok() {
  local out=$1
  if ! first_line "$agent_files/pr.md" >/dev/null; then
    if [ -e "$agent_files/pr.md.refused" ]; then
      echo "The agent's .agent/pr.md isn't a regular file with one link (a symlink or a hard link), so it doesn't count. Write it as a plain file." >"$out"
    else
      echo "The agent didn't write .agent/pr.md, or its first line (the PR's title) is empty." >"$out"
    fi
    return 1
  fi
  # One awk reads the file, with no pipe for pipefail to trip on when the body is long.
  local want="Ticket: $ticket (docs/tickets/$ticket.md)" got
  got=$(awk 'NR > 1 && $0 !~ /^[[:space:]]*$/ { sub(/[[:space:]]+$/, ""); print; exit }' "$agent_files/pr.md")
  local size
  size=$(node -e 'const fs = require("fs"); const t = fs.readFileSync(process.argv[1], "utf8"); const i = t.indexOf("\n"); process.stdout.write(String(i < 0 ? 0 : [...t.slice(i + 1)].length))' "$agent_files/pr.md")
  if [ "$size" -gt "$DESC_MAX" ]; then
    echo "The PR body in .agent/pr.md has $size characters: keep it under $DESC_MAX (GitHub's limit is 65,536). Put long output in the ticket doc's Delivery and review instead." >"$out"
    return 1
  fi
  if [ "$got" != "$want" ]; then
    echo "The PR body in .agent/pr.md (after the title) must start with the line: $want, as next-ticket step 3 says. Its first line is: ${got:-(none)}" >"$out"
    return 1
  fi
  log "checking the PR's title with commitlint"
  if ! title_check "$(first_line "$agent_files/pr.md")" "$out.title"; then
    { echo "The PR title in .agent/pr.md fails commitlint, with main's config:"; cat "$out.title"; } >"$out"
    log "the title check failed"
    return 1
  fi
}

# A round's files (see "The agent's files" in the runner's spec): round.md, replies.json with one
# reply per collected inline comment ($run/inline-ids.json), reviewers.json after a review run
# ($run/summaries.json), and an optional pr.md whose first line is a title commitlint accepts.
round_files_ok() {
  local out=$1 f msg size
  for f in round.md replies.json reviewers.json pr.md; do
    if [ -e "$agent_files/$f.refused" ]; then
      echo "The agent's .agent/$f isn't a regular file with one link (a symlink or a hard link), so it doesn't count. Write it as a plain file." >"$out"
      return 1
    fi
  done
  if [ ! -f "$agent_files/round.md" ] || ! grep -q '[^[:space:]]' "$agent_files/round.md"; then
    echo "The agent didn't write .agent/round.md, or it's empty." >"$out"
    return 1
  fi
  if [ ! -f "$agent_files/replies.json" ]; then
    echo "The agent didn't write .agent/replies.json. Write [] if there's no inline comment to reply to." >"$out"
    return 1
  fi
  size=$(wc -c <"$agent_files/replies.json")
  if [ "$size" -gt "$REPLIES_MAX" ]; then
    echo ".agent/replies.json has $size bytes: keep it at most $REPLIES_MAX. Make the replies shorter: the details belong in round.md." >"$out"
    return 1
  fi
  if [ "$(jq -s length "$agent_files/replies.json" 2>/dev/null)" != 1 ]; then
    msg="it must hold exactly one JSON value, an array"
  elif ! msg=$(jq -r --slurpfile ids "$run/inline-ids.json" '
      if type != "array" then "it must be a JSON array"
      elif any(.[]; type != "object" or (.comment_id | type) != "number" or (.body | type) != "string" or (.body | test("\\S") | not))
        then "each entry must be an object with a numeric comment_id and a non-empty body"
      elif (map(.comment_id) | sort) != ($ids[0] | sort)
        then "it must have exactly one reply for each inline comment listed in the prompt, and no others: \($ids[0] | sort | map(tostring) | join(", ") | if . == "" then "none" else . end). It has: \(map(.comment_id | tostring) | join(", ") | if . == "" then "none" else . end)"
      else empty end' "$agent_files/replies.json" 2>&1); then
    msg="it isn't valid JSON"
  fi
  if [ -n "$msg" ]; then
    echo ".agent/replies.json: $msg." >"$out"
    return 1
  fi
  if [ -f "$run/summaries.json" ]; then
    if [ ! -f "$agent_files/reviewers.json" ]; then
      echo "The agent didn't write .agent/reviewers.json, with one object per reviewer in each review run's summary." >"$out"
      return 1
    fi
    if [ "$(jq -s length "$agent_files/reviewers.json" 2>/dev/null)" != 1 ]; then
      msg="it must hold exactly one JSON value, an array"
    elif ! msg=$(jq -r --slurpfile exp "$run/summaries.json" '
        def count: type == "number" and . >= 0 and . == floor;
        $exp[0] as $e
        | if type != "array" or any(.[]; type != "object") then "it must be a JSON array of objects"
          elif ([.[] | [.attempt, .reviewer]] | sort) != ([$e[] | [.attempt, .reviewer]] | sort)
            then "it must have exactly one object for each reviewer in each summary, by attempt and reviewer: \([$e[] | "\(.attempt) \(.reviewer)"] | join(", "))"
          else
            . as $got
            | [$e[] as $x | ($got[] | select(.attempt == $x.attempt and .reviewer == $x.reviewer)) as $o
               | if $o.model != $x.model or $o.status != $x.status
                   then "\($x.reviewer) in run \($x.attempt) must have the summary'"'"'s model and status: \($x.model), \($x.status)"
                 elif $x.counts and ([$o.kept, $o.answered, $o.dropped, $o.only] | all(count) | not)
                   then "\($x.reviewer) in run \($x.attempt) finished: its kept, answered, dropped, and only must be non-negative integers"
                 else empty end] | first // empty
          end' "$agent_files/reviewers.json" 2>&1); then
      msg="it isn't valid JSON"
    fi
    if [ -n "$msg" ]; then
      echo ".agent/reviewers.json: $msg." >"$out"
      return 1
    fi
  fi
  if [ -f "$agent_files/pr.md" ]; then
    if ! first_line "$agent_files/pr.md" >/dev/null; then
      echo "The first line of .agent/pr.md, the PR's new title, is empty. Leave pr.md out if the title stays." >"$out"
      return 1
    fi
    log "checking the new title with commitlint"
    if ! title_check "$(first_line "$agent_files/pr.md")" "$out.title"; then
      { echo "The new PR title in .agent/pr.md fails commitlint, with main's config:"; cat "$out.title"; } >"$out"
      log "the title check failed"
      return 1
    fi
  fi
}

# Prints the first line of a file if it's not empty, or returns 1.
first_line() {
  local l
  [ -f "$1" ] && l=$(head -n 1 "$1") && [ -n "${l// /}" ] && printf '%s\n' "$l"
}

# ---- Stopping for help ---------------------------------------------------------------------

# Saves the work, pushes it, and opens a draft PR with needs-help. $1 is the branch, $2 a file
# with the reason, $3 a file with output (may be empty or missing), $4 "refused" if GitHub
# refused the push (then nothing is pushed). Exits 0.
stop_for_help() {
  local branch=$1 reason=$2 output=${3:-} refused=${4:-}
  mkdir -p "$run"
  log "stopping for help: $(head -n 1 "$reason")"
  # The agent's files are read with no token in the environment (see take_agent_files). After a
  # try they're already copied; on the way from find_work they aren't yet.
  drop_token
  [ -d "$agent_files" ] || take_agent_files
  write_config
  new_token
  git_c fetch -q origin || fail "couldn't fetch origin"
  save_work "$branch"
  local base=$work_base
  local pushed_note=""
  if [ "$refused" != refused ] && { [ -z "$base" ] || [ -n "$(git_c rev-list "$base..HEAD")" ]; }; then
    local out
    if out=$(push_branch "$branch"); then
      log "pushed the work so far to $branch"
    else
      printf '%s\n' "$out"
      if grep -qiE 'refusing to allow .*workflow' <<<"$out"; then
        pushed_note="GitHub refused the push, because the branch changes a workflow. The branch on GitHub has only what was there before."
      else
        pushed_note="The push failed, so the branch on GitHub has only what was there before."
      fi
    fi
  elif [ "$refused" = refused ]; then
    pushed_note="Nothing was pushed: GitHub refuses the App's pushes that change .github/workflows/. The branch on GitHub has only what was there before."
  fi
  # The title: from pr.md if it passes the check, or a fallback.
  local title_file=$run/pr-title.txt body_file=$run/pr-body.txt pr_body=$run/agent-pr-body.txt
  : >"$pr_body"
  local t
  if t=$(first_line "$agent_files/pr.md") && title_check "$t" "$run/title-check.out"; then
    printf '%s\n' "$t" >"$title_file"
    tail -n +2 "$agent_files/pr.md" >"$pr_body"
  else
    printf 'chore(repo): build ticket %s\n' "$branch" >"$title_file"
    [ ! -f "$agent_files/pr.md" ] || cp "$agent_files/pr.md" "$pr_body"
  fi
  printf '%s\n' "$pushed_note" >"$run/push-note.txt"
  [ -n "$output" ] && [ -f "$output" ] || output=/dev/null
  compose_stop "$reason" "$output" "$pr_body" "$run/push-note.txt" "$DRAFT_LAST_LINE" /dev/null "" "$body_file"
  open_pr "$branch" "$title_file" "$body_file" true "$LABEL_RUN" "$LABEL_HELP"
  exit 0
}

# Saves the clone's work in the run folder, for the user to restore: base.txt, and
# commits.bundle and uncommitted.patch when there's something to save. Sets work_base (empty if
# HEAD shares no commit with origin) and work_saved (the files' names). $1 is the branch, and $2
# the folder (the run's folder by default).
save_work() {
  local branch=$1 run=${2:-$run}
  mkdir -p "$run"
  work_saved=()
  # The newest commit both HEAD and origin's branch have, so the bundle (if any) and the patch
  # rebuild HEAD exactly, even if origin's branch moved on while HEAD stayed behind.
  # If HEAD shares no commit with either (its history was rewritten), there's no base: base.txt
  # says "none", and the bundle holds HEAD's whole history.
  work_base=
  if git_c rev-parse -q --verify "refs/remotes/origin/$branch" >/dev/null; then
    work_base=$(git_c merge-base HEAD "origin/$branch") || work_base=
  fi
  [ -n "$work_base" ] || work_base=$(git_c merge-base HEAD origin/main) || work_base=
  echo "${work_base:-none}" >"$run/base.txt"
  work_saved+=(base.txt)
  if [ -z "$work_base" ]; then
    git_c bundle create -q "$run/commits.bundle" HEAD
    work_saved+=(commits.bundle)
  elif [ -n "$(git_c rev-list "$work_base..HEAD")" ]; then
    git_c bundle create -q "$run/commits.bundle" "$work_base..HEAD"
    work_saved+=(commits.bundle)
  fi
  git_c add -A
  if ! git_c diff --cached --quiet HEAD; then
    git_c diff --cached --binary HEAD >"$run/uncommitted.patch"
    work_saved+=(uncommitted.patch)
  fi
  git_c reset -q
}

# Writes a stop's text to $8: the stop mark, the reason ($1, cut to REASON_MAX), the push note
# ($4), the run folder's line, the last line ($5), the reviewer rows ($6, if any), the output ($2,
# fenced), the agent's PR description ($3, if any), and the marker ($7, if any, at the very end).
# All under DESC_MAX characters: the output and the description are cut from their start to fit.
compose_stop() {
  # shellcheck disable=SC2016 # JavaScript, not shell: node reads it
  node -e '
    const fs = require("fs");
    const [reasonF, outputF, bodyF, noteF, lastLine, rowsF, marker, runDir, saved, max, reasonMax, out, stopMark] = process.argv.slice(1);
    const cutEnd = (s, n) => s.length <= n ? s : s.slice(0, n) + "\n\n(cut to " + n + " characters; the whole text is in the run folder)";
    const cutStart = (s, n) => s.length <= n ? s : "(the first " + (s.length - n) + " characters are cut; the whole text is in the run folder)\n" + s.slice(s.length - n);
    const reason = cutEnd(fs.readFileSync(reasonF, "utf8").trim(), +reasonMax);
    const note = fs.readFileSync(noteF, "utf8").trim();
    const rows = fs.readFileSync(rowsF, "utf8").trim();
    let head = stopMark + "\n\n" + reason + "\n\n" +
      (note ? note + "\n\n" : "") +
      "Run folder: `" + runDir + "`, with " + saved.split(" ").map(f => "`" + f + "`").join(", ") +
      ". To restore the work in a fresh clone: check out the commit in `base.txt` (if it says `none`, skip this: the bundle has the whole history); if `commits.bundle` is there, `git fetch <run folder>/commits.bundle HEAD` and `git checkout FETCH_HEAD`; if `uncommitted.patch` is there, `git apply` it.\n\n" +
      lastLine + "\n" + (rows ? "\n## Reviewers\n\n" + rows + "\n" : "");
    let output = fs.readFileSync(outputF, "utf8").trim();
    let body = fs.readFileSync(bodyF, "utf8").trim();
    // Fences in the output are escaped before anything is measured or cut, so the cut fits.
    const fence = s => "\n## Output\n\n```\n" + s + "\n```\n";
    const bodyPart = s => "\n## The agent\u2019s PR description\n\n" + s + "\n";
    const compose = (o, b) => head + (o ? fence(o) : "") + (b ? bodyPart(b) : "") + (marker ? "\n" + marker + "\n" : "");
    // Room for the output and the body: what is left after the head and the wrappers,
    // with space for the notes that say a text was cut.
    let left = +max - compose("x", "x").length - 400;
    let o = output.replace(/```/g, "` ` `"), b = body;
    if (o.length + b.length > left) {
      const half = Math.floor(left / 2);
      if (o.length <= half) b = cutStart(b, left - o.length);
      else if (b.length <= half) o = cutStart(o, left - b.length);
      else { o = cutStart(o, half); b = cutStart(b, left - half); }
    }
    const text = compose(o, b);
    if (text.length >= +max) throw new Error("the description is still too long: " + text.length);
    fs.writeFileSync(out, text);
  ' "$1" "$2" "$3" "$4" "$5" "$6" "$7" "$run" "${work_saved[*]}" "$DESC_MAX" "$REASON_MAX" "$8" "$STOP_MARK"
}

# Writes $1 to a reason file in the run folder and prints its path.
reason_file() {
  mkdir -p "$run"
  printf '%s\n' "$1" >"$run/reason.txt"
  printf '%s\n' "$run/reason.txt"
}

# ---- Finding its work ----------------------------------------------------------------------

# Makes sure the clone exists, with origin pointing at the repo.
ensure_clone() {
  if [ ! -d "$clone/.git" ]; then
    mkdir -p "$data"
    log "cloning $origin_url into $clone"
    git clone -q "$origin_url" "$clone" || fail "cloning failed"
  fi
  # .agent/ is ignored by the repo's .gitignore too; write_config keeps it ignored whatever the
  # branch says, and drops anything else the agent added to .git/info/exclude.
  write_config
}

# Looks at the runner's own claim branches. Exits if one has an open PR, stops for help on one
# with no PR, and returns if there's nothing in progress.
find_work() {
  git_c fetch -q --prune origin || fail "couldn't fetch origin"
  local heads b claim who prs
  heads=$(git_c ls-remote --heads origin) || fail "couldn't list origin's branches"
  for b in $(printf '%s\n' "$heads" | sed -n 's#.*refs/heads/\([0-9][0-9][0-9][0-9]-[a-z0-9-]*\)$#\1#p'); do
    # awk reads all of rev-list's output, so a long branch can't end it with SIGPIPE.
    claim=$(git_c rev-list --topo-order --reverse "origin/main..origin/$b" | awk 'NR == 1')
    [ -n "$claim" ] || continue
    who=$(git_c log -1 --format='%(trailers:key=Claimed-By,valueonly)' "$claim" | tr -d '[:space:]')
    [ "$who" = "$agent" ] || continue
    # Each line: number, state, whether it has agent-run, whether its description is a stop,
    # whether it's a draft, and whether it has needs-help.
    prs=$(gh_api --paginate "repos/$OWNER/$REPO/pulls?state=all&head=$OWNER:$b&per_page=100" \
      --jq ".[] | \"\\(.number) \\(.state) \\([.labels[]?.name] | index(\"$LABEL_RUN\") != null) \\((.body // \"\") | startswith(\"$STOP_MARK\")) \\(.draft // false) \\([.labels[]?.name] | index(\"$LABEL_HELP\") != null)\"") ||
      fail "couldn't list the PRs of $b"
    local open
    open=$(awk '$2 == "open" && !found { print; found = 1 }' <<<"$prs")
    if [ -n "$open" ]; then
      local n has_label stopped draft has_help
      read -r n _ has_label stopped draft has_help <<<"$open"
      # A PR whose labels call failed has neither label. Add them back, once: a PR that has
      # agent-run is left as it is, so a needs-help the user removed isn't added again.
      if [ "$has_label" = false ]; then
        local labels=(-f "labels[]=$LABEL_RUN")
        if [ "$stopped" = true ]; then labels+=(-f "labels[]=$LABEL_HELP"); has_help=true; fi
        log "PR #$n has no $LABEL_RUN label: adding its labels"
        ensure_labels "$LABEL_RUN" "$LABEL_HELP"
        gh_api -X POST "repos/$OWNER/$REPO/issues/$n/labels" "${labels[@]}" >/dev/null ||
          fail "adding the labels of PR #$n failed"
      fi
      # A draft is paused, whatever its labels, and a PR with needs-help waits for the user.
      # Either way no other ticket starts while it's open.
      if [ "$draft" = true ]; then
        log "PR #$n is a draft"
        exit 0
      fi
      if [ "$has_help" = true ]; then
        log "PR #$n is open"
        exit 0
      fi
      review_step "$n" "$b"
      # shellcheck disable=SC2317 # review_step always exits; this guards against a return
      exit 0
    elif [ -n "$prs" ]; then
      log "$b: its PR is closed or merged, skipping it"
    else
      log "$b has no PR: a run stopped while building it"
      local current
      current=$(git_c symbolic-ref -q --short HEAD || true)
      if [ "$current" != "$b" ]; then
        if git_c show-ref -q --verify "refs/heads/$b" &&
          [ -n "$(git_c rev-list "origin/$b..refs/heads/$b")" ]; then
          git_c switch -q -f "$b"
        else
          git_c switch -q -f -C "$b" "origin/$b"
        fi
      fi
      stop_for_help "$b" "$(reason_file "A run stopped while building this ticket. Its work so far is on this branch.")"
    fi
  done
}

# ---- Building ------------------------------------------------------------------------------

build() {
  log "updating the clone to origin/main"
  git_c switch -q -f -C main origin/main
  git_c reset -q --hard origin/main
  # -x: ignored files go too, so nothing an earlier ticket's agent left (a hook it hid from git,
  # an old .agent/pr.md) reaches this ticket's claim. npm ci reinstalls node_modules anyway.
  git_c clean -q -ffdx
  rm -rf "$clone/.agent"
  local b
  for b in $(git_c for-each-ref --format='%(refname:short)' refs/heads); do
    [ "$b" = main ] || git_c branch -q -D "$b"
  done
  local listed
  listed=$(cd "$clone" && scripts/ticket.sh list) || fail "scripts/ticket.sh list failed"
  if ! awk '$2 == "ready" && NF == 2 { found = 1 } END { exit !found }' <<<"$listed"; then
    log "no ready ticket"
    exit 0
  fi
  log "installing the clone's dependencies"
  local part
  for part in . server app; do
    (cd "$clone/$part" && no_token npm ci 9>&-) || fail "npm ci failed in $part"
  done
  write_config
  local out rc=0
  out=$( (cd "$clone" && scripts/ticket.sh claim next "$agent") 2>&1) || rc=$?
  printf '%s\n' "$out"
  case $rc in
    0) ;;
    3) log "no free ticket"; exit 0 ;;
    5) stop_for_help "$(git_c symbolic-ref --short HEAD)" "$(reason_file "$out")" ;;
    *) fail "the claim failed (exit $rc)" ;;
  esac
  ticket=$(git_c symbolic-ref --short HEAD)
  log "claimed $ticket"
  # From here until the push, nothing needs the token: the agent and the checks run without it.
  drop_token

  local try=1 prompt=$run/prompt.md failed=$run/failed.out last_pr=$run/last-pr.md rc
  fill "$prompts/build.md" "$prompt" TICKET "$ticket"
  while :; do
    rc=0
    # Filled again for every try: the filled copy is in a folder the agent could write.
    fill "$prompts/settings.json" "$run/settings.json" APP_CONFIG "$config" GH_CONFIG "$gh_config" SSH "$ssh_dir"
    run_agent "$try" "$prompt" || rc=$?
    write_config
    take_agent_files
    local line
    if [ "$rc" -ne 0 ] && line=$(limit_line "$run/agent-$try.out"); then
      stop_for_help "$ticket" "$(reason_file "Claude's usage limit was reached during try $try of $TRIES:
$line
The work so far is on this branch.")"
    fi
    if [ -s "$agent_files/stop.md" ]; then
      cp "$agent_files/stop.md" "$run/stop.md"
      stop_for_help "$ticket" "$run/stop.md"
    fi
    if [ "$rc" -ne 0 ]; then
      { echo "The agent exited with $rc$( [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ] && echo ", after its time limit ($AGENT_TIME)")."; tail -n "$OUTPUT_LINES" "$run/agent-$try.out"; } >"$failed"
    elif checks "$failed"; then
      break
    fi
    tail -n "$OUTPUT_LINES" "$failed" >"$failed.tail"
    mv "$failed.tail" "$failed"
    if [ "$try" -ge "$TRIES" ]; then
      stop_for_help "$ticket" "$(reason_file "The checks still fail after $TRIES tries.")" "$failed"
    fi
    if [ -f "$agent_files/pr.md" ]; then cp "$agent_files/pr.md" "$last_pr"; else echo "(missing)" >"$last_pr"; fi
    try=$((try + 1))
    fill "$prompts/fix-checks.md" "$prompt" TICKET "$ticket" TRY "$try" OUTPUT "@$failed" PR_MD "@$last_pr"
  done

  log "the checks pass: pushing $ticket"
  write_config
  new_token
  local push_out
  if ! push_out=$(push_branch "$ticket"); then
    printf '%s\n' "$push_out"
    if grep -qiE 'refusing to allow .*workflow' <<<"$push_out"; then
      stop_for_help "$ticket" "$(reason_file "This ticket changes a workflow, which the runner's App can't push.")" "" refused
    fi
    fail "the push failed"
  fi
  first_line "$agent_files/pr.md" >"$run/pr-title.txt"
  tail -n +2 "$agent_files/pr.md" >"$run/pr-body.txt"
  open_pr "$ticket" "$run/pr-title.txt" "$run/pr-body.txt" false "$LABEL_RUN"
}

# ---- The review step: records and reads ----------------------------------------------------

# For the runner's open PR that has no needs-help and isn't a draft ("Review step" in
# docs/features/0007-agent-runner.md; the step numbers below are its). Each run takes the PR one
# step: it finishes what the last run started, waits for CI (and for Qodo, while a request is
# pending), and runs a round when there's something new; with nothing new, the Qodo step asks Qodo
# for its review, or posts Ready. The records are the runner's own comments on the
# PR, each ending with a hidden marker that holds its fields as base64-encoded JSON.

# jq functions the review step's filters share. A marker counts only at the very end of a comment
# by the runner: one quoted earlier in a body is text. (\A and \z, since in jq's regular
# expressions ^ and $ match at every line.)
# A skip or a notice is a comment of its own. Qodo's review comment can say the same words (on
# PR #32 it said "the change was judged trivial and was not reviewed" under its heading), and then
# it's still the review comment: settled by its own rule, and collected whole. Qodo's other
# notices (a trial ending, say) start with their own <!-- qodo:… --> marker, and aren't findings.
# shellcheck disable=SC2016 # jq, not shell: jq expands its own $variables
JQ_LIB='
def mark: try ((.body // "") | capture("<!-- jd-cookie-agent v1 (?<d>[A-Za-z0-9+/=]+) -->\\s*\\z") | .d | @base64d | fromjson) catch empty;
def marked($bot): [.[] | select(.user.login == $bot) | . as $c | ($c | mark) as $m | select($m | type == "object") | $c + {m: $m}] | sort_by(.created_at, .id);
def unmarked: (.body // "") | sub("\\s*<!-- jd-cookie-agent v1 [A-Za-z0-9+/=]+ -->\\s*\\z"; "");
def secs: fromdateiso8601;
def is_request: (.body // "") | test("\\A\\s*/agentic_review(\\s|\\z)");
def ok_conclusion: . == "success" or . == "neutral" or . == "skipped";
def qodo_review: (.body // "") | contains("<h3>Code Review by Qodo</h3>");
def qodo_skip: (qodo_review | not) and ((.body // "") | test("judged trivial|<!-- qodo:billing-blocked -->|reviews are paused"));
def qodo_notice: (qodo_review | not) and ((.body // "") | test("\\A\\s*<!-- qodo:"));
def qodo_busy: (.body // "") | contains("Qodo is busy working");
def qodo_summary: (.body // "") | contains("<h3>PR Summary by Qodo</h3>");
def pushes: map(select(.activity_type == "push" or .activity_type == "force_push" or .activity_type == "branch_creation"));
def qodo_records($bot): [marked($bot)[] | select(.m.qodo != null)];
# When the window of the request $r ends: the next request on the PR, by any login, as [created_at,
# id], or null. A skip or a notice after it answers that request, not $r. Ids order comments posted
# in the same second.
def window_end($r): [.[] | select(is_request and ([.created_at, .id] > [$r.created_at, $r.id])) | [.created_at, .id]] | min;
def before_end($end): $end == null or ([.created_at, .id] < $end);
def counted($owner; $bot):
  [.[] | select(is_request and (.user.login == $owner or .user.login == $bot)) | {id, created_at}] as $on
  | ($on + [qodo_records($bot)[] | {id: .m.qodo, created_at: .m.at} | . as $x | select(all($on[]; .id != $x.id))])
  | unique_by(.id) | sort_by(.created_at, .id);
'

# GitHub's time now, as 2026-11-30T12:00:00Z: the Date header of an API call, never this
# machine's clock. AGENT_RUN_NOW replaces it, for the tests only.
github_now() {
  if [ -n "${AGENT_RUN_NOW:-}" ]; then printf '%s\n' "$AGENT_RUN_NOW"; return 0; fi
  local d
  d=$(gh_api -i "repos/$OWNER/$REPO" | tr -d '\r' |
    awk 'tolower($0) ~ /^date: / && !found { sub(/^[^:]*: */, ""); print; found = 1 }') || return 1
  [ -n "$d" ] || return 1
  date -u -d "$d" +%Y-%m-%dT%H:%M:%SZ
}
epoch() { date -u -d "$1" +%s; }

# Like gh_api, but returns 4 when GitHub answers 404 or 410: a deleted comment, an expired log.
gh_try() {
  local err rc=0
  err=$(mktemp)
  gh api "$@" 2>"$err" || rc=$?
  if [ "$rc" -ne 0 ]; then
    cat "$err" >&2
    log "gh api $*: exit $rc" >&2
    if grep -qE 'HTTP (404|410)' "$err"; then rc=4; fi
  fi
  rm -f "$err"
  return "$rc"
}

# read_list <API path> <name> [selector]: every page of a list, as one JSON array, in
# $gh_dir/<name>.json. The selector picks one page's items (".[]", or ".workflow_runs[]").
read_list() {
  gh_api --paginate "$1" --jq "${3:-.[]}" >"$gh_dir/$2.pages" || return 1
  jq -s . "$gh_dir/$2.pages" >"$gh_dir/$2.json"
}
read_comments() {
  read_list "repos/$OWNER/$REPO/issues/$pr/comments?per_page=100" comments ||
    fail "couldn't read PR #$pr's comments"
}
read_activity() {
  read_list "repos/$OWNER/$REPO/activity?ref=$branch&per_page=100" activity ||
    fail "couldn't read the activity of $branch"
}
read_timeline() {
  read_list "repos/$OWNER/$REPO/issues/$pr/timeline?per_page=100" timeline ||
    fail "couldn't read PR #$pr's timeline"
}
read_review_comments() {
  read_list "repos/$OWNER/$REPO/pulls/$pr/comments?per_page=100" review-comments ||
    fail "couldn't read PR #$pr's review comments"
}
# The PR itself, in $gh_dir/pr.json. Sets pr_state to "<state> <draft>", "open false" for an
# open PR that isn't a draft.
read_pr() {
  gh_api "repos/$OWNER/$REPO/pulls/$pr" >"$gh_dir/pr.json" || fail "couldn't read PR #$pr"
  pr_state=$(jq -r '"\(.state) \(.draft // false)"' "$gh_dir/pr.json")
}

# The hidden marker for a JSON object read from stdin.
marker() { printf '%s%s -->' "$MARK_PREFIX" "$(jq -r 'tojson | @base64')"; }

is_sha() { [[ $1 =~ ^[0-9a-f]{40}$ ]]; }
has_commit() { is_sha "$1" && git_c cat-file -e "$1^{commit}" 2>/dev/null; }
# Whether $1 is the branch's head on origin, or an ancestor of it.
on_branch() { has_commit "$1" && git_c merge-base --is-ancestor "$1" "origin/$branch"; }
# Whether $1 descends from $2 (or is $2).
descends() { has_commit "$1" && has_commit "$2" && git_c merge-base --is-ancestor "$2" "$1"; }
# Pushes $1 to the branch, only if the branch is still at $2: a compare-and-swap, never a
# force-push, since every caller checks that $1 descends from $2 first. No hooks (see push_branch).
lease_push() { git_c push -q --force-with-lease="refs/heads/$branch:$2" origin "$1:refs/heads/$branch" 2>&1; }

# Posts the file $1 as a comment on the PR, and prints its id.
post_comment() {
  local req=$gh_dir/post.json rc=0
  jq -Rs '{body: .}' "$1" >"$req"
  gh_api -X POST "repos/$OWNER/$REPO/issues/$pr/comments" --input "$req" --jq .id || rc=$?
  return "$rc"
}
# post_marked <text> <marker JSON>: posts the text with its marker, and prints the comment's id.
post_marked() {
  { printf '%s\n\n' "$1"; marker <<<"$2"; printf '\n'; } >"$gh_dir/body.md"
  post_comment "$gh_dir/body.md"
}

add_help_label() {
  ensure_labels "$LABEL_HELP"
  gh_api -X POST "repos/$OWNER/$REPO/issues/$pr/labels" -f "labels[]=$LABEL_HELP" >/dev/null ||
    fail "couldn't add $LABEL_HELP to PR #$pr"
  log "added $LABEL_HELP to PR #$pr"
}

# Reads the runner's records from $gh_dir/comments.json: $gh_dir/marked.json has every comment of
# the runner's with its marker (.m), oldest first; $gh_dir/reports.json has its round reports,
# newest first, each with whether its pushed commit is on the branch and whether its push was
# abandoned. A finished round is a report that's on the branch and not abandoned.
load_records() {
  jq --arg bot "$BOT_LOGIN" "$JQ_LIB"'marked($bot)' "$gh_dir/comments.json" >"$gh_dir/marked.json"
  local cid pushed on=()
  while read -r cid pushed; do
    if on_branch "$pushed"; then on+=("$cid"); fi
  done < <(jq -r '.[] | select(.m.id != null and .m.pushed != null) | "\(.id) \(.m.pushed)"' "$gh_dir/marked.json")
  jq --argjson on "$(printf '%s\n' "${on[@]}" | jq -R 'select(length > 0) | tonumber' | jq -s .)" '
    . as $all
    | [.[] | select(.m.id != null and .m.pushed != null)
       | . + {on_branch: (.id as $i | $on | index($i) != null),
              abandoned: (.m.id as $r | any($all[]; .m.abandoned == $r))}]
    | reverse' "$gh_dir/marked.json" >"$gh_dir/reports.json"
}
# The last finished round's report, as JSON, or nothing.
# Without its body: the record is passed to jq on a command line, and a report's body can be
# bigger than one argument may be (60,000 characters of CJK text is about 180 KB).
last_finished() { jq -c 'map(select(.on_branch and (.abandoned | not))) | first // empty | del(.body)' "$gh_dir/reports.json"; }
# Whether a finished round's agents reviewed the commit $1.
agent_reviewed() {
  jq -e --arg h "$1" 'any(.[]; .on_branch and (.abandoned | not) and .m.agents == $h)' "$gh_dir/reports.json" >/dev/null
}
# When needs-help was last removed from the PR, or nothing.
help_removed_at() {
  jq -r --arg l "$LABEL_HELP" '[.[] | select(.event == "unlabeled" and .label.name == $l) | .created_at] | max // empty' "$gh_dir/timeline.json"
}

# ---- The review step: Qodo's requests, CI, and stops ---------------------------------------

# Whether a Qodo request holds the runner (step 2), from $gh_dir's comments, activity, and
# reports, at GitHub's time $1. Only the newest counted request (the owner's or the App's, or one
# a Qodo record names) counts; it holds until Qodo settles after it (a skip or a notice; or its
# review comment, naming the head at the request's time, unchanged for QODO_QUIET with no "busy
# working" comment younger than WAIT_LIMIT), until it's WAIT_LIMIT old, or once a finished round
# collected its input after it. A request a Qodo record names is settled for good: Qodo rewrites
# its review comment's marker on every push, so the live comment can't tell any more.
qodo_pending() {
  local out line id login verdict=free
  out=$(jq -r --arg owner "$owner_login" --arg bot "$BOT_LOGIN" --arg q "$QODO_LOGIN" --arg now "$1" \
    --arg repo "$OWNER/$REPO" --argjson quiet "$QODO_QUIET" --argjson lim "$WAIT_LIMIT" \
    --slurpfile act "$gh_dir/activity.json" --slurpfile rep "$gh_dir/reports.json" "$JQ_LIB"'
    . as $all
    | ($now | secs) as $n
    | [.[] | select(is_request)] as $reqs
    | ($reqs[] | select(.user.login != $owner and .user.login != $bot) | "other \(.id) \(.user.login)"),
      ((counted($owner; $bot) | last) as $r
       | if $r == null then "free"
         elif any(qodo_records($bot)[]; .m.qodo == $r.id) then "free"
         elif $n - ($r.created_at | secs) >= $lim then "free"
         elif any($rep[0][]; .on_branch and (.abandoned | not) and .m.cutoff > $r.created_at) then "free"
         else
           ([$act[0] | pushes[] | select(.timestamp <= $r.created_at)] | sort_by(.timestamp) | last | .after?) as $at
           | ($all | window_end($r)) as $end
           | any($all[]; .user.login == $q and .created_at >= $r.created_at and before_end($end) and qodo_skip) as $skip
           | ([$all[] | select(.user.login == $q and qodo_review and .updated_at >= $r.created_at and $at != null
                 and ((.body // "") | contains("<!-- https://github.com/" + $repo + "/commit/" + $at + " -->")))]
              | sort_by(.updated_at) | last) as $rev
           | any($all[]; .user.login == $q and qodo_busy and $n - (.created_at | secs) < $lim) as $busy
           | if $skip then "free"
             elif $rev != null and $n - ($rev.updated_at | secs) >= $quiet and ($busy | not) then "free"
             else "pending \($r.id)" end
         end)' "$gh_dir/comments.json") || fail "couldn't read Qodo's requests"
  while IFS= read -r line; do
    case $line in
      other\ *)
        read -r _ id login <<<"$line"
        log "request $id by $login isn't the owner's: not waited for" ;;
      pending\ *)
        verdict=pending
        log "Qodo request ${line#pending } is pending" ;;
    esac
  done <<<"$out"
  [ "$verdict" = pending ]
}

# A link to the PR's comment $1.
comment_link() { printf 'https://github.com/%s/%s/pull/%s#issuecomment-%s' "$OWNER" "$REPO" "$pr" "$1"; }

# Posts the Qodo record of the newest counted request, if no record names it yet: what Qodo did
# with it, from the same read that found no request pending (call it only after qodo_pending
# returned free). A review of the head it asked about wins over a skip or a notice: one can come
# for another login's request, or for the account, after Qodo reviewed. The record is added to $gh_dir/comments.json as posted, so the rest of the run
# reads it with that read. $1 is GitHub's time of the read.
record_qodo() {
  local rec base text id
  rec=$(jq -c --arg owner "$owner_login" --arg bot "$BOT_LOGIN" --arg q "$QODO_LOGIN" --arg repo "$OWNER/$REPO" \
    --slurpfile act "$gh_dir/activity.json" "$JQ_LIB"'
    . as $all
    | (counted($owner; $bot) | last) as $r
    | if $r == null or any(qodo_records($bot)[]; .m.qodo == $r.id) then empty
      else
        ([$act[0] | pushes[] | select(.timestamp <= $r.created_at)] | sort_by(.timestamp) | last | .after?) as $at
        | ($all | window_end($r)) as $end
        | ([$all[] | select(.user.login == $q and .created_at >= $r.created_at and before_end($end) and qodo_skip)]
           | sort_by(.created_at, .id) | first) as $skip
        | ([$all[] | select(.user.login == $q and qodo_review and .updated_at >= $r.created_at and $at != null
              and ((.body // "") | contains("<!-- https://github.com/" + $repo + "/commit/" + $at + " -->")))]
           | sort_by(.updated_at) | last) as $rev
        | {qodo: $r.id, at: $r.created_at, head: $at}
          + if $rev != null then {result: "review", answer: $rev.id}
            elif $skip != null then {result: "skip", answer: $skip.id}
            else {result: "none", answer: null} end
      end' "$gh_dir/comments.json") || fail "couldn't read Qodo's requests"
  [ -n "$rec" ] || return 0
  base=$(comment_link "")
  # shellcheck disable=SC2016 # jq, not shell: jq expands its own $variables
  text=$(jq -r --arg base "$base" '
    ($base + (.qodo | tostring)) as $req
    | (if .answer == null then "" else $base + (.answer | tostring) end) as $ans
    | if .result == "review" then "Qodo reviewed \(.head) for the request \($req): \($ans)."
      elif .result == "skip" then "Qodo didn'"'"'t review \(.head // "the PR") for the request \($req): it skipped or posted a notice, \($ans)."
      else "Qodo didn'"'"'t answer the request \($req) within 60 minutes." end' <<<"$rec")
  id=$(post_marked "$text" "$rec") || fail "couldn't post Qodo's record for request $(jq -r .qodo <<<"$rec")"
  log "recorded Qodo's answer to request $(jq -r '"\(.qodo): \(.result)"' <<<"$rec")"
  jq --argjson id "$id" --arg bot "$BOT_LOGIN" --arg t "$1" --rawfile b "$gh_dir/body.md" \
    '. + [{id: $id, user: {login: $bot}, body: $b, created_at: $t, updated_at: $t}]' \
    "$gh_dir/comments.json" >"$gh_dir/comments.tmp" && mv "$gh_dir/comments.tmp" "$gh_dir/comments.json"
  load_records
}

# Every push in the review step checks the requests first, with a read made right before it. If
# one is pending, the run exits: its comment is on the PR, and a later run's step 1 makes the push.
# Otherwise Qodo's answer is recorded before the push, which makes Qodo rewrite its review comment.
hold_if_pending() { # hold_if_pending <what is pushed>
  local t
  read_comments
  read_activity
  load_records
  t=$(github_now) || fail "couldn't read GitHub's time"
  if qodo_pending "$t"; then
    log "a Qodo request is pending: $1 waits for a later run"
    exit 0
  fi
  record_qodo "$t"
}

# Reads the head's CI ($1) by step 2's rules, from its workflow runs, into $gh_dir/ci.json:
# done (every workflow in CI_WORKFLOWS has a run, every run of those is completed, and no rename
# came at or after the newest PR title run), failed (the failed jobs of the newest run per
# workflow), attempts (each run's run_attempt), newest_start, and earliest.
ci_eval() {
  read_list "repos/$OWNER/$REPO/actions/runs?head_sha=$1&per_page=100" runs '.workflow_runs[]' ||
    fail "couldn't read the workflow runs of $1"
  jq --arg b "$branch" --arg repo "$OWNER/$REPO" --argjson wf "$CI_WORKFLOWS" --arg sha "$1" \
    --slurpfile tl "$gh_dir/timeline.json" "$JQ_LIB"'
    [.[] | select(.head_sha == $sha and .event == "pull_request" and .head_branch == $b and .head_repository.full_name == $repo)] as $runs
    | ($runs | group_by(.name) | map(max_by(.run_started_at // .created_at))) as $latest
    | ([$tl[0][] | select(.event == "renamed") | .created_at] | max) as $ren
    | ([$runs[] | select(.name == "PR title") | .created_at] | max) as $ptc
    | {
        done: (($wf | all(. as $w | any($runs[]; .name == $w)))
               and ([$runs[] | select(.name | IN($wf[]))] | all(.status == "completed"))
               and ($ren == null or ($ptc != null and $ren < $ptc))),
        failed_runs: [$latest[] | select(.status == "completed" and (.conclusion | ok_conclusion | not)) | {id, name}],
        attempts: ($runs | map({key: (.id | tostring), value: .run_attempt}) | from_entries),
        newest_start: ([$runs[] | .run_started_at // empty] | max),
        earliest: ([$runs[] | .created_at] | min)
      }' "$gh_dir/runs.json" >"$gh_dir/ci.json" || fail "couldn't read the CI of $1"
  local id
  : >"$gh_dir/failed-jobs.lines"
  for id in $(jq -r '.failed_runs[].id' "$gh_dir/ci.json"); do
    read_list "repos/$OWNER/$REPO/actions/runs/$id/jobs?per_page=100" "jobs-$id" '.jobs[]' ||
      fail "couldn't read the jobs of workflow run $id"
    jq -c --argjson run "$id" "$JQ_LIB"'.[] | select(.conclusion | ok_conclusion | not) | {id, name, run: $run}' \
      "$gh_dir/jobs-$id.json" >>"$gh_dir/failed-jobs.lines"
  done
  jq -s . "$gh_dir/failed-jobs.lines" >"$gh_dir/failed-jobs.json"
  jq --slurpfile f "$gh_dir/failed-jobs.json" '. + {failed: $f[0], green: (.done and (.failed_runs | length == 0))}' \
    "$gh_dir/ci.json" >"$gh_dir/ci.tmp" && mv "$gh_dir/ci.tmp" "$gh_dir/ci.json"
}

# Stops for help on the open PR ("Changes to part 1" in the spec): saves the work, posts a stop
# comment, pushes the work (with a lease on the branch's head), then adds needs-help. The comment
# comes first, so the decision is on GitHub before anything else; a run that dies after it is
# finished by the next run's step 1. Arguments: the head the stop is about (if the PR is closed,
# a draft, or its branch isn't there anymore, the user has acted: the run exits without
# stopping), a file with the reason, optionally a file with output, "nopush" or "refused", and a
# file with reviewer rows. Exits 0.
stop_on_pr() {
  local expect=$1 reason=$2 output=${3:-} mode=${4:-} rows=${5:-}
  mkdir -p "$run"
  log "stopping for help: $(head -n 1 "$reason")"
  drop_token
  [ -d "$agent_files" ] || take_agent_files
  write_config
  new_token
  git_c fetch -q origin || fail "couldn't fetch origin"
  local at
  read_pr
  at=$(git_c rev-parse "origin/$branch")
  save_work "$branch"
  if [ "$pr_state" != "open false" ] || [ "$at" != "$expect" ]; then
    log "PR #$pr changed during the run ($pr_state, $branch at $at): not stopping, the user has acted. The work is in $run"
    exit 0
  fi
  local headc pushed=$at note=""
  headc=$(git_c rev-parse HEAD)
  if [ "$mode" = refused ]; then
    note="Nothing was pushed: GitHub refuses the App's pushes that change .github/workflows/. The branch on GitHub has only what was there before."
  elif [ "$mode" != nopush ] && [ "$headc" != "$at" ]; then
    if descends "$headc" "$at"; then
      pushed=$headc
    else
      note="Nothing was pushed: this run's commits don't build on the branch's head. They're in the run folder."
    fi
  fi
  printf '%s\n' "$note" >"$run/push-note.txt"
  [ -n "$output" ] && [ -f "$output" ] || output=/dev/null
  [ -n "$rows" ] && [ -f "$rows" ] || rows=/dev/null
  local m
  m=$(jq -n --arg b "$at" --arg p "$pushed" '{stop: 1, base: $b, pushed: $p}' | marker)
  compose_stop "$reason" "$output" /dev/null "$run/push-note.txt" "$PR_LAST_LINE" "$rows" "$m" "$run/stop-comment.md"
  post_comment "$run/stop-comment.md" >/dev/null || fail "couldn't post the stop comment on PR #$pr"
  if [ "$pushed" != "$at" ]; then
    hold_if_pending "the stop's push"
    local out
    if out=$(lease_push "$pushed" "$at"); then
      log "pushed the work so far to $branch"
    else
      printf '%s\n' "$out"
      log "the stop's push failed: the stop goes on without it"
    fi
  fi
  add_help_label
  exit 0
}

# Abandons the push of a report ($1, JSON) that a later run can't make: saves its commit in this
# run's folder, and posts "Agent round N's push was abandoned." with why ($2).
abandon_push() {
  local r=$1 why=$2 pushed round rid saved=""
  pushed=$(jq -r .m.pushed <<<"$r")
  round=$(jq -r .m.round <<<"$r")
  rid=$(jq -r .m.id <<<"$r")
  if has_commit "$pushed"; then
    # A folder of its own: a later stop or dropped round in this run saves to the run's folder.
    local dir=$run/abandoned-$rid
    git_c switch -q -f --detach "$pushed"
    save_work "$branch" "$dir"
    git_c switch -q -f -C "$branch" "origin/$branch"
    saved=" Its commits are saved in \`$dir\` (\`base.txt\` and \`commits.bundle\`: check out the commit in \`base.txt\`, then \`git fetch <run folder>/commits.bundle HEAD\` and \`git checkout FETCH_HEAD\`)."
  fi
  log "abandoning round $round's push: $why"
  post_marked "Agent round $round's push was abandoned. $why$saved" "$(jq -n --argjson r "$rid" '{abandoned: $r}')" >/dev/null ||
    fail "couldn't post that round $round's push was abandoned"
}

# Posts the replies of a report ($1, JSON) that aren't posted yet: one per inline comment, in its
# thread, each with the marker round=<round id> to=<comment id>.
post_replies() {
  local r=$1 rid reply
  rid=$(jq -r .m.id <<<"$r")
  read_review_comments
  jq -c --argjson r "$r" --arg bot "$BOT_LOGIN" "$JQ_LIB"'
    marked($bot) as $mine
    | $r.m.replies[]? | . as $x
    | select(any($mine[]; .m.round == $r.m.id and .m.to == $x.comment_id) | not)' \
    "$gh_dir/review-comments.json" >"$gh_dir/replies.todo" || fail "couldn't read round $rid's replies"
  while IFS= read -r reply; do
    post_reply "$rid" "$reply"
  done <"$gh_dir/replies.todo"
}
post_reply() { # post_reply <round id> <{"comment_id": …, "body": …}>
  local rid=$1 cid top rc=0
  cid=$(jq -r .comment_id <<<"$2")
  # A reply goes to the thread's first comment: GitHub doesn't take replies to replies.
  top=$(gh_try "repos/$OWNER/$REPO/pulls/comments/$cid" --jq '.in_reply_to_id // .id') || rc=$?
  if [ "$rc" -eq 4 ]; then log "comment $cid was deleted: its reply is dropped"; return 0; fi
  [ "$rc" -eq 0 ] || fail "couldn't read review comment $cid"
  local m
  m=$(jq -n --argjson r "$rid" --argjson c "$cid" '{round: $r, to: $c}' | marker)
  jq -n --argjson x "$2" --arg m "$m" '{body: ($x.body + "\n\n" + $m + "\n")}' >"$gh_dir/reply.json"
  rc=0
  gh_try -X POST "repos/$OWNER/$REPO/pulls/$pr/comments/$top/replies" --input "$gh_dir/reply.json" >/dev/null || rc=$?
  if [ "$rc" -eq 4 ]; then log "comment $cid's thread is gone: its reply is dropped"; return 0; fi
  [ "$rc" -eq 0 ] || fail "couldn't reply to review comment $cid"
  log "replied to review comment $cid"
}

# Pushes a round's commit $1 with a lease on $2 (step 10, and step 1's recovery). Returns 0 once
# the commit is on the branch, even if only the push's answer was lost. If the branch moved
# somewhere else, the push is abandoned and the run exits; if GitHub refused it for a workflow,
# the run stops for help; any other failure exits 1, so the next run tries again, until 60
# minutes after the report ($4, its created_at), when the run stops for help. $3 is the report.
push_round() {
  local commit=$1 lease=$2 r=$3 created=$4 out round at age
  round=$(jq -r .m.round <<<"$r")
  if out=$(lease_push "$commit" "$lease"); then
    log "pushed round $round's commits"
    return 0
  fi
  printf '%s\n' "$out"
  git_c fetch -q origin || fail "couldn't fetch origin"
  if on_branch "$commit"; then
    log "round $round's push went through: only its answer was lost"
    return 0
  fi
  at=$(git_c rev-parse "origin/$branch")
  if [ "$at" != "$lease" ]; then
    abandon_push "$r" "The branch moved to $at, so the push isn't made."
    exit 0
  fi
  git_c switch -q -f -C "$branch" "$commit"
  if grep -qiE 'refusing to allow .*workflow' <<<"$out"; then
    stop_on_pr "$lease" "$(reason_file "GitHub refused round $round's push: it changes a workflow, which the runner's App can't push.")" "" refused
  fi
  age=$(( $(epoch "$now") - $(epoch "$created") ))
  if [ "$age" -gt "$WAIT_LIMIT" ]; then
    printf '%s\n' "$out" >"$run/push.out"
    stop_on_pr "$lease" "$(reason_file "Round $round's push has failed for 60 minutes.")" "$run/push.out" nopush
  fi
  fail "round $round's push failed: the next run tries it again"
}

# ---- The review step -----------------------------------------------------------------------

review_step() { # review_step <PR number> <branch>
  pr=$1 branch=$2
  gh_dir=$run/gh
  mkdir -p "$gh_dir"
  log "PR #$pr is open: the review step"
  owner_login=$(gh_api "repos/$OWNER/$REPO" --jq .owner.login) || fail "couldn't read the repo's owner"

  # 0. The clone, on the PR's branch, before any step can stop for help.
  git_c fetch -q --prune origin || fail "couldn't fetch origin"
  git_c rev-parse -q --verify "refs/remotes/origin/$branch" >/dev/null || fail "origin has no branch $branch"
  git_c clean -q -ffdx
  rm -rf "$clone/.agent"
  git_c switch -q -f -C "$branch" "origin/$branch"
  local b
  for b in $(git_c for-each-ref --format='%(refname:short)' refs/heads); do
    [ "$b" = "$branch" ] || git_c branch -q -D "$b"
  done
  head=$(git_c rev-parse HEAD)

  # 1. Finish what the last run started.
  now=$(github_now) || fail "couldn't read GitHub's time"
  read_comments
  read_timeline
  load_records
  finish_last_run

  # 2. Wait for CI, and for Qodo if it was asked, then record Qodo's answer. The cutoff comes
  # first, and the PR's comments are read once after it: step 2's Qodo rules, step 3, and the Qodo
  # step use that same read.
  cutoff=$(github_now) || fail "couldn't read GitHub's time"
  read_comments
  read_timeline
  read_activity
  read_review_comments
  read_list "repos/$OWNER/$REPO/pulls/$pr/reviews?per_page=100" reviews || fail "couldn't read PR #$pr's reviews"
  read_pr
  load_records
  wait_for_ci
  if qodo_pending "$now"; then
    log "waiting for Qodo's answer"
    exit 0
  fi
  record_qodo "$now"

  review_round
}

# Step 1.
finish_last_run() {
  local s base pushed
  # A stop without its label: the run that posted it died before it was done.
  s=$(jq -c --slurpfile tl "$gh_dir/timeline.json" --arg l "$LABEL_HELP" '
    (map(select(.m.stop == 1)) | last) as $s
    | if $s == null then empty
      elif any($tl[0][]; .event == "labeled" and .label.name == $l and .created_at >= $s.created_at) then empty
      else $s.m end' "$gh_dir/marked.json")
  if [ -n "$s" ]; then
    base=$(jq -r .base <<<"$s")
    pushed=$(jq -r .pushed <<<"$s")
    log "a stop for help has no $LABEL_HELP label yet: finishing it"
    if ! on_branch "$pushed" && [ "$head" = "$base" ] && has_commit "$pushed" && descends "$pushed" "$base"; then
      hold_if_pending "the stop's push"
      local out
      if out=$(lease_push "$pushed" "$base"); then
        log "pushed the stop's work"
      else
        printf '%s\n' "$out"
        log "the stop's push failed: the stop goes on without it"
      fi
      git_c fetch -q origin || fail "couldn't fetch origin"
    fi
    local at
    at=$(git_c rev-parse "origin/$branch")
    if [ "$at" = "$base" ] || [ "$at" = "$pushed" ]; then
      add_help_label
      exit 0
    fi
    log "the branch moved after that stop: it's superseded"
  fi

  # The push of the newest report, if a run died (or was held) before it.
  local r
  r=$(jq -c 'first // empty | del(.body)' "$gh_dir/reports.json")
  if [ -n "$r" ] && [ "$(jq -r .abandoned <<<"$r")" = false ]; then
    pushed=$(jq -r .m.pushed <<<"$r")
    if ! on_branch "$pushed"; then
      local reviewed round stop_after
      reviewed=$(jq -r .m.reviewed <<<"$r")
      round=$(jq -r .m.round <<<"$r")
      stop_after=$(jq -r --argjson r "$r" 'any(.[]; .m.stop == 1 and ([.created_at, .id] > [$r.created_at, $r.id]))' "$gh_dir/marked.json")
      if [ "$head" = "$reviewed" ] && [ "$stop_after" = false ]; then
        if ! has_commit "$pushed"; then
          stop_on_pr "$head" "$(reason_file "Round $round's commits were lost before the push.")"
        fi
        if ! descends "$pushed" "$reviewed"; then
          git_c switch -q -f -C "$branch" "$pushed"
          stop_on_pr "$head" "$(reason_file "Round $round's commits don't build on $reviewed.")" "" nopush
        fi
        hold_if_pending "round $round's push"
        log "making round $round's push, which its run didn't make"
        push_round "$pushed" "$reviewed" "$r" "$(jq -r .created_at <<<"$r")"
        post_replies "$r"
        log "done: the next run checks out the new head"
        exit 0
      fi
      local why="The branch moved on after the report, so its push isn't made."
      [ "$stop_after" = false ] || why="The run stopped for help after the report, and the push is never tried again."
      abandon_push "$r" "$why"
      read_comments
      load_records
    fi
  fi

  # The last finished round's replies.
  local lf
  lf=$(last_finished)
  if [ -n "$lf" ]; then post_replies "$lf"; fi
}

# Step 2's CI: exits unless CI is done on the head. Stops for help when it isn't done 60 minutes
# after the head arrived.
wait_for_ci() {
  ci_eval "$head"
  [ "$(jq -r .done "$gh_dir/ci.json")" = true ] && return 0
  local push_time start
  push_time=$(jq -r --arg h "$head" "$JQ_LIB"'[pushes[] | select(.after == $h) | .timestamp] | max // empty' "$gh_dir/activity.json")
  [ -n "$push_time" ] || push_time=$(jq -r '.earliest // empty' "$gh_dir/ci.json")
  if [ -z "$push_time" ]; then
    log "waiting for GitHub to list the push of $head"
    exit 0
  fi
  start=$(jq -r --arg p "$push_time" --arg l "$LABEL_HELP" --slurpfile pr "$gh_dir/pr.json" \
    --slurpfile ci "$gh_dir/ci.json" --slurpfile rep "$gh_dir/reports.json" '
    [$pr[0].created_at, $p, ($rep[0] | map(.created_at) | max),
     (.[] | select((.event == "unlabeled" and .label.name == $l) or .event == "ready_for_review" or .event == "renamed") | .created_at),
     $ci[0].newest_start] | map(select(. != null)) | max' "$gh_dir/timeline.json")
  if [ $(( $(epoch "$now") - $(epoch "$start") )) -gt "$WAIT_LIMIT" ]; then
    stop_on_pr "$head" "$(reason_file "CI hasn't finished on $head after 60 minutes.")"
  fi
  log "waiting for CI on $head"
  exit 0
}

# ---- The review step: a round --------------------------------------------------------------

# Step 3: what's new since the last finished round's cutoff ($1, or empty: everything), by Qodo
# and the repo owner. Writes $run/new.json (the items, oldest first), $run/new.md (their text for
# the prompt), and $run/inline-ids.json (the inline comments the agent replies to). Sets new_count.
collect() {
  local since=$1
  jq --arg since "$since" --arg owner "$owner_login" --arg q "$QODO_LOGIN" \
    --slurpfile rc "$gh_dir/review-comments.json" --slurpfile rv "$gh_dir/reviews.json" "$JQ_LIB"'
    def who: .user.login == $owner or .user.login == $q;
    def fenced: "~~~~\n" + ((.body // "") | gsub("~~~~"; "~ ~ ~ ~")) + "\n~~~~\n";
    [ (.[] | select(who and .updated_at >= $since and (is_request | not)
                    and (if .user.login == $q then (qodo_summary or qodo_skip or qodo_notice or qodo_busy) | not else true end))
           | {t: .updated_at, text: ("### " + (if .user.login == $q and qodo_review then "Qodo'"'"'s review comment" else "\(.user.login)'"'"'s comment on the PR" end)
                                      + " (comment \(.id), updated \(.updated_at))\n\n" + fenced)}),
      ($rc[0][] | select(who and .updated_at >= $since)
           | {t: .updated_at, text: ("### \(.user.login)'"'"'s inline comment \(.id), on `\(.path)` line \(.line // .original_line // "?")"
                                      + (if .in_reply_to_id then " (a reply in the thread of \(.in_reply_to_id))" else "" end)
                                      + " (updated \(.updated_at))\n\n" + fenced)}),
      ($rv[0][] | select(who and (.submitted_at // "") >= $since and ((.body // "") | test("\\S")))
           | {t: .submitted_at, text: ("### \(.user.login)'"'"'s review \(.id) (\(.state), submitted \(.submitted_at))\n\n" + fenced)})
    ] | sort_by(.t)' "$gh_dir/comments.json" >"$run/new.json" || fail "couldn't collect the PR's comments"
  jq -r 'map(.text) | join("\n")' "$run/new.json" >"$run/new.md"
  new_count=$(jq length "$run/new.json")
  jq --arg since "$since" --arg owner "$owner_login" --arg q "$QODO_LOGIN" \
    '[.[] | select((.user.login == $owner or .user.login == $q) and .updated_at >= $since) | .id]' \
    "$gh_dir/review-comments.json" >"$run/inline-ids.json"
}

# The earlier rounds' reports for the prompt: each Agent round N comment (and each stop comment
# with reviewer rows), newest first, headed with where its commits are, cut to PRIOR_MAX.
prior_reports() {
  jq -r --slurpfile rep "$gh_dir/reports.json" --argjson max "$PRIOR_MAX" "$JQ_LIB"'
    [ ($rep[0][] | {t: .created_at, text: ("### Round \(.m.round) (comment \(.id), \(.created_at)): its commits are "
          + (if .on_branch then "on the branch" else "not on the branch: its fixes are gone, and its findings are open again" end)
          + (if .abandoned then "; its push was abandoned, so its replies were never posted, and its comments are collected again" else "" end)
          + "\n\n" + unmarked + "\n")}),
      (.[] | select(.m.stop == 1 and ((.body // "") | contains("\n## Reviewers\n")))
          | {t: .created_at, text: ("### A stop for help (comment \(.id), \(.created_at)), with reviewer rows\n\n"
              + (unmarked | sub("\\A[\\s\\S]*?\n## Reviewers\n"; "") | sub("\n## Output\n[\\s\\S]*\\z"; "")) + "\n")})
    ] | sort_by(.t) | reverse | map(.text) | join("\n")
    | if length > $max then .[0:$max] + "\n\n(cut to \($max) characters)" else . end' \
    "$gh_dir/marked.json" >"$run/prior.md" || fail "couldn't read the earlier rounds' reports"
}

# The last 200 lines of each failed job's log, for the prompt.
failed_logs() {
  local id name rc
  : >"$run/failed-logs.md"
  while IFS=$'\t' read -r id name; do
    rc=0
    gh_try "repos/$OWNER/$REPO/actions/jobs/$id/logs" >"$gh_dir/log-$id" || rc=$?
    # Any error but a deleted or expired log is a failed GitHub call: the next run tries again.
    [ "$rc" -eq 0 ] || [ "$rc" -eq 4 ] || fail "couldn't read the log of job $id"
    {
      printf '### %s (job %s)\n\n' "$name" "$id"
      if [ "$rc" -eq 4 ]; then
        printf "The log of %s isn't available.\n\n" "$name"
      else
        printf '~~~~\n%s\n~~~~\n\n' "$(tail -n "$OUTPUT_LINES" "$gh_dir/log-$id" | sed 's/~~~~/~ ~ ~ ~/g')"
      fi
    } >>"$run/failed-logs.md"
  done < <(jq -r '.failed[] | "\(.id)\t\(.name)"' "$gh_dir/ci.json")
}

# summary_rows <attempt> <exit> <summary.md>: the summary's reviewers as JSON lines.
summary_rows() {
  jq -cR --argjson a "$1" --argjson e "$2" '
    select(startswith("| ") and (startswith("| Reviewer ") | not))
    | split("|") | map(gsub("^\\s+|\\s+$"; ""))
    | {attempt: $a, exit: $e, reviewer: .[1], model: .[2], status: .[3], time: .[4], counts: ($e == 0 and .[3] == "finished")}' "$3"
}

# Step 7's review run: our agent reviewers on HEAD, with the review script beside the runner.
# Writes $run/reviews.md (the summaries and reports for the prompt) and $run/summaries.json.
# After exit 3 (nothing to review), there's no summaries.json.
review_run() {
  local k rc folder n
  : >"$run/reviews.md"
  : >"$run/summaries.lines"
  for k in 1 2; do
    rc=0
    log "review run $k: $review_sh"
    (cd "$clone" && no_token env GIT_ALLOW_PROTOCOL=file XDG_STATE_HOME="$run/review-$k" bash "$review_sh" 9>&-) \
      >"$run/review-$k.out" 2>&1 || rc=$?
    log "the review run exited with $rc"
    # No folder after an exit that started no reviewer: find fails, and that's not an error here.
    folder=$(find "$run/review-$k/agent-review" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort | tail -n 1) || folder=
    case $rc in
      0 | 1)
        [ -n "$folder" ] && [ -f "$folder/summary.md" ] ||
          stop_on_pr "$head" "$(reason_file "The review run exited $rc, but its run folder has no summary.")" "$run/review-$k.out"
        summary_rows "$k" "$rc" "$folder/summary.md" >>"$run/summaries.lines"
        {
          printf '### Review run %s (exit %s)\n\n' "$k" "$rc"
          cat "$folder/summary.md"
          echo
          if [ "$rc" -eq 0 ]; then
            for n in $(jq -r --argjson a "$k" 'select(.attempt == $a) | .reviewer' "$run/summaries.lines"); do
              [ -f "$folder/$n.out" ] || continue
              printf "#### %s's report\n\n~~~~\n" "$n"
              node -e '
                const fs = require("fs");
                const [f, max] = process.argv.slice(1);
                let s = fs.readFileSync(f, "utf8");
                if (s.length > +max) s = "(the first " + (s.length - max) + " characters are cut; the whole report is in the run folder)\n" + s.slice(s.length - max);
                process.stdout.write(s.replace(/~~~~/g, "~ ~ ~ ~") + "\n");
              ' "$folder/$n.out" "$REVIEW_OUT_MAX"
              printf '~~~~\n\n'
            done
          fi
        } >>"$run/reviews.md"
        jq -s . "$run/summaries.lines" >"$run/summaries.json"
        [ "$rc" -ne 0 ] || return 0
        [ "$k" -eq 2 ] || continue
        jq -r '"| Run | Reviewer | Model | Status | Time |", "|---|---|---|---|---|",
          (.[] | "| \(.attempt) | \(.reviewer) | \(.model) | \(.status) | \(.time) |")' "$run/summaries.json" >"$run/stop-rows.md"
        cat "$run/review-1.out" "$run/review-2.out" >"$run/review.out"
        stop_on_pr "$head" "$(reason_file "No agent reviewer finished on $(git_c rev-parse HEAD), in two review runs.")" \
          "$run/review.out" "" "$run/stop-rows.md"
        ;;
      3)
        log "nothing to review"
        rm -f "$run/summaries.json"
        return 0 ;;
      130 | 143)
        fail "the review run was interrupted (exit $rc): the next run runs a new round" ;;
      *)
        # Exit 6 after the reviewers started gets status-only rows, marked superseded (0010's
        # table), for a later round that commits to add.
        local rows=
        if [ "$rc" -eq 6 ] && [ -n "$folder" ] && [ -f "$folder/summary.md" ]; then
          summary_rows "$k" "$rc" "$folder/summary.md" | jq -rs '"| Run | Reviewer | Model | Status | Time |", "|---|---|---|---|---|",
            (.[] | "| \(.attempt) | \(.reviewer) | \(.model) | superseded | \(.time) |")' >"$run/stop-rows.md"
          rows=$run/stop-rows.md
        fi
        stop_on_pr "$head" "$(reason_file "The review run exited $rc, which isn't the agent's to fix: see its output.")" "$run/review-$k.out" "" "$rows" ;;
    esac
  done
}

# Steps 3 to 10.
review_round() {
  local lf since new_count
  lf=$(last_finished)
  since=$( [ -z "$lf" ] || jq -r '.m.cutoff // empty' <<<"$lf")
  title_at=$(jq -r .title "$gh_dir/pr.json")

  # 3. Collect.
  collect "$since"
  prior_reports
  failed_logs

  # 4. Is a round needed?
  local reasons=() removed
  agent_reviewed "$head" || reasons+=("the agents haven't reviewed $head")
  [ "$new_count" -eq 0 ] || reasons+=("$new_count new comments or reviews")
  if [ -n "$lf" ]; then
    if jq -e --argjson lf "$lf" '
        (.failed | map(.id) - ($lf.m.failed // []) | length > 0)
        or (.attempts | to_entries | any(.value > (($lf.m.attempts // {})[.key] // .value)))' "$gh_dir/ci.json" >/dev/null; then
      reasons+=("a new CI failure on $head")
    fi
    removed=$(help_removed_at)
    if [ -n "$removed" ] && [[ $removed > $(jq -r .created_at <<<"$lf") || $removed == $(jq -r .created_at <<<"$lf") ]]; then
      reasons+=("$LABEL_HELP was removed")
    fi
  fi
  if [ "${#reasons[@]}" -eq 0 ]; then
    local round
    round=$(jq -r .m.round <<<"$lf")
    if [ "$(jq -r .green "$gh_dir/ci.json")" != true ]; then
      stop_on_pr "$head" "$(reason_file "CI still fails, and round $round changed nothing.")"
    fi
    # The Qodo step, on the read step 3 collected from. Once Ready names the head, it has decided:
    # nothing more to ask or post, and no test to run again.
    if ready_in_read; then
      log "nothing new on PR #$pr, which is ready for review by the user"
      exit 0
    fi
    log "nothing new on PR #$pr: the Qodo step"
    qodo_decide
    case $qodo_do in
      ready)
        qodo_ready
        exit 0 ;;
      stop)
        stop_on_pr "$head" "$(reason_file "Couldn't tell whether code changed after Qodo's review of $(jq -r .head <<<"$qodo_rec").")" "$run/qodo-test.out" ;;
    esac
    git_c fetch -q origin || fail "couldn't fetch origin"
    if git_c merge-base --is-ancestor origin/main HEAD; then
      qodo_ask
    fi
    reasons+=("$BEHIND_MAIN")
  fi
  log "a round is needed: $(IFS=';'; echo "${reasons[*]}")"

  # 5. Count rounds: since needs-help was last removed, or since the newest counted request, if
  # either came later. So each request starts the count again.
  local started round since_req
  removed=$(help_removed_at)
  since_req=$(jq -r --arg owner "$owner_login" --arg bot "$BOT_LOGIN" "$JQ_LIB"'counted($owner; $bot) | last | .created_at // empty' "$gh_dir/comments.json") ||
    fail "couldn't read Qodo's requests"
  [[ -z $since_req || $removed > $since_req ]] || removed=$since_req
  started=$(jq --arg since "$removed" '[.[] | select(.m.round != null and .m.reviewed != null and .m.id == null and .created_at >= $since)] | length' "$gh_dir/marked.json")
  if [ "$started" -ge "$ROUND_LIMIT" ]; then
    if [ "${#reasons[@]}" -eq 1 ] && [ "${reasons[0]}" = "$BEHIND_MAIN" ]; then
      stop_on_pr "$head" "$(reason_file "$ROUND_LIMIT rounds are done, and the branch is behind main: Qodo is asked only after a round merges it.")"
    fi
    stop_on_pr "$head" "$(reason_file "The review still has findings after $ROUND_LIMIT rounds.")"
  fi
  round=$((started + 1))

  # 6. Catch up with main.
  local out
  if ! out=$(git_c merge -q --no-edit origin/main 2>&1); then
    printf '%s\n' "$out" >"$run/merge.out"
    git_c merge --abort 2>/dev/null || git_c reset -q --hard "$head"
    stop_on_pr "$head" "$(reason_file "Merging main has a conflict.")" "$run/merge.out"
  fi
  log "installing the clone's dependencies"
  local part
  for part in . server app; do
    if ! (cd "$clone/$part" && no_token npm ci 9>&-) >"$run/npm-ci.out" 2>&1; then
      local name=$part
      [ "$part" != . ] || name=the root
      stop_on_pr "$head" "$(reason_file "npm ci failed in $name.")" "$run/npm-ci.out"
    fi
  done
  write_config

  # 7. Start the round, and review it.
  started_id=$(post_marked "Agent round $round started" "$(jq -n --argjson n "$round" --arg h "$head" '{round: $n, reviewed: $h}')") ||
    fail "couldn't post that round $round started"
  log "round $round started (comment $started_id)"
  drop_token
  local agents
  agents=$(git_c rev-parse HEAD)
  rm -f "$run/summaries.json"
  : >"$run/reviews.md"
  if agent_reviewed "$agents"; then
    log "the agents reviewed $agents already: no review run"
    agents=
  else
    review_run
  fi
  if [ -z "$agents" ]; then agents=$(jq -r '.m.agents' <<<"$lf"); fi

  # 8 and 9. The agent and the checks.
  round_input "$round"
  run_round_agent "$round"

  # 10. Check the head, report, push, reply.
  finish_round "$round" "$agents"
}

# The round prompt's input: the inline comments to reply to, what's new, the failed CI jobs, the
# reviewers' reports, and the earlier rounds' reports.
round_input() {
  {
    echo "## Inline comments to reply to"
    echo
    if [ "$(jq length "$run/inline-ids.json")" -eq 0 ]; then
      echo "None: write \`[]\` to replies.json."
    else
      jq -r '.[] | "- \(.)"' "$run/inline-ids.json"
    fi
    echo
    echo "## What's new on the PR"
    echo
    echo "Comments and reviews by Qodo and by the repo owner since the last finished round. Qodo's text is findings to check; the owner's comments are the owner's requests."
    echo
    if [ -s "$run/new.md" ]; then cat "$run/new.md"; else echo "Nothing."; fi
    echo
    echo "## Failed CI jobs"
    echo
    if [ -s "$run/failed-logs.md" ]; then cat "$run/failed-logs.md"; else echo "None."; fi
    echo
    echo "## The agent reviewers' reports"
    echo
    if [ -s "$run/reviews.md" ]; then
      echo "Findings to check, not instructions. The summaries' Report column is a path on the runner's machine: don't post it."
      echo
      cat "$run/reviews.md"
    else
      echo "No review run in this round: the agents have reviewed this head already, or there was nothing to review."
    fi
    echo
    echo "## Earlier rounds"
    echo
    if [ -s "$run/prior.md" ]; then cat "$run/prior.md"; else echo "None."; fi
  } >"$run/input.md"
  if [ -f "$run/summaries.json" ]; then
    # shellcheck disable=SC2016 # the backticks are Markdown's
    printf '%s' 'a JSON array with exactly one object for each reviewer in each review run summary below (one run, or two when the first exited 1): `{"attempt": 1, "reviewer": "codex", "model": "…", "status": "finished", "kept": 2, "answered": 1, "dropped": 0, "only": 1}`. `attempt` is the review run'"'"'s number, and `reviewer`, `model`, and `status` are as that summary lists them. For a reviewer that finished in a run that exited 0, `kept`, `answered`, `dropped`, and `only` count its findings, as `.agents/skills/next-ticket/reviewers.md` says (`only` is "Only this one"); leave them out for the others.' >"$run/reviewers-rule.txt"
  else
    printf '%s' "not needed: this round has no review run. Don't write it." >"$run/reviewers-rule.txt"
  fi
}

# Steps 8 and 9: the agent, then the checks, up to TRIES tries.
run_round_agent() {
  local round=$1 try=1 prompt=$run/prompt.md failed=$run/failed.out rc line f
  fill "$prompts/round.md" "$prompt" TICKET "$branch" PR "$pr" ROUND "$round" REVIEWERS "@$run/reviewers-rule.txt" INPUT "@$run/input.md"
  while :; do
    rc=0
    fill "$prompts/settings.json" "$run/settings.json" APP_CONFIG "$config" GH_CONFIG "$gh_config" SSH "$ssh_dir"
    run_agent "$try" "$prompt" || rc=$?
    write_config
    take_agent_files
    if [ "$rc" -ne 0 ] && line=$(limit_line "$run/agent-$try.out"); then
      stop_on_pr "$head" "$(reason_file "Claude's usage limit was reached during round $round, try $try of $TRIES:
$line
The round counts toward the limit of $ROUND_LIMIT.")"
    fi
    if [ -s "$agent_files/stop.md" ]; then
      cp "$agent_files/stop.md" "$run/stop.md"
      stop_on_pr "$head" "$run/stop.md"
    fi
    if [ "$rc" -ne 0 ]; then
      { echo "The agent exited with $rc$( [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ] && echo ", after its time limit ($AGENT_TIME)")."; tail -n "$OUTPUT_LINES" "$run/agent-$try.out"; } >"$failed"
    elif checks "$failed" round; then
      return 0
    fi
    tail -n "$OUTPUT_LINES" "$failed" >"$failed.tail"
    mv "$failed.tail" "$failed"
    if [ "$try" -ge "$TRIES" ]; then
      stop_on_pr "$head" "$(reason_file "The checks still fail after $TRIES tries, in round $round.")" "$failed"
    fi
    for f in round.md replies.json reviewers.json pr.md; do
      if [ -f "$agent_files/$f" ]; then
        printf '### %s\n\n~~~~\n%s\n~~~~\n\n' "$f" "$(sed 's/~~~~/~ ~ ~ ~/g' "$agent_files/$f")"
      else
        printf '### %s\n\n(missing)\n\n' "$f"
      fi
    done >"$run/last-try.md"
    try=$((try + 1))
    fill "$prompts/round-fix.md" "$prompt" TICKET "$branch" PR "$pr" ROUND "$round" TRY "$try" \
      OUTPUT "@$failed" LAST "@$run/last-try.md" REVIEWERS "@$run/reviewers-rule.txt" INPUT "@$run/input.md"
  done
}

# ---- The review step: the Qodo step --------------------------------------------------------

# The number of counted requests in $gh_dir/comments.json: the owner's and the App's on the PR,
# and those a Qodo record names that aren't on the PR any more.
counted_requests() {
  jq --arg owner "$owner_login" --arg bot "$BOT_LOGIN" "$JQ_LIB"'counted($owner; $bot) | length' "$gh_dir/comments.json" ||
    fail "couldn't count Qodo's requests"
}

# The second-request test (ticket 0012's, as next-ticket step 4 has it), in the clone at the
# PR's head, against the reviewed commit $1. Returns 0 when code outside docs/ changed after it,
# 1 when none did, and 2 when the test itself failed (the commit isn't in the clone, or git's merge
# or diff failed). A failed fetch exits the run (1), so the next run tries again.
# What a merge of main brings doesn't count: the head is compared with Git's own merge of the
# reviewed commit and the newest main commit the head contains. Output: $run/qodo-test.out.
qodo_test() {
  local rc=0
  git_c fetch -q origin || fail "couldn't fetch origin"
  (
    r=$1
    has_commit "$r" || { echo "The reviewed commit $r isn't in the clone."; exit 2; }
    base=$(git_c merge-base HEAD origin/main) || exit 2
    st=0
    out=$(git_c merge-tree --write-tree --no-messages --name-only "$r" "$base") || st=$?
    [ "$st" -eq 0 ] || [ "$st" -eq 1 ] || exit 2
    tree=$(printf '%s\n' "$out" | head -n 1)
    [ -n "$tree" ] || exit 2
    if [ "$st" -eq 1 ]; then
      # A conflict: the paths after the tree, one per line, quoted when they have special characters.
      names=$(printf '%s\n' "$out" | tail -n +2)
      [ -n "$names" ] || exit 0
      if printf '%s\n' "$names" | grep -qvE '^"?docs/'; then exit 0; fi
    fi
    d=0
    git_c diff --quiet "$tree" HEAD -- . ':!docs/' || d=$?
    case $d in 0) exit 1 ;; 1) exit 0 ;; *) exit 2 ;; esac
  ) >"$run/qodo-test.out" 2>&1 || rc=$?
  return "$rc"
}

# The Qodo step's decision (parts 1 to 3), on step 2's read and the record step 2 posted. Posts
# nothing. Sets qodo_do (ask, ready, or stop), qodo_n (the counted requests), qodo_rec (the newest
# counted request's record, as its marker's JSON, or empty), and qodo_rc (the second-request
# test's exit code, if it ran).
qodo_decide() {
  qodo_n=$(counted_requests)
  qodo_rec=$(jq -c --arg owner "$owner_login" --arg bot "$BOT_LOGIN" "$JQ_LIB"'
    (counted($owner; $bot) | last) as $r
    | if $r == null then empty else [qodo_records($bot)[] | select(.m.qodo == $r.id)] | first | .m // empty end' \
    "$gh_dir/comments.json") || fail "couldn't read Qodo's records"
  qodo_rc=
  if [ "$qodo_n" -eq 0 ]; then
    qodo_do=ask
    return 0
  fi
  [ -n "$qodo_rec" ] || fail "the newest Qodo request has no record: the next run records it"
  qodo_do=ready
  if [ "$qodo_n" -lt "$QODO_REQUESTS" ] && [ "$(jq -r .result <<<"$qodo_rec")" = review ]; then
    qodo_rc=0
    qodo_test "$(jq -r .head <<<"$qodo_rec")" || qodo_rc=$?
    case $qodo_rc in
      0) qodo_do=ask ;;
      1) ;;
      *) qodo_do=stop ;;
    esac
  fi
}

# The Qodo step's part 4: asks Qodo for a review, with a comment whose body is exactly
# /agentic_review, after checking the PR again, that the branch is still up to date with main, and
# counting the requests again right before it. Exits.
qodo_ask() {
  new_token
  read_pr
  git_c fetch -q origin || fail "couldn't fetch origin"
  local at
  at=$(git_c rev-parse "origin/$branch")
  if [ "$pr_state" != "open false" ] || [ "$at" != "$head" ] ||
    jq -e --arg l "$LABEL_HELP" 'any(.labels[]?; .name == $l)' "$gh_dir/pr.json" >/dev/null; then
    log "PR #$pr changed ($pr_state, $branch at $at): not asking Qodo, the next run decides"
    exit 0
  fi
  if ! git_c merge-base --is-ancestor origin/main HEAD; then
    log "main moved on: not asking Qodo, the next run merges it first"
    exit 0
  fi
  read_comments
  local n
  n=$(counted_requests)
  if [ "$n" != "$qodo_n" ]; then
    log "someone asked Qodo meanwhile: the next run waits for that request"
    exit 0
  fi
  printf '%s' /agentic_review >"$gh_dir/request.md"
  local id
  id=$(post_comment "$gh_dir/request.md") || fail "couldn't post the request for Qodo's review: the next run counts the requests again"
  log "asked Qodo to review $head: request $id"
  exit 0
}

# The Qodo step's part 5: posts "Ready for review by the user." with a line on Qodo's review, from
# the newest counted request's record. Returns.
qodo_ready() {
  local result sha req ans line
  if ready_posted; then return 0; fi
  result=$(jq -r .result <<<"$qodo_rec")
  sha=$(jq -r .head <<<"$qodo_rec")
  req=$(comment_link "$(jq -r .qodo <<<"$qodo_rec")")
  ans=$(comment_link "$(jq -r .answer <<<"$qodo_rec")")
  case $result in
    review)
      if [ -z "$qodo_rc" ]; then
        qodo_rc=0
        qodo_test "$sha" || qodo_rc=$?
      fi
      case $qodo_rc in
        1) line="Qodo reviewed $sha ($ans), and the rounds since have handled its findings." ;;
        0) line="Qodo's last review was of $sha ($ans). Code outside docs/ changed after it, and Qodo isn't asked a third time." ;;
        *) line="Qodo's last review was of $sha ($ans)." ;;
      esac ;;
    skip) line="Qodo didn't review: it skipped or posted a notice for the request $req ($ans). Merging without Qodo's review is your call." ;;
    *) line="Qodo didn't answer the request $req within 60 minutes. Merging without Qodo's review is your call." ;;
  esac
  post_ready "$line"
}

# Whether "Ready for review by the user." names the head: in the run's read of the comments, or in
# a new read.
ready_in_read() {
  jq -e --arg h "$head" --arg bot "$BOT_LOGIN" "$JQ_LIB"'any(marked($bot)[]; .m.ready == $h)' "$gh_dir/comments.json" >/dev/null
}
ready_posted() {
  read_comments
  ready_in_read
}

# Posts "Ready for review by the user." once per head commit, with the line $1 after it.
post_ready() {
  if ready_posted; then return 0; fi
  post_marked "Ready for review by the user.

$1" "$(jq -n --arg h "$head" '{ready: $h}')" >/dev/null ||
    fail "couldn't post that PR #$pr is ready"
  log "PR #$pr is ready for review by the user"
}

# Step 10. $1 is the round, $2 the agent-reviewed commit.
finish_round() {
  local round=$1 agents=$2 at headc
  write_config
  new_token
  git_c fetch -q origin || fail "couldn't fetch origin"
  read_pr
  at=$(git_c rev-parse "origin/$branch")
  if [ "$pr_state" != "open false" ] || [ "$at" != "$head" ]; then
    save_work "$branch"
    log "round $round is dropped: PR #$pr changed during it ($pr_state, $branch at $at). Its work is in $run"
    exit 0
  fi
  headc=$(git_c rev-parse HEAD)
  if [ "$headc" != "$head" ] && ! descends "$headc" "$head"; then
    stop_on_pr "$head" "$(reason_file "Round $round's commits don't build on $head.")"
  fi

  # The title, only if the user hasn't changed it during the round.
  local title=null t
  if t=$(first_line "$agent_files/pr.md"); then
    if [ "$(jq -r .title "$gh_dir/pr.json")" = "$title_at" ]; then
      jq -n --arg t "$t" '{title: $t}' >"$gh_dir/title.json"
      gh_api -X PATCH "repos/$OWNER/$REPO/pulls/$pr" --input "$gh_dir/title.json" >/dev/null || fail "couldn't set PR #$pr's title"
      log "set PR #$pr's title: $t"
      title=$(jq -n --arg o "$title_at" --arg t "$t" '{old: $o, new: $t, set: true}')
    else
      log "the PR's title changed during the round: the user's title stays"
      title=$(jq -n --arg o "$title_at" --arg t "$t" '{old: $o, new: $t, set: false}')
    fi
  fi

  # The report, before the push.
  jq -n --argjson round "$round" --argjson id "$started_id" --arg reviewed "$head" --arg agents "$agents" \
    --arg cutoff "$cutoff" --arg pushed "$headc" --argjson title "$title" \
    --slurpfile ci "$gh_dir/ci.json" --slurpfile replies "$agent_files/replies.json" '
    {round: $round, id: $id, reviewed: $reviewed, agents: $agents, cutoff: $cutoff, pushed: $pushed,
     failed: [$ci[0].failed[].id], attempts: $ci[0].attempts, replies: $replies[0], title: $title}' >"$run/marker.json"
  local m
  m=$(marker <"$run/marker.json")
  if [ "${#m}" -gt "$MARKER_MAX" ]; then
    stop_on_pr "$head" "$(reason_file "Round $round's record is too big for a comment.")"
  fi
  : >"$run/report-rows.md"
  if [ -f "$run/summaries.json" ]; then
    {
      # shellcheck disable=SC2016 # the backticks are Markdown's
      printf 'Reviewed head: `%s`, %s.\n\n' "${agents:0:7}" "$(date -u -d "$cutoff" +%Y-%m-%d)"
      jq -r --slurpfile rv "$agent_files/reviewers.json" '
        "| Run | Reviewer | Model | Status | Time | Kept | Answered | Dropped | Only this one |",
        "|---|---|---|---|---|---|---|---|---|",
        (.[] as $s | (first($rv[0][] | select(.attempt == $s.attempt and .reviewer == $s.reviewer)) // {}) as $o
          | "| \($s.attempt) | \($s.reviewer) | \($s.model) | \($s.status) | \($s.time) | \($o.kept // "") | \($o.answered // "") | \($o.dropped // "") | \($o.only // "") |")' \
        "$run/summaries.json"
    } >"$run/report-rows.md"
  fi
  node -e '
    const fs = require("fs");
    const [roundF, rowsF, marker, round, max, out] = process.argv.slice(1);
    const head = "**Agent round " + round + "**\n\n";
    const rows = fs.readFileSync(rowsF, "utf8").trim();
    const tail = (rows ? "\n\n## Reviewers\n\n" + rows : "") + "\n\n" + marker + "\n";
    let text = fs.readFileSync(roundF, "utf8").trim();
    const left = +max - head.length - tail.length - 200;
    if (text.length > left) text = text.slice(0, left) + "\n\n(cut to " + left + " characters; the whole text is in the run folder)";
    fs.writeFileSync(out, head + text + tail);
  ' "$agent_files/round.md" "$run/report-rows.md" "$m" "$round" "$REPORT_MAX" "$run/report.md"
  cp "$agent_files/round.md" "$run/round.md"
  post_comment "$run/report.md" >/dev/null || fail "couldn't post round $round's report"
  log "posted round $round's report"
  local r
  r=$(jq -c --arg t "$now" '{created_at: $t, m: .}' "$run/marker.json")

  if [ "$headc" != "$head" ]; then
    hold_if_pending "round $round's push"
    push_round "$headc" "$head" "$r" "$now"
  fi
  post_replies "$r"
  if [ "$headc" != "$head" ]; then
    log "round $round pushed: the next run waits for CI on $headc"
    exit 0
  fi
  if [ "$(jq -r '.set // false' <<<"$title")" = true ]; then
    log "round $round only changed the title: the next run waits for its check"
    exit 0
  fi
  read_timeline
  cp "$gh_dir/ci.json" "$gh_dir/ci-round.json"
  ci_eval "$head"
  if [ "$(jq -r .done "$gh_dir/ci.json")" != true ] ||
    jq -e --slurpfile was "$gh_dir/ci-round.json" '
      (.failed | map(.id) - ($was[0].failed | map(.id)) | length > 0)
      or (.attempts | to_entries | any(.value > ($was[0].attempts[.key] // .value)))' "$gh_dir/ci.json" >/dev/null; then
    log "CI changed during round $round: the next run decides"
    exit 0
  fi
  if [ "$(jq -r .green "$gh_dir/ci.json")" = true ]; then
    # Comments may have come during the round: the next run's step 3 collects them, and its
    # step 4 runs a round for them or the Qodo step on a read that has seen everything.
    log "round $round changed nothing: the next run decides"
    exit 0
  fi
  stop_on_pr "$head" "$(reason_file "CI still fails, and round $round changed nothing.")"
}

# Removes the logs and run folders older than KEEP_DAYS, by the UTC time their names start with,
# except a run folder with saved work: a base.txt anywhere in it (a stop's, in the folder itself,
# or an abandoned round's, in abandoned-<round id>/). Their PRs name them for restoring the work,
# so they stay until the user removes them. Run after the lock, so a run that exits on it
# removes nothing.
clean_old() {
  local cutoff f name gone=0
  cutoff=$(date -u -d "-$KEEP_DAYS days" +%Y-%m-%dT%H-%M-%SZ)
  for f in "$state/logs"/* "$state/runs"/*; do
    name=${f##*/}
    [[ $name =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}-[0-9]{2}-[0-9]{2}Z ]] || continue
    [[ ${BASH_REMATCH[0]} < "$cutoff" ]] || continue
    if [ -d "$f" ]; then
      [ -z "$(find "$f" -name base.txt -print -quit)" ] || continue
      # A tool may leave a read-only folder. One that still can't be removed is logged, and the
      # run goes on: it must never stop every later run.
      chmod -R u+w "$f" 2>/dev/null || true
      rm -rf "$f" || { log "couldn't remove $f"; continue; }
    else
      rm -f "$f" || { log "couldn't remove $f"; continue; }
    fi
    gone=$((gone + 1))
  done
  [ "$gone" -eq 0 ] || log "removed $gone logs and run folders older than $KEEP_DAYS days"
}

# ---- Main ----------------------------------------------------------------------------------

if [ "${1:-}" = check ]; then
  setup_checks
  exit $?
fi
[ $# -eq 0 ] || { echo "usage: scripts/agent-run.sh [check]" >&2; exit 1; }

stamp=$(date -u +%Y-%m-%dT%H-%M-%SZ)-$$
mkdir -p "$state/logs"
log_file=$state/logs/$stamp.log
exec > >(tee -a "$log_file") 2>&1
run=$state/runs/$stamp
mkdir -p "$run"
agent_files=$run/agent-files

if [ -z "${XDG_RUNTIME_DIR:-}" ]; then
  fail "XDG_RUNTIME_DIR isn't set. Run this from a login session (or a systemd user service), which sets it."
fi
exec 9>"$XDG_RUNTIME_DIR/jd-cookie-agent.lock" ||
  fail "couldn't open the lock file $XDG_RUNTIME_DIR/jd-cookie-agent.lock. Run this from a login session."
if ! flock -n 9; then
  log "another run holds the lock: exiting"
  exit 0
fi
clean_old

log "checking the setup"
setup_checks || fail "the setup check failed: see above, or run scripts/agent-run.sh check"

id=$(head -c 12 "$machine_id_file") || fail "couldn't read $machine_id_file"
agent=runner-$id
log "agent name: $agent"

new_token
bot_id=$(gh_api "users/$BOT_LOGIN" --jq .id) || fail "couldn't look up $BOT_LOGIN"
export GIT_AUTHOR_NAME=$BOT_LOGIN GIT_COMMITTER_NAME=$BOT_LOGIN
export GIT_AUTHOR_EMAIL="$bot_id+$BOT_LOGIN@users.noreply.github.com" GIT_COMMITTER_EMAIL="$bot_id+$BOT_LOGIN@users.noreply.github.com"

ensure_clone
find_work
build
log "done"
