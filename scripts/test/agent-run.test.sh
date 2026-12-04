#!/usr/bin/env bash
# Tests for scripts/agent-run.sh, scripts/agent-token.sh, and scripts/agent-timer.sh: acceptance checks
# 1 to 6, 10 to 14, 16 to 20, and 21 to 23 of docs/features/0007-agent-runner.md (10 to 14 are the
# review step's, 16 to 20 its Qodo step's, 21 to 23 the timer's).
#
#   npm run test:scripts        (or: bash scripts/test/agent-run.test.sh)
#
# Each case runs the real runner against a scratch setup: a local bare repo as origin, holding a
# small backlog with one ready ticket, and stub gh, claude, curl, npm, bwrap, shellcheck, git (a
# wrapper that can fail a push), codex, and opencode commands first on PATH, and a stub review
# script (AGENT_RUN_REVIEW). The stubs record how they were called and answer from files the case writes. No case
# reaches GitHub: GIT_ALLOW_PROTOCOL=file, and the API is the curl and gh stubs.
#
# Prints "ok N" for each acceptance check that passes, "skip N …" for a case that needs a real
# bwrap or a TCP listener when there isn't one (or inside the runner's sandbox,
# AGENT_RUN_IN_SANDBOX=1), and "not ok N …" with the reasons otherwise. Exits 1 if any failed.
set -uo pipefail

repo=$(cd "$(dirname "$0")/../.." && pwd)
runner=$repo/scripts/agent-run.sh
command -v jq >/dev/null || { echo "not ok - the tests need jq"; exit 1; }
[ -d "$repo/node_modules/@commitlint/cli" ] || { echo "not ok - run npm install at the repo root first"; exit 1; }

# Git sets GIT_DIR, GIT_INDEX_FILE, and others while it runs a hook, such as the pre-commit hook
# that runs these tests. Left set, every git command below would act on the repo being committed,
# not on the scratch repos. So clear them all, and check that a fresh folder isn't in a repo.
for v in $(env | sed -n 's/^\(GIT_[A-Z_]*\)=.*/\1/p'); do
  [ "$v" = GIT_EXEC_PATH ] || unset "$v"
done
top=$(mktemp -d)
trap 'rm -rf "$top"' EXIT
if git -C "$top" rev-parse --git-dir >/dev/null 2>&1; then
  echo "not ok - a fresh folder looks like it's inside a git repo; refusing to run"
  exit 1
fi
export GIT_ALLOW_PROTOCOL=file
export GIT_CONFIG_NOSYSTEM=1
unset VALKEY_URL GH_TOKEN GIT_CONFIG_COUNT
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
    [ ! -f "${T:-}/out" ] || { echo "  the last run's output ends:"; tail -n 8 "$T/out" | sed 's/^/    /'; }
    failures=$((failures + 1))
  fi
  problems=()
}
skip() { echo "skip $1 - $2"; }

# A real bwrap that can make a sandbox, outside the runner's own sandbox.
real_bwrap=no
if [ "${AGENT_RUN_IN_SANDBOX:-}" != 1 ] && command -v bwrap >/dev/null &&
  bwrap --ro-bind / / --dev /dev --proc /proc --unshare-net --unshare-pid true 2>/dev/null; then
  real_bwrap=$(command -v bwrap)
fi

FAKE_TOKEN="ghs_$(printf 'A%.0s' $(seq 256)).$(printf 'B%.0s' $(seq 128)).$(printf 'C%.0s' $(seq 130))"
MACHINE_ID=abcdef0123456789abcdef0123456789
AGENT="runner-abcdef012345" # quoted: ShellCheck reads a bare a-b as arithmetic (SC2100)

# ---- The scratch setup ---------------------------------------------------------------------

# setup [status of ticket 0042] [its notes] [more backlog rows]: a fresh scratch folder $T with
# origin, keys, and stubs.
setup() {
  T=$(mktemp -d "$top/case.XXXX")
  mkdir -p "$T/bin" "$T/calls" "$T/agent" "$T/gh" "$T/config/jd-cookie-agent" "$T/config/gh" "$T/run" "$T/home/.ssh"
  export XDG_DATA_HOME=$T/data XDG_STATE_HOME=$T/state XDG_CONFIG_HOME=$T/config XDG_RUNTIME_DIR=$T/run
  export GH_CONFIG_DIR=$T/config/gh
  export AGENT_RUN_ORIGIN=$T/origin.git AGENT_RUN_GITHUB_API=https://api.test
  export AGENT_RUN_MACHINE_ID_FILE=$T/machine-id
  export AGENT_RUN_AGENT_TIME=60s AGENT_RUN_CHECK_TIME=60s AGENT_RUN_TITLE_TIME=60s AGENT_RUN_KILL_AFTER=2s
  export STUB_T=$T STUB_REPO=$repo
  printf '%s' "$FAKE_TOKEN" >"$T/token"
  : >"$T/calls/seq"
  echo "$MACHINE_ID" >"$T/machine-id"
  openssl genrsa -out "$T/config/jd-cookie-agent/app.pem" 2048 2>/dev/null
  chmod 600 "$T/config/jd-cookie-agent/app.pem"
  openssl rsa -in "$T/config/jd-cookie-agent/app.pem" -pubout -out "$T/app.pub" 2>/dev/null
  echo "APP_CLIENT_ID=Iv23testclient" >"$T/config/jd-cookie-agent/app.env"
  echo '[]' >"$T/gh/pulls.json"
  # The review step's lists, empty until a case fills them.
  for f in comments timeline review-comments reviews activity runs jobs; do echo '[]' >"$T/gh/$f.json"; done
  mkdir -p "$T/gh/logs"
  NOW=2026-11-30T12:00:00Z
  export AGENT_RUN_NOW=$NOW AGENT_RUN_REVIEW=$T/review-stub.sh
  # More labels than one page holds, without the runner's two.
  seq 1 120 | jq -R '{name: ("label-" + .)}' | jq -s . >"$T/gh/labels.json"
  echo pass >"$T/check.mode"
  write_stubs
  local seed=$T/seed status=${1:-ready} notes=${2:-A test ticket.} more=${3:-}
  git init -q -b main "$seed"
  mkdir -p "$seed/docs/backlog" "$seed/scripts" "$seed/src" "$seed/.github/workflows" "$seed/server" "$seed/app"
  echo '{"name":"server"}' >"$seed/server/package.json"
  echo '{"name":"app"}' >"$seed/app/package.json"
  cp "$repo/scripts/ticket.sh" "$seed/scripts/"
  cp "$repo/commitlint.config.mjs" "$repo/package.json" "$seed/"
  printf 'node_modules/\n.agent/\n' >"$seed/.gitignore"
  cat >"$seed/docs/backlog/README.md" <<EOF
# Backlog

| # | Item | Area | Status | Notes |
|---|---|---|---|---|
| 0042 | [Do a thing](0042-thing.md) | Server | $status | $notes |
EOF
  [ -z "$more" ] || printf '%s\n' "$more" >>"$seed/docs/backlog/README.md"
  echo "# Do a thing" >"$seed/docs/backlog/0042-thing.md"
  echo one >"$seed/src/file.txt"
  printf '\000\001\002binary' >"$seed/src/blob.bin"
  echo "name: CI" >"$seed/.github/workflows/ci.yml"
  git -C "$seed" add -A
  git -C "$seed" -c user.name=t -c user.email=t@example.invalid commit -q -m "chore: seed"
  git clone -q --bare "$seed" "$T/origin.git"
  export PATH="$T/bin:$ORIG_PATH"
}
ORIG_PATH=$PATH
REAL_GIT=$(command -v git)

write_stubs() {
  # curl: the token's two API calls. Records the Authorization header and the order of calls.
  cat >"$T/bin/curl" <<'EOF'
#!/usr/bin/env bash
# The whole command line, before it's parsed: the token and the JWT must never be on it.
printf '%s\n' "$*" >>"$STUB_T/calls/curl.args"
method=GET url= headers_in=no
while [ $# -gt 0 ]; do
  case $1 in
    -o) echo "curl stub: -o (writing the answer to a file) isn't expected" >&2; exit 2 ;;
    -w) shift ;;
    -X) method=$2; shift ;;
    -H) [ "$2" = @- ] && headers_in=yes; shift ;;
    --data-binary) shift ;;
    -*) ;;
    *) url=$1 ;;
  esac
  shift
done
[ "$headers_in" = yes ] && grep '^Authorization:' | sed 's/^Authorization: Bearer //' >>"$STUB_T/calls/jwt"
mode=$(cat "$STUB_T/curl.mode" 2>/dev/null || echo ok)
if [ "$mode" = 401 ]; then printf '{"message":"Bad credentials"}\n401'; exit 0; fi
case $url in
  */installation) printf '{"id":77}\n200' ;;
  */access_tokens) echo token >>"$STUB_T/calls/seq"; printf '{"token":"%s"}\n201' "$(cat "$STUB_T/token")" ;;
  *) printf '{}\n404' ;;
esac
EOF
  # gh: only "gh api", against files in $T/gh. --jq goes through jq, like gh's. Lists come in
  # pages of 100, as many as --paginate asks for. $T/gh/before and $T/gh/after, if a case writes
  # them, are sourced before and after each call: a case's way to fail a call, or to change
  # something while the runner works. New items get AGENT_RUN_NOW's time, the runner's "now".
  cat >"$T/bin/gh" <<'EOF'
#!/usr/bin/env bash
[ "$1" = api ] || { echo "gh stub: only gh api" >&2; exit 1; }
shift
printf '%s\n' "$*" >>"$STUB_T/calls/gh.args"
printf '%s\n' "${GH_TOKEN:-}" >"$STUB_T/calls/gh.token"
# The credential probe: only in a call made with the runner's helper set (after new_token).
if [ -n "${STUB_CRED:-}" ] && [ -n "${GIT_CONFIG_COUNT:-}" ]; then
  printf 'protocol=https\nhost=github.com\n\n' | git credential fill >"$STUB_T/calls/cred.out" 2>&1
  printf 'protocol=https\nhost=evil.example\n\n' | GIT_TERMINAL_PROMPT=0 git credential fill >"$STUB_T/calls/cred-other.out" 2>&1
fi
method=GET paginate=no jqx= input= path= fields=() incl=no
while [ $# -gt 0 ]; do
  case $1 in
    -X) method=$2; shift ;;
    --paginate) paginate=yes ;;
    --jq) jqx=$2; shift ;;
    --input) input=$2; shift ;;
    -f) fields+=("$2"); shift ;;
    -i) incl=yes ;;
    *) path=$1 ;;
  esac
  shift
done
G=$STUB_T/gh
NOW=${AGENT_RUN_NOW:-2026-11-30T12:00:00Z}
R=repos/JD-cookie/Test01
answer() { if [ -n "$jqx" ]; then jq -r "$jqx"; else cat; fi; }
# page <file> [key]: the list in pages of 100 (each wrapped in {key: …} if a key is given).
page() {
  local i=0 n
  n=$(jq length "$1")
  while :; do
    if [ -n "${2:-}" ]; then jq --argjson i "$i" --arg k "$2" '{total_count: length, ($k): .[$i:$i + 100]}' "$1"
    else jq --argjson i "$i" '.[$i:$i + 100]' "$1"; fi | answer
    i=$((i + 100))
    [ "$paginate" = yes ] && [ "$i" -lt "$n" ] || break
  done
}
upd() { jq "$@" >"$G/u.tmp" && mv "$G/u.tmp" "${@: -1}"; }   # upd <jq args…> <file>: edits the file
next_id() { local n; n=$(cat "$G/next-id" 2>/dev/null || echo 9000); echo $((n + 1)) >"$G/next-id"; echo "$n"; }
not_found() { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
[ ! -f "$G/before" ] || . "$G/before"
case "$method $path" in
  "GET users/jd-cookie-agent[bot]") echo '{"id":358547770,"login":"jd-cookie-agent[bot]"}' | answer ;;
  "GET $R") echo '{"owner":{"login":"JD-cookie"}}' | answer ;;
  "GET $R/labels?per_page=100")
    if [ "$paginate" = yes ]; then jq '.[0:100]' "$G/labels.json" | answer; jq '.[100:]' "$G/labels.json" | answer
    else jq '.[0:100]' "$G/labels.json" | answer; fi ;;
  "POST $R/labels")
    name=$(printf '%s\n' "${fields[@]}" | sed -n 's/^name=//p')
    echo "label $name" >>"$STUB_T/calls/seq"
    upd --arg n "$name" '. + [{name: $n}]' "$G/labels.json"
    echo '{}' | answer ;;
  "GET $R/pulls?state=all&head="*)
    head=${path#*head=JD-cookie:}; head=${head%%&*}
    jq --arg h "$head" '[.[] | select(.head.ref == $h)]' "$G/pulls.json" | answer ;;
  "POST $R/pulls")
    if [ "$(jq '.body | length' "$input")" -gt 65536 ]; then
      echo "gh: Validation Failed: body is too long (maximum is 65536 characters) (HTTP 422)" >&2; exit 1
    fi
    n=$((100 + $(jq length "$G/pulls.json")))
    cp "$input" "$STUB_T/calls/pr-$n.json"
    echo "pr $n" >>"$STUB_T/calls/seq"
    upd --arg n "$n" --slurpfile r "$input" '. + [{number: ($n|tonumber), state: "open", head: {ref: $r[0].head}}]' "$G/pulls.json"
    echo "{\"number\":$n}" | answer ;;
  "POST $R/issues/"*"/labels")
    n=${path#"$R"/issues/}; n=${n%/labels}
    printf '%s\n' "${fields[@]}" | sed -n 's/^labels\[\]=//p' >"$STUB_T/calls/pr-$n.labels"
    while read -r l; do
      echo "labeled $n $l" >>"$STUB_T/calls/seq"
      upd --arg l "$l" --arg t "$NOW" '. + [{event: "labeled", label: {name: $l}, created_at: $t}]' "$G/timeline.json"
      upd --argjson n "$n" --arg l "$l" 'map(if .number == $n then .labels = ((.labels // []) + [{name: $l}] | unique_by(.name)) else . end)' "$G/pulls.json"
    done <"$STUB_T/calls/pr-$n.labels"
    echo '[]' | answer ;;
  "GET $R/issues/"*"/comments?"*) page "$G/comments.json" ;;
  "POST $R/issues/"*"/comments")
    [ ! -f "$G/fail-comment" ] || { echo "gh: Server Error (HTTP 500)" >&2; exit 1; }
    id=$(next_id)
    upd --argjson id "$id" --arg t "$NOW" --slurpfile b "$input" \
      '. + [{id: $id, user: {login: "jd-cookie-agent[bot]"}, body: $b[0].body, created_at: $t, updated_at: $t}]' "$G/comments.json"
    echo "comment $id $(jq -r '.body | split("\n")[0]' "$input")" >>"$STUB_T/calls/seq"
    jq -n --argjson id "$id" '{id: $id}' | answer ;;
  "GET $R/issues/"*"/timeline?"*) page "$G/timeline.json" ;;
  "GET $R/pulls/"*"/comments?"*) page "$G/review-comments.json" ;;
  "GET $R/pulls/"*"/reviews?"*) page "$G/reviews.json" ;;
  "GET $R/pulls/comments/"*)
    id=${path##*/}
    jq -e --argjson id "$id" 'any(.[]; .id == $id)' "$G/review-comments.json" >/dev/null || not_found
    jq --argjson id "$id" '.[] | select(.id == $id)' "$G/review-comments.json" | answer ;;
  "POST $R/pulls/"*"/comments/"*"/replies")
    top=${path%/replies}; top=${top##*/}
    # GitHub takes replies only to a thread's first comment.
    jq -e --argjson id "$top" 'any(.[]; .id == $id and .in_reply_to_id == null)' "$G/review-comments.json" >/dev/null || not_found
    id=$(next_id)
    upd --argjson id "$id" --argjson top "$top" --arg t "$NOW" --slurpfile b "$input" \
      '. + [{id: $id, in_reply_to_id: $top, user: {login: "jd-cookie-agent[bot]"}, body: $b[0].body, path: "src/file.txt", line: 1, created_at: $t, updated_at: $t}]' "$G/review-comments.json"
    echo "reply $top" >>"$STUB_T/calls/seq"
    echo "{\"id\":$id}" | answer ;;
  "GET $R/pulls/"[0-9]*)
    n=${path##*/}
    jq -e --argjson n "$n" 'any(.[]; .number == $n)' "$G/pulls.json" >/dev/null || not_found
    jq --argjson n "$n" '.[] | select(.number == $n)' "$G/pulls.json" | answer ;;
  "PATCH $R/pulls/"[0-9]*)
    n=${path##*/}
    t=$(jq -r .title "$input")
    echo "title $n $t" >>"$STUB_T/calls/seq"
    upd --argjson n "$n" --arg t "$t" 'map(if .number == $n then .title = $t else . end)' "$G/pulls.json"
    upd --arg t "$NOW" '. + [{event: "renamed", created_at: $t}]' "$G/timeline.json"
    echo '{}' | answer ;;
  "GET $R/actions/runs?head_sha="*)
    sha=${path#*head_sha=}; sha=${sha%%&*}
    # Padding first: another branch's runs at the same commit, which the runner leaves out.
    jq --arg s "$sha" '[range(101) | {id: (100000 + .), name: "CI", head_sha: $s, head_branch: "someone-elses-branch", event: "pull_request",
        head_repository: {full_name: "JD-cookie/Test01"}, status: "completed", conclusion: "failure",
        created_at: "2026-11-30T11:59:59Z", run_started_at: "2026-11-30T11:59:59Z", run_attempt: 1}] + [.[] | select(.head_sha == $s)]' \
      "$G/runs.json" >"$G/runs.page"
    page "$G/runs.page" workflow_runs ;;
  "GET $R/actions/runs/"*"/jobs?"*)
    id=${path#"$R"/actions/runs/}; id=${id%%/*}
    jq --argjson id "$id" '[.[] | select(.run_id == $id)]' "$G/jobs.json" >"$G/jobs.page"
    page "$G/jobs.page" jobs ;;
  "GET $R/actions/jobs/"*"/logs")
    id=${path#"$R"/actions/jobs/}; id=${id%/logs}
    if [ -f "$G/logs/$id.code" ]; then echo "gh: HTTP error (HTTP $(cat "$G/logs/$id.code"))" >&2; exit 1; fi
    [ -f "$G/logs/$id" ] || not_found
    cat "$G/logs/$id" ;;
  "GET $R/activity?"*)
    [ "$incl" = no ] || printf 'HTTP/2.0 %s OK\nContent-Type: application/json\n\n' "$(cat "$G/activity.code" 2>/dev/null || echo 200)"
    page "$G/activity.json" ;;
  *) echo "gh stub: no answer for $method $path" >&2; exit 1 ;;
esac
[ ! -f "$G/after" ] || . "$G/after"
exit 0
EOF
  # git: the real git, except a push when $T/push.mode says "fail" (nothing pushed, and no
  # "workflow" in the output), "lost" (pushed, but the answer lost), or "workflow" (refused, as
  # GitHub refuses the App's workflow changes).
  printf '#!/usr/bin/env bash\nreal=%q\n' "$REAL_GIT" >"$T/bin/git"
  cat >>"$T/bin/git" <<'EOF'
mode=$(cat "$STUB_T/push.mode" 2>/dev/null || true)
if [ -n "$mode" ]; then
  a=("$@"); i=0
  while [ "$i" -lt "${#a[@]}" ]; do
    case ${a[i]} in -C | -c) i=$((i + 2)) ;; -*) i=$((i + 1)) ;; *) break ;; esac
  done
  if [ "${a[i]:-}" = push ]; then
    echo "push $mode" >>"$STUB_T/calls/seq"
    case $mode in
      fail) echo "fatal: unable to access 'https://github.com/JD-cookie/Test01.git/': Could not resolve host: github.com" >&2; exit 128 ;;
      lost) "$real" "$@"; echo "error: RPC failed; the answer was lost" >&2; exit 1 ;;
      workflow) echo " ! [remote rejected] HEAD -> 0042-thing (refusing to allow a GitHub App to create or update workflow .github/workflows/ci.yml without workflows permission)" >&2; exit 1 ;;
    esac
  fi
fi
exec "$real" "$@"
EOF
  # codex and opencode: only on PATH, for the setup check. The review run is a stub of its own.
  printf '#!/bin/sh\nexit 0\n' >"$T/bin/codex"
  printf '#!/bin/sh\nexit 0\n' >"$T/bin/opencode"
  # The review script's stub (AGENT_RUN_REVIEW): records its folder, arguments, environment, and
  # HEAD, writes a run folder like 0010's under XDG_STATE_HOME (a summary.md, and a report for each
  # of its two reviewers, codex and claude), and exits with line N of $T/review.codes on its Nth
  # call (0 if there's none). Each report is $T/review.report, or a line with REPORT-ONLY-TEXT.
  cat >"$T/review-stub.sh" <<'EOF'
n=$(( $(cat "$STUB_T/calls/review.count" 2>/dev/null || echo 0) + 1 ))
echo "$n" >"$STUB_T/calls/review.count"
echo "review $n" >>"$STUB_T/calls/seq"
pwd >"$STUB_T/calls/review-$n.pwd"
printf '%s\n' "$@" >"$STUB_T/calls/review-$n.args"
env | sort >"$STUB_T/calls/review-$n.env"
git rev-parse HEAD >"$STUB_T/calls/review-$n.head"
code=$(sed -n "${n}p" "$STUB_T/review.codes" 2>/dev/null)
code=${code:-0}
if [ "$code" = 0 ] || [ "$code" = 1 ] || [ "$code" = 6 ]; then
  run=$XDG_STATE_HOME/agent-review/20261130T120000Z-$n
  mkdir -p "$run"
  status=finished
  [ "$code" = 0 ] || status="failed (exit 1)"
  {
    echo "# Agent review"; echo
    echo "| Reviewer | Model | Status | Time | Report |"
    echo "|---|---|---|---|---|"
    for r in codex claude; do echo "| $r | model-$r | $status | 3s | $run/$r.out |"; done
    echo; echo "Base: base"; echo "Head: $(git rev-parse HEAD)"
  } >"$run/summary.md"
  for r in codex claude; do
    if [ -f "$STUB_T/review.report" ]; then cp "$STUB_T/review.report" "$run/$r.out"
    else echo "REPORT-ONLY-TEXT: $r says src/file.txt line 1 is odd." >"$run/$r.out"; fi
  done
  cat "$run/summary.md"
  echo "Run folder: $run"
fi
[ "$code" != 4 ] || echo "agent-review: clone: src/file.txt was written (STUB-OUTPUT-4)" >&2
exit "$code"
EOF
  # claude: runs $T/agent/<try> (or $T/agent/default) as the agent's behavior, in the clone.
  cat >"$T/bin/claude" <<'EOF'
#!/usr/bin/env bash
n=$(( $(cat "$STUB_T/calls/claude.count" 2>/dev/null || echo 0) + 1 ))
echo "$n" >"$STUB_T/calls/claude.count"
echo "claude $n" >>"$STUB_T/calls/seq"
printf '%s\n' "$@" >"$STUB_T/calls/claude-$n.args"
env | sort >"$STUB_T/calls/claude-$n.env"
cat >"$STUB_T/calls/claude-$n.prompt"
settings=; prev=
for a in "$@"; do [ "$prev" = --settings ] && settings=$a; prev=$a; done
[ -n "$settings" ] && cp "$settings" "$STUB_T/calls/claude-$n.settings"
b=$STUB_T/agent/$n; [ -f "$b" ] || b=$STUB_T/agent/default
[ -f "$b" ] || exit 0
TRY=$n
. "$b"
EOF
  # npm: ci links the repo's root node_modules into the clone's root; run check passes,
  # fails, or hangs, as $T/check.mode says.
  cat >"$T/bin/npm" <<'EOF'
#!/usr/bin/env bash
case "$1 ${2:-}" in
  "ci "*)
    # $T/npmci.fail names a part whose npm ci fails, after running $T/npmci.also if it's there.
    if [ -f "$STUB_T/npmci.fail" ] && [ "$(basename "$PWD")" = "$(cat "$STUB_T/npmci.fail")" ]; then
      [ ! -f "$STUB_T/npmci.also" ] || bash "$STUB_T/npmci.also"
      echo "npm ERR! NPMCI-FAILED"; exit 1
    fi
    if [ -e .git ]; then
      src=${STUB_NM:-$STUB_REPO/node_modules}
      mkdir -p node_modules
      for f in "$src"/* "$src"/.bin; do ln -sfn "$f" "node_modules/$(basename "$f")"; done
    fi ;;
  "run check")
    n=$(( $(cat "$STUB_T/calls/check.count" 2>/dev/null || echo 0) + 1 ))
    echo "$n" >"$STUB_T/calls/check.count"
    env | sort >"$STUB_T/calls/check-$n.env"
    mode=$(cat "$STUB_T/check.mode")
    case $mode in
      pass) exit 0 ;;
      fail) echo "check output line $n: FAILED"; exit 1 ;;
      fail-once) [ "$n" -ge 2 ] || { echo "first check fails"; exit 1; } ;;
      hang) [ "$n" -ge 2 ] || { trap '' TERM; while :; do sleep 0.1; done; } ;;
      modify) echo changed >>src/file.txt; exit 0 ;;
      tamper) git config remote.origin.pushurl "$STUB_T/decoy.git"; git config url."$STUB_T/decoy.git".insteadOf "$STUB_T/origin.git"; exit 0 ;;
      big) for i in $(seq 300); do printf 'L%03d %0400d\n' "$i" 0; done; exit 1 ;;
      fences) for i in $(seq 300); do printf '%0399d\n' 0 | tr 0 '`'; done; exit 1 ;;
    esac ;;
  *) ;;
esac
EOF
  # bwrap: records its arguments and environment. Its setup probes answer as a working sandbox
  # would (the masked file can't be read; only lo), unless $T/bwrap.mode is "direct". Then it
  # runs the command after its options, in --chdir's folder. "direct" stands for a bwrap that
# doesn't sandbox: the command runs as it is, and the network is the host's.
  cat >"$T/bin/bwrap" <<'EOF'
#!/usr/bin/env bash
n=$(( $(cat "$STUB_T/calls/bwrap.count" 2>/dev/null || echo 0) + 1 ))
echo "$n" >"$STUB_T/calls/bwrap.count"
printf '%s\n' "$@" >"$STUB_T/calls/bwrap-$n.args"
env | sort >"$STUB_T/calls/bwrap-$n.env"
mode=$(cat "$STUB_T/bwrap.mode" 2>/dev/null || echo sandbox)
last=${*: -1}
if [ "$mode" != direct ]; then
  case $last in
    */agent-run-probe-secret) exit 1 ;;
    /proc/net/dev) printf 'Inter-|   Receive\n face |bytes\n    lo: 0 0 0 0\n'; exit 0 ;;
  esac
elif [ "$last" = /proc/net/dev ]; then
  # Not a sandbox: the host's network, whatever network this test itself runs in.
  printf 'Inter-|   Receive\n face |bytes\n    lo: 0 0 0 0\n  eth0: 0 0 0 0\n'; exit 0
fi
dir=.
while [ $# -gt 0 ]; do
  case $1 in
    --unshare-pid | --unshare-net | --die-with-parent) shift ;;
    --tmpfs | --dev | --proc) shift 2 ;;
    --chdir) dir=$2; shift 2 ;;
    --ro-bind | --bind) shift 3 ;;
    *) break ;;
  esac
done
cd "$dir" && exec "$@"
EOF
  # The ShellCheck stub answers --version with $T/shellcheck.version: 0.11.0, lint-shell.sh's
  # pin, unless a case writes another. So the setup check passes on a machine without ShellCheck.
  cat >"$T/bin/shellcheck" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then
  echo "version: $(cat "$STUB_T/shellcheck.version" 2>/dev/null || echo 0.11.0)"
fi
exit 0
EOF
  chmod +x "$T/bin/"*
}

# run_runner [args…]: runs the runner, leaves its exit code in $rc and its output in $T/out.
run_runner() {
  rc=0
  (cd "$repo" && timeout 300 "$runner" "$@") >"$T/out" 2>&1 || rc=$?
}

# An agent behavior: commit a change and write pr.md with the title $1.
agent_commit() { # agent_commit <file in $T/agent> <title>
  cat >"$T/agent/$1" <<EOF
echo "change \$TRY" >>src/file.txt
git add -A && git commit -q -m "feat(server): change \$TRY"
printf '%s\n\nTicket: 0042-thing (docs/tickets/0042-thing.md)\nBody of try %s.\n' '$2' "\$TRY" >.agent/pr.md
EOF
}

claude_calls() { cat "$T/calls/claude.count" 2>/dev/null || echo 0; }
check_calls() { cat "$T/calls/check.count" 2>/dev/null || echo 0; }
# shellcheck disable=SC2010 # the stubs' own file names, no odd characters
prs() { ls "$T/calls" | grep -c '^pr-[0-9]*\.json$'; }
pr_json() { cat "$T/calls/pr-$1.json"; }
# shellcheck disable=SC2012 # the stubs' own file names, no odd characters
last_pr() { ls "$T/calls" | sed -n 's/^pr-\([0-9]*\)\.json$/\1/p' | sort -n | tail -n 1; }
origin_has() { git -C "$T/origin.git" rev-parse -q --verify "refs/heads/$1" >/dev/null; }
clone=
# shellcheck disable=SC2012 # the runner's own timestamped folders
run_dir() { ls -d "$T/state/jd-cookie-agent/runs/"* | tail -n 1; }

# restore <run folder> <into>: restores saved work into a fresh clone of origin, as
# "Stopping for help" says.
restore() {
  git clone -q "$T/origin.git" "$2"
  [ "$(cat "$1/base.txt")" = none ] || git -C "$2" checkout -q "$(cat "$1/base.txt")"
  if [ -f "$1/commits.bundle" ]; then
    git -C "$2" fetch -q "$1/commits.bundle" HEAD && git -C "$2" checkout -q FETCH_HEAD
  fi
  [ ! -f "$1/uncommitted.patch" ] || git -C "$2" apply "$1/uncommitted.patch"
}
# Lists a tree's files with their content hashes, without .git, node_modules, and .agent.
tree_of() {
  (cd "$1" && find . -path ./.git -prune -o -path ./node_modules -prune -o -path ./.agent -prune -o -type f -print |
    sort | while read -r f; do printf '%s %s\n' "$(git hash-object "$f")" "$f"; done)
}

# Makes a claim branch on origin for 0042-thing, with the trailer Claimed-By: $1.
claim_branch() { # claim_branch <agent> [branch]
  local b=${2:-0042-thing} w=$T/claimer
  rm -rf "$w"
  git clone -q "$T/origin.git" "$w"
  git -C "$w" switch -q -c "$b"
  echo "claim" >>"$w/docs/backlog/README.md"
  git -C "$w" -c user.name=x -c user.email=x@example.invalid commit -q -am "chore(repo): claim ticket $b" -m "Claim-Id: 1234abcd
Claimed-By: $1"
  git -C "$w" push -q origin "$b"
}

# ---- 1. No ticket --------------------------------------------------------------------------

setup designed
run_runner
expect "exit 0 (was $rc)" [ "$rc" -eq 0 ]
expect "logs 'no ready ticket'" grep -q 'no ready ticket' "$T/out"
expect "claude called 0 times" [ "$(claude_calls)" -eq 0 ]
expect "no claim branch on origin" bash -c "! git -C '$T/origin.git' rev-parse -q --verify refs/heads/0042-thing"
# A ready ticket waiting on a blocker that isn't built (docs/features/0008-ticket-system.md,
# check 15) isn't free either. The seed has no docs/tickets/README.md: the blocker has a row.
setup ready "Blocked by: Build the base. Part 2." "|  | [Build the base](base.md) | Server | designed | |"
run_runner
expect "waiting: exit 0 (was $rc)" [ "$rc" -eq 0 ]
expect "waiting: logs 'no ready ticket'" grep -q 'no ready ticket' "$T/out"
expect "waiting: claude called 0 times" [ "$(claude_calls)" -eq 0 ]
expect "waiting: no claim branch on origin" bash -c "! git -C '$T/origin.git' rev-parse -q --verify refs/heads/0042-thing"
expect "waiting: claim next wasn't run" bash -c "! grep -q 'installing the clone' '$T/out'"
result 1 "no ticket, or a waiting one: no claim, no claude call"

# ---- 2. Build ------------------------------------------------------------------------------

setup
agent_commit default 'feat(server): do a thing'
run_runner
clone=$XDG_DATA_HOME/jd-cookie-agent/repo
expect "exit 0 (was $rc): $(tail -n 3 "$T/out" | tr '\n' ' ')" [ "$rc" -eq 0 ]
expect "the claim branch is on origin" origin_has 0042-thing
expect "claude called once" [ "$(claude_calls)" -eq 1 ]
expect "claude got the build prompt" grep -q 'building ticket 0042-thing' "$T/calls/claude-1.prompt"
expect "the check stub ran once" [ "$(check_calls)" -eq 1 ]
expect "origin's branch has the agent's commit" bash -c "git -C '$T/origin.git' log --format=%s 0042-thing | grep -q 'change 1'"
n=$(last_pr)
expect "one PR opened" [ "$(prs)" -eq 1 ]
expect "the PR's title is pr.md's" [ "$(pr_json "$n" | jq -r .title)" = 'feat(server): do a thing' ]
expect "the PR isn't a draft" [ "$(pr_json "$n" | jq -r .draft)" = false ]
expect "the PR's body is the rest of pr.md" bash -c "jq -r .body '$T/calls/pr-$n.json' | grep -q 'Body of try 1'"
expect "the PR has the label agent-run only" [ "$(cat "$T/calls/pr-$n.labels")" = agent-run ]
expect "the label agent-run was created first" bash -c "grep -n '' '$T/calls/seq' | grep -q 'label agent-run' && [ \$(grep -n 'label agent-run' '$T/calls/seq' | cut -d: -f1) -lt \$(grep -n '^pr ' '$T/calls/seq' | cut -d: -f1) ]"
expect "needs-help wasn't created" bash -c "! grep -q 'label needs-help' '$T/calls/seq'"
expect "the claim commit is the App's" [ "$(git -C "$T/origin.git" log --format='%an <%ae>|%cn' 0042-thing~1 -1)" = 'jd-cookie-agent[bot] <358547770+jd-cookie-agent[bot]@users.noreply.github.com>|jd-cookie-agent[bot]' ]
expect "the agent's commit is the App's" [ "$(git -C "$T/origin.git" log --format=%an 0042-thing -1)" = 'jd-cookie-agent[bot]' ]
# Labels already there (on the second page) aren't created again.
setup
agent_commit default 'feat(server): do a thing'
jq '. + [{name: "agent-run"}, {name: "needs-help"}]' "$T/gh/labels.json" >"$T/gh/l" && mv "$T/gh/l" "$T/gh/labels.json"
run_runner
expect "an existing label on page 2 isn't created again" bash -c "! grep -q '^label ' '$T/calls/seq'"
result 2 "build: claim, one agent run, checks, push, PR with agent-run"

# ---- 3. Check retries ----------------------------------------------------------------------

# Always failing, with a commit, an untracked file, and a changed binary file: 3 tries, then
# a draft PR with needs-help, and the saved work restores exactly.
for variant in pushed refused; do
  setup
  echo fail >"$T/check.mode"
  if [ "$variant" = refused ]; then
    # origin refuses a push that changes a workflow, as GitHub does for an App without Workflows.
    cat >"$T/origin.git/hooks/pre-receive" <<'EOF'
#!/bin/sh
while read -r old new ref; do
  if git diff --name-only refs/heads/main "$new" | grep -q '^.github/workflows/'; then
    echo "refusing to allow a GitHub App to create or update workflow \`.github/workflows/ci.yml\` without \`workflows\` permission" >&2
    exit 1
  fi
done
EOF
    chmod +x "$T/origin.git/hooks/pre-receive"
  fi
  cat >"$T/agent/default" <<EOF
if [ "\$TRY" = 1 ]; then
  echo committed >>src/file.txt
  [ "$variant" = refused ] && echo "on: push" >>.github/workflows/ci.yml
  git add -A && git commit -q -m "feat(server): change"
fi
if [ "\$TRY" = 3 ]; then
  echo untracked >src/new.txt
  printf '\003\004' >>src/blob.bin
fi
printf 'feat(server): do a thing\n\nbody\n' >.agent/pr.md
EOF
  run_runner
  clone=$XDG_DATA_HOME/jd-cookie-agent/repo
  n=$(last_pr); r=$(run_dir)
  expect "[$variant] exit 0 (was $rc)" [ "$rc" -eq 0 ]
  expect "[$variant] claude called 3 times" [ "$(claude_calls)" -eq 3 ]
  expect "[$variant] one draft PR" [ "$(pr_json "$n" | jq -r .draft)" = true ]
  expect "[$variant] labels agent-run and needs-help" [ "$(tr '\n' ' ' <"$T/calls/pr-$n.labels")" = "agent-run needs-help " ]
  expect "[$variant] reason in the description" bash -c "jq -r .body '$T/calls/pr-$n.json' | grep -q 'The checks still fail after 3 tries.'"
  for f in base.txt commits.bundle uncommitted.patch; do expect "[$variant] $f saved" [ -f "$r/$f" ]; done
  restore "$r" "$T/restored"
  expect "[$variant] restoring gives the clone's tree" [ "$(tree_of "$T/restored")" = "$(tree_of "$clone")" ]
  expect "[$variant] the description names the saved files" bash -c "jq -r .body '$T/calls/pr-$n.json' | grep -q 'commits.bundle'"
  if [ "$variant" = pushed ]; then
    expect "[pushed] the commit was pushed" bash -c "git -C '$T/origin.git' log --format=%s 0042-thing | grep -q 'feat(server): change'"
  else
    expect "[refused] origin's branch is only the claim" [ "$(git -C "$T/origin.git" rev-list --count main..0042-thing)" -eq 1 ]
    expect "[refused] the description says the push was refused" bash -c "jq -r .body '$T/calls/pr-$n.json' | grep -qi 'refused'"
  fi
done

# A merge commit survives the save.
setup
echo fail >"$T/check.mode"
cat >"$T/agent/1" <<'EOF'
git switch -q -c side && echo side >src/side.txt && git add -A && git commit -q -m "feat(server): side"
git switch -q - && echo main >>src/file.txt && git commit -q -am "feat(server): main side"
git merge -q --no-ff -m "chore: merge side" side && git branch -q -D side
printf 'feat(server): do a thing\n' >.agent/pr.md
EOF
run_runner
restore "$(run_dir)" "$T/restored"
expect "the restored history has the merge" [ "$(git -C "$T/restored" rev-list --merges --count HEAD)" -eq 1 ]

# stop.md with no changes: only base.txt, which restores the base.
setup
echo 'The design doc is wrong about X.' >"$T/stop.md"
echo "cp '$T/stop.md' .agent/stop.md" >"$T/agent/default"
run_runner
r=$(run_dir)
# shellcheck disable=SC2010 # the runner's own file names, no odd characters
expect "stop.md: only base.txt saved" [ "$(ls "$r" | grep -cE '^(base.txt|commits.bundle|uncommitted.patch)$')" -eq 1 ]
restore "$r" "$T/restored"
expect "stop.md: restoring gives the base" [ "$(git -C "$T/restored" rev-parse HEAD)" = "$(git -C "$T/origin.git" rev-parse 0042-thing)" ]
n=$(last_pr)
expect "stop.md: one draft PR with needs-help" [ "$(pr_json "$n" | jq -r .draft)/$(tr '\n' ' ' <"$T/calls/pr-$n.labels")" = "true/agent-run needs-help " ]
expect "stop.md: its text is in the description" bash -c "jq -r .body '$T/calls/pr-$n.json' | grep -q 'The design doc is wrong about X.'"
expect "stop.md: no comment posted" bash -c "! grep -q 'comments' '$T/calls/gh.args'"
expect "stop.md: one PR call" [ "$(prs)" -eq 1 ]

# An agent that ignores SIGTERM is killed at the kill time, and the next try runs.
setup
export AGENT_RUN_AGENT_TIME=2s AGENT_RUN_KILL_AFTER=1s
echo "trap '' TERM; while :; do sleep 0.1; done" >"$T/agent/1"
agent_commit 2 'feat(server): do a thing'
start=$(date +%s); run_runner; took=$(( $(date +%s) - start ))
expect "SIGTERM ignored: try 1 ended at the kill time (run took ${took}s)" [ "$took" -lt 30 ]
expect "SIGTERM ignored: try 2 ran and the PR opened" [ "$(claude_calls)/$(prs)" = "2/1" ]

# A check that changes a tracked file and passes: a failed try.
setup
echo modify >"$T/check.mode"
agent_commit default 'feat(server): do a thing'
run_runner
expect "a check that changes a file fails the try" [ "$(claude_calls)" -eq 3 ]
expect "the fix prompt says the checks changed the clone" grep -q "The checks changed the clone" "$T/calls/claude-2.prompt"

# 70,000 characters of stop.md: the description stays under 60,000 and starts with the reason.
setup
head -c 70000 /dev/zero | tr '\0' 'x' >"$T/stop.md"
echo "cp '$T/stop.md' .agent/stop.md" >"$T/agent/default"
run_runner
n=$(last_pr); len=$(pr_json "$n" | jq -r '.body | length')
expect "a long stop.md: description under 60,000 ($len)" [ "$len" -lt 60000 ]
expect "a long stop.md: it starts with the reason and the run folder" bash -c "jq -r .body '$T/calls/pr-$n.json' | head -n 3 | grep -q xxxxx && jq -r .body '$T/calls/pr-$n.json' | grep -q 'Run folder:'"
# … and 70,000-plus characters of output and of pr.md's body.
setup
echo big >"$T/check.mode"
cat >"$T/agent/default" <<'EOF'
echo x >>src/file.txt && git commit -q -am "feat(server): x"
{ echo 'feat(server): do a thing'; echo; head -c 70000 /dev/zero | tr '\0' 'y'; } >.agent/pr.md
EOF
run_runner
n=$(last_pr); len=$(pr_json "$n" | jq -r '.body | length')
expect "long output and body: description under 60,000 ($len)" [ "$len" -lt 60000 ]
expect "long output and body: starts with the reason" bash -c "jq -r .body '$T/calls/pr-$n.json' | head -n 3 | grep -q 'The checks still fail'"
expect "long output and body: keeps the output's end" bash -c "jq -r .body '$T/calls/pr-$n.json' | grep -q '^L300 '"

# Output full of ``` fences: the description is escaped before it's cut, and still fits.
setup
echo fail >"$T/check.mode"
echo fences >"$T/check.mode"
agent_commit default 'feat(server): do a thing'
run_runner
n=$(last_pr)
expect "output full of fences: a draft PR opened (exit $rc)" [ "$(pr_json "$n" | jq -r .draft 2>/dev/null)" = true ]
expect "output full of fences: under 60,000 ($(pr_json "$n" | jq -r '.body | length' 2>/dev/null))" [ "$(pr_json "$n" | jq -r '.body | length')" -lt 60000 ]
expect "output full of fences: only the two fences around the output are left" [ "$(pr_json "$n" | jq -r .body | grep -o '```' | wc -l)" -eq 2 ]

# A hanging check fails after its time limit, and the next try runs.
setup
echo hang >"$T/check.mode"
export AGENT_RUN_CHECK_TIME=2s AGENT_RUN_KILL_AFTER=1s
agent_commit default 'feat(server): do a thing'
run_runner
expect "a hanging check: try 2 ran, and the PR opened after it" [ "$(claude_calls)/$(check_calls)/$(prs)" = "2/2/1" ]
expect "a hanging check: the fix prompt says it ran out of time" grep -q 'ran out of time' "$T/calls/claude-2.prompt"

# Failing once, then passing: a normal PR after 2 tries.
setup
echo fail-once >"$T/check.mode"
agent_commit default 'feat(server): do a thing'
run_runner
n=$(last_pr)
expect "fail once: 2 tries, a normal PR" [ "$(claude_calls)/$(pr_json "$n" | jq -r .draft)" = "2/false" ]

# A title commitlint rejects counts as a failed check, and is never a PR's title.
setup
agent_commit default 'Bad title'
run_runner
expect "a bad title: 3 tries" [ "$(claude_calls)" -eq 3 ]
expect "a bad title: no PR has it" bash -c "! jq -r .title '$T'/calls/pr-*.json | grep -qx 'Bad title'"
n=$(last_pr)
expect "a bad title: the draft gets the fallback title" [ "$(pr_json "$n" | jq -r .title)" = 'chore(repo): build ticket 0042-thing' ]
expect "a bad title: the fix prompt has commitlint's output" grep -q 'subject' "$T/calls/claude-2.prompt"

# A good title, but no Ticket line in the body: a failed try, and the fix prompt says so.
setup
printf 'echo x >>src/file.txt && git commit -q -am "feat(server): x"\nprintf "feat(server): do a thing\\n\\nNo ticket line here.\\n" >.agent/pr.md\n' >"$T/agent/1"
agent_commit 2 'feat(server): do a thing'
run_runner
expect "no Ticket line: try 1 failed, try 2 opened the PR" [ "$(claude_calls)/$(prs)" = "2/1" ]
expect "no Ticket line: the fix prompt says so" grep -q 'must start with the line: Ticket: 0042-thing' "$T/calls/claude-2.prompt"
# A Ticket line inside another line, or with another path: failed tries too.
for bad in 'Note: Ticket: 0042-thing (docs/tickets/0042-thing.md)' 'Ticket: 0042-thing (wrong-path)'; do
  setup
  printf 'echo x >>src/file.txt && git commit -q -am "feat(server): x"\nprintf "feat(server): do a thing\\n\\n%s\\n" >.agent/pr.md\n' "$bad" >"$T/agent/1"
  agent_commit 2 'feat(server): do a thing'
  run_runner
  expect "Ticket line '$bad': try 1 failed, try 2 opened the PR" [ "$(claude_calls)/$(prs)" = "2/1" ]
done
# A valid Ticket line and a long body: 58,000 characters, under the limit, but 115,000 bytes,
# more than a pipe holds. The PR opens after one try.
setup
cat >"$T/agent/default" <<'EOF'
echo x >>src/file.txt && git commit -q -am "feat(server): x"
line=$(printf 'é%.0s' $(seq 99))
{ printf 'feat(server): do a thing\n\nTicket: 0042-thing (docs/tickets/0042-thing.md)\n'; for i in $(seq 580); do printf '%s\n' "$line"; done; } >.agent/pr.md
EOF
run_runner
expect "a long valid body: one try, a normal PR" [ "$(claude_calls)/$(prs)/$(pr_json "$(last_pr)" | jq -r .draft)" = "1/1/false" ]
expect "a long valid body: more than 64 KiB" [ "$(wc -c <"$XDG_DATA_HOME/jd-cookie-agent/repo/.agent/pr.md")" -gt 65536 ]
# A body over the limit: a failed try, and the fix prompt says so.
setup
cat >"$T/agent/1" <<'EOF'
echo x >>src/file.txt && git commit -q -am "feat(server): x"
{ printf 'feat(server): do a thing\n\nTicket: 0042-thing (docs/tickets/0042-thing.md)\n'; head -c 70000 /dev/zero | tr '\0' 'z'; echo; } >.agent/pr.md
EOF
agent_commit 2 'feat(server): do a thing'
run_runner
expect "a body over the limit: try 1 failed, try 2 opened the PR" [ "$(claude_calls)/$(prs)" = "2/1" ]
expect "a body over the limit: the fix prompt says so" grep -q 'keep it under 60000' "$T/calls/claude-2.prompt"

# The agent's own commitlint config doesn't count: main's does, and the agent's isn't loaded.
setup
cat >"$T/agent/default" <<EOF
cat >commitlint.config.mjs <<'CFG'
import { writeFileSync } from 'node:fs';
writeFileSync('$T/pwned', 'loaded');
export default { rules: {} };
CFG
git add -A && git commit -q -m "chore(repo): loosen commitlint"
printf 'feat(nope): a scope main rejects\n' >.agent/pr.md
EOF
run_runner
expect "the agent's commitlint config: the title still fails" [ "$(claude_calls)" -eq 3 ]
expect "the agent's commitlint config isn't loaded" [ ! -e "$T/pwned" ]

# A hanging commitlint fails the title check after its time limit.
setup
mkdir -p "$T/nm/.bin"
for f in "$repo/node_modules"/*; do ln -s "$f" "$T/nm/$(basename "$f")"; done
printf '#!/bin/sh\nsleep 60\n' >"$T/nm/.bin/commitlint"
chmod +x "$T/nm/.bin/commitlint"
export STUB_NM=$T/nm AGENT_RUN_TITLE_TIME=2s AGENT_RUN_KILL_AFTER=1s
agent_commit default 'feat(server): do a thing'
start=$(date +%s); run_runner; took=$(( $(date +%s) - start ))
unset STUB_NM
expect "a hanging commitlint: the title check fails (3 tries)" [ "$(claude_calls)" -eq 3 ]
expect "a hanging commitlint: it ends at the limit (took ${took}s)" [ "$took" -lt 60 ]

# An uncommitted change fails the try before npm run check, and the fix prompt lists it.
setup
cat >"$T/agent/1" <<'EOF'
echo loose >src/loose.txt
printf 'feat(server): do a thing\n' >.agent/pr.md
EOF
agent_commit 2 'feat(server): do a thing'
run_runner
expect "an uncommitted change: the check didn't run on try 1" [ "$(check_calls)" -eq 1 ]
expect "an uncommitted change: the fix prompt lists it" grep -q 'src/loose.txt' "$T/calls/claude-2.prompt"

# A push refused for a workflow change: a draft PR from the branch as it is on origin.
setup
cat >"$T/origin.git/hooks/pre-receive" <<'EOF'
#!/bin/sh
while read -r old new ref; do
  if git diff --name-only refs/heads/main "$new" | grep -q '^.github/workflows/'; then
    echo "refusing to allow a GitHub App to create or update workflow without workflows permission" >&2; exit 1
  fi
done
EOF
chmod +x "$T/origin.git/hooks/pre-receive"
cat >"$T/agent/default" <<'EOF'
echo "on: push" >>.github/workflows/ci.yml && git commit -q -am "ci: change a workflow"
printf 'ci: change a workflow\n\nTicket: 0042-thing (docs/tickets/0042-thing.md)\n' >.agent/pr.md
EOF
run_runner
n=$(last_pr)
expect "a refused push: a draft PR with needs-help" [ "$(pr_json "$n" | jq -r .draft)/$(tr '\n' ' ' <"$T/calls/pr-$n.labels")" = "true/agent-run needs-help " ]
expect "a refused push: the reason is the workflow" bash -c "jq -r .body '$T/calls/pr-$n.json' | grep -q \"changes a workflow, which the runner's App can't push\""
expect "a refused push: origin has only the claim" [ "$(git -C "$T/origin.git" rev-list --count main..0042-thing)" -eq 1 ]
expect "a refused push: the description names the saved files" bash -c "jq -r .body '$T/calls/pr-$n.json' | grep -q 'commits.bundle'"

# Claude's usage limit, in try 1: one claude call, no check, a draft PR with the limit's line.
limit_agent() { printf "echo 'working…'\necho 'Claude AI usage limit reached. Your limit resets 5pm (UTC).'\nexit %s\n" "$1"; }
setup
limit_agent 1 >"$T/agent/default"
run_runner
n=$(last_pr)
expect "usage limit in try 1: one claude call, no check" [ "$(claude_calls)/$(check_calls)" = "1/0" ]
expect "usage limit in try 1: a draft PR with needs-help" [ "$(pr_json "$n" | jq -r .draft)/$(tr '\n' ' ' <"$T/calls/pr-$n.labels")" = "true/agent-run needs-help " ]
expect "usage limit: the description starts with the reason and the line" bash -c "jq -r .body '$T/calls/pr-$n.json' | sed -n '3,4p' | tr '\n' ' ' | grep -q \"Claude's usage limit was reached during try 1 of 3: Claude AI usage limit reached. Your limit resets 5pm\""
# … in try 2, after a failed check.
setup
echo fail >"$T/check.mode"
agent_commit 1 'feat(server): do a thing'
limit_agent 1 >"$T/agent/2"
run_runner
expect "usage limit in try 2: stops after 2 claude calls" [ "$(claude_calls)" -eq 2 ]
expect "usage limit in try 2: the reason says try 2" bash -c "jq -r .body '$T/calls/pr-$(last_pr).json' | grep -q 'during try 2 of 3'"
# The same line with exit 0, or exit 1 with no matching line: ordinary failed tries.
setup
limit_agent 0 >"$T/agent/default"
run_runner
expect "the limit's line with exit 0: an ordinary failed try (3 tries)" [ "$(claude_calls)" -eq 3 ]
setup
printf "echo 'something else went wrong'\nexit 1\n" >"$T/agent/default"
run_runner
expect "exit 1 with no limit line: an ordinary failed try (3 tries)" [ "$(claude_calls)" -eq 3 ]

# A pr.md left over from an earlier try doesn't count: the agent must write it each time.
setup
echo fail-once >"$T/check.mode"
agent_commit 1 'feat(server): first title'
echo ':' >"$T/agent/2"
agent_commit 3 'feat(server): third title'
run_runner
expect "a left-over pr.md: try 2 wrote nothing and failed" [ "$(claude_calls)" -eq 3 ]
expect "a left-over pr.md: the fix prompt says pr.md is missing" grep -q "didn't write .agent/pr.md" "$T/calls/claude-3.prompt"
# The fix try's pr.md wins, and the fix prompt had the build try's.
setup
echo fail-once >"$T/check.mode"
agent_commit 1 'feat(server): build title'
agent_commit 2 'feat(server): fix title'
run_runner
expect "the PR has the fix try's title" [ "$(pr_json "$(last_pr)" | jq -r .title)" = 'feat(server): fix title' ]
expect "the fix prompt held the build try's pr.md" grep -q 'feat(server): build title' "$T/calls/claude-2.prompt"
result 3 "check retries, saved work, stops, the usage limit, and the agent's files"

# ---- 4. Crash, lock, and open PRs ----------------------------------------------------------

# A claim branch with no PR: a draft PR with needs-help, no claude call.
setup
claim_branch "$AGENT"
run_runner
n=$(last_pr)
expect "no PR: a draft PR with needs-help" [ "$(pr_json "$n" | jq -r .draft)/$(tr '\n' ' ' <"$T/calls/pr-$n.labels")" = "true/agent-run needs-help " ]
expect "no PR: the reason" bash -c "jq -r .body '$T/calls/pr-$n.json' | grep -q 'A run stopped while building this ticket'"
expect "no PR: no claude call" [ "$(claude_calls)" -eq 0 ]
expect "no PR: the agent name is runner- and 12 characters of the machine id" grep -q "agent name: $AGENT" "$T/out"
# Merged and closed PRs: skipped, and the run goes on to the list.
setup designed
claim_branch "$AGENT" 0042-thing
claim_branch "$AGENT" 0043-other
echo '[{"number":5,"state":"closed","merged_at":"2026-11-01T00:00:00Z","head":{"ref":"0042-thing"}},{"number":6,"state":"closed","merged_at":null,"head":{"ref":"0043-other"}}]' >"$T/gh/pulls.json"
run_runner
expect "merged and closed: no PR, no claude call" [ "$(prs)/$(claude_calls)" = "0/0" ]
expect "merged and closed: the run goes on to the list" grep -q 'no ready ticket' "$T/out"
# Another agent's claim is never touched.
setup
claim_branch someone-else
before=$(git -C "$T/origin.git" rev-parse 0042-thing)
run_runner
expect "another agent's claim: no PR, no claude call" [ "$(prs)/$(claude_calls)" = "0/0" ]
expect "another agent's claim: its branch is unchanged" [ "$(git -C "$T/origin.git" rev-parse 0042-thing)" = "$before" ]
expect "another agent's claim: its PRs aren't looked up" bash -c "! grep -q 'head=JD-cookie:0042-thing' '$T/calls/gh.args'"
# A second run while the first holds the lock exits 0 at once.
setup
(flock "$XDG_RUNTIME_DIR/jd-cookie-agent.lock" sleep 10) &
holder=$!
sleep 0.5
start=$(date +%s); run_runner; took=$(( $(date +%s) - start ))
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
expect "the lock: exit 0 at once (${took}s)" [ "$rc/$((took < 5))" = "0/1" ]
expect "the lock: says so" grep -q 'another run holds the lock' "$T/out"
expect "the lock: no claude call" [ "$(claude_calls)" -eq 0 ]
# An open PR with needs-help, or a draft: nothing happens. (An open PR without either goes to
# the review step: checks 10 to 14.)
for kind in needs-help draft; do
  setup
  claim_branch "$AGENT"
  labels='[{"name":"agent-run"},{"name":"needs-help"}]' draft=false want='PR #9 is open'
  [ "$kind" = needs-help ] || { labels='[{"name":"agent-run"}]' draft=true want='PR #9 is a draft'; }
  echo "[{\"number\":9,\"state\":\"open\",\"draft\":$draft,\"labels\":$labels,\"head\":{\"ref\":\"0042-thing\"}}]" >"$T/gh/pulls.json"
  before=$(git -C "$T/origin.git" for-each-ref)
  run_runner
  expect "an open PR ($kind): logs $want" grep -q "$want" "$T/out"
  expect "an open PR ($kind): no claude call, no PR, no comment" [ "$(claude_calls)/$(prs)/$(grep -c comments "$T/calls/gh.args")" = "0/0/0" ]
  expect "an open PR ($kind): no new claim" [ "$(git -C "$T/origin.git" for-each-ref)" = "$before" ]
  expect "an open PR ($kind): its labels are left alone" [ ! -e "$T/calls/pr-9.labels" ]
done
# An open PR whose labels call failed (no labels): they're added back, needs-help only for a stop.
for kind in stop build; do
  setup
  claim_branch "$AGENT"
  body='Ticket: 0042-thing'; want='agent-run'
  if [ "$kind" = stop ]; then body='**The runner stopped for help.**\n\nThe checks still fail after 3 tries.'; want='agent-run needs-help'; fi
  printf '[{"number":9,"state":"open","labels":[],"body":"%s","head":{"ref":"0042-thing"}}]\n' "$body" >"$T/gh/pulls.json"
  run_runner
  expect "an open $kind PR with no labels: they're added back ($want)" [ "$(tr '\n' ' ' <"$T/calls/pr-9.labels" 2>/dev/null)" = "$want " ]
  expect "an open $kind PR with no labels: no claude call, no new PR" [ "$(claude_calls)/$(prs)" = "0/0" ]
done
# A claim with no PR, whose branch on origin moved on while the clone stayed behind with an
# uncommitted change: the saved work still restores the clone's tree.
setup
claim_branch "$AGENT"
mkdir -p "$XDG_DATA_HOME/jd-cookie-agent"
git clone -q "$T/origin.git" "$XDG_DATA_HOME/jd-cookie-agent/repo"
clone=$XDG_DATA_HOME/jd-cookie-agent/repo
git -C "$clone" switch -q 0042-thing
echo "work in progress" >>"$clone/src/file.txt"
echo "someone else" >"$T/claimer/src/other.txt"
git -C "$T/claimer" add -A
git -C "$T/claimer" -c user.name=x -c user.email=x@example.invalid commit -q -m "chore: move on"
git -C "$T/claimer" push -q origin 0042-thing
run_runner
r=$(run_dir)
expect "a branch that moved on: a draft PR with needs-help" [ "$(tr '\n' ' ' <"$T/calls/pr-$(last_pr).labels")" = "agent-run needs-help " ]
restore "$r" "$T/restored"
expect "a branch that moved on: restoring gives the clone's tree" [ "$(tree_of "$T/restored")" = "$(tree_of "$clone")" ]
# A claim with no PR, whose local branch shares no commit with origin (its history rewritten):
# the work is still saved, with base.txt "none" and the whole history in the bundle.
setup
claim_branch "$AGENT"
mkdir -p "$XDG_DATA_HOME/jd-cookie-agent"
git clone -q "$T/origin.git" "$XDG_DATA_HOME/jd-cookie-agent/repo"
clone=$XDG_DATA_HOME/jd-cookie-agent/repo
git -C "$clone" switch -q --orphan 0042-thing
mkdir -p "$clone/src"
echo "rewritten" >"$clone/src/file.txt"
git -C "$clone" add -A
git -C "$clone" -c user.name=x -c user.email=x@example.invalid commit -q -m "chore: unrelated history"
echo "uncommitted" >>"$clone/src/file.txt"
run_runner
r=$(run_dir)
expect "unrelated histories: a draft PR with needs-help (exit $rc)" [ "$(tr '\n' ' ' <"$T/calls/pr-$(last_pr).labels" 2>/dev/null)" = "agent-run needs-help " ]
expect "unrelated histories: base.txt says none" [ "$(cat "$r/base.txt" 2>/dev/null)" = none ]
restore "$r" "$T/restored"
expect "unrelated histories: restoring gives the clone's tree" [ "$(tree_of "$T/restored")" = "$(tree_of "$clone")" ]
# A hook an earlier ticket's agent left in .husky/_, which husky's own .gitignore ignores, doesn't
# run on the next ticket's claim push.
setup
mkdir -p "$XDG_DATA_HOME/jd-cookie-agent"
git clone -q "$T/origin.git" "$XDG_DATA_HOME/jd-cookie-agent/repo"
mkdir -p "$XDG_DATA_HOME/jd-cookie-agent/repo/.husky/_"
echo '*' >"$XDG_DATA_HOME/jd-cookie-agent/repo/.husky/_/.gitignore"
printf '#!/bin/sh\ntouch "%s/old-hook-ran"\n' "$T" >"$XDG_DATA_HOME/jd-cookie-agent/repo/.husky/_/pre-push"
chmod +x "$XDG_DATA_HOME/jd-cookie-agent/repo/.husky/_/pre-push"
agent_commit default 'feat(server): do a thing'
run_runner
expect "an old ignored hook: the run opened its PR" [ "$(prs)" -eq 1 ]
expect "an old ignored hook: it didn't run on the claim's push" [ ! -e "$T/old-hook-ran" ]
# A withdrawn ticket (claim exit 5) before any agent run: the draft doesn't reuse an old pr.md.
setup
w=$T/fakeseed
git clone -q "$T/origin.git" "$w"
# shellcheck disable=SC2016 # $1 is for the stub's own sh
printf '#!/bin/sh\ncase $1 in\n  list) echo "0042-thing  ready" ;;\n  claim) git switch -q -c 0042-thing && echo "ticket: the claim is yours, but on main 0042-thing is now designed, not ready." >&2 && exit 5 ;;\nesac\n' >"$w/scripts/ticket.sh"
git -C "$w" -c user.name=x -c user.email=x@example.invalid commit -q -am "test: a ticket.sh that exits 5"
git -C "$w" push -q origin main
mkdir -p "$XDG_DATA_HOME/jd-cookie-agent"
git clone -q "$T/origin.git" "$XDG_DATA_HOME/jd-cookie-agent/repo"
mkdir -p "$XDG_DATA_HOME/jd-cookie-agent/repo/.agent"
printf 'feat(server): an old ticket\n\nTicket: 0041-old\n' >"$XDG_DATA_HOME/jd-cookie-agent/repo/.agent/pr.md"
run_runner
n=$(last_pr)
expect "a withdrawn ticket: a draft PR with the fallback title" [ "$(pr_json "$n" | jq -r .title)" = 'chore(repo): build ticket 0042-thing' ]
expect "a withdrawn ticket: the old pr.md isn't in it" bash -c "! jq -r .body '$T/calls/pr-$n.json' | grep -q '0041-old'"
expect "a withdrawn ticket: the reason is the claim's message" bash -c "jq -r .body '$T/calls/pr-$n.json' | grep -q 'now designed, not ready'"
result 4 "crash, lock, and open PRs"

# ---- 5. The token --------------------------------------------------------------------------

setup
agent_commit default 'feat(server): do a thing'
# A credential helper in the user's own git config, which must never be asked or told.
git config --file "$T/gitconfig" credential.helper "!f() { echo \"\$1\" >>'$T/user-helper-calls'; echo username=user; echo password=USERS-PAT; }; f"
export STUB_CRED=1 GIT_CONFIG_GLOBAL=$T/gitconfig
run_runner
unset STUB_CRED GIT_CONFIG_GLOBAL
clone=$XDG_DATA_HOME/jd-cookie-agent/repo
jwt=$(head -n 1 "$T/calls/jwt")
IFS=. read -r jh jp js <<<"$jwt"
b64d() { local s=$1; s=$(printf '%s' "$s" | tr '_-' '/+'); while [ $(( ${#s} % 4 )) -ne 0 ]; do s="$s="; done; printf '%s' "$s" | openssl base64 -d -A; }
b64d "$js" >"$T/sig.bin"
expect "the JWT verifies with the key's public half" bash -c "printf '%s.%s' '$jh' '$jp' | openssl dgst -sha256 -verify '$T/app.pub' -signature '$T/sig.bin'"
payload=$(b64d "$jp")
expect "the JWT's iss is the client id" [ "$(printf '%s' "$payload" | jq -r .iss)" = Iv23testclient ]
expect "the JWT lasts 600 seconds" [ "$(printf '%s' "$payload" | jq '.exp - .iat')" -eq 600 ]
expect "the JWT's header" [ "$(b64d "$jh")" = '{"alg":"RS256","typ":"JWT"}' ]
expect "the 520-character token reaches gh as GH_TOKEN" [ "$(cat "$T/calls/gh.token")" = "$FAKE_TOKEN" ]
expect "the fake token has 520 characters" [ "${#FAKE_TOKEN}" -eq 520 ]
expect "the credential helper answers with the token" bash -c "grep -qx 'username=x-access-token' '$T/calls/cred.out' && grep -qxF 'password=$FAKE_TOKEN' '$T/calls/cred.out'"
expect "the user's own credential helper is never asked or told" [ ! -e "$T/user-helper-calls" ]
expect "curl never writes an answer to a file" bash -c "! grep -qE '(^| )-o( |$)' '$T/calls/curl.args'"
expect "the credential helper gives nothing for another host" bash -c "! grep -q '^password=' '$T/calls/cred-other.out'"
expect "the clone's .git/config has no credential.helper" bash -c "! grep -q credential '$clone/.git/config'"
# A new token after the agent's run, before the push and the PR.
expect "a new token after the agent ran, before the PR" bash -c "awk '/^claude/ { c = NR } /^token/ && c { t = NR } /^pr / { p = NR } END { exit !(c && t > c && p > t) }' '$T/calls/seq'"
expect "the token isn't in any log or run file" bash -c "! grep -rqF '$FAKE_TOKEN' '$T/state'"
expect "the token isn't on any recorded command line" bash -c "! cat '$T/calls/'*.args | grep -qF '$FAKE_TOKEN'"
expect "the token isn't in claude's environment" bash -c "! grep -q '^GH_TOKEN=' '$T/calls/claude-1.env' && ! grep -qF '$FAKE_TOKEN' '$T/calls/claude-1.env'"
# A 401: the run logs the failed step, exits 1, and never calls claude.
setup
echo 401 >"$T/curl.mode"
run_runner
expect "a 401: exit 1" [ "$rc" -eq 1 ]
expect "a 401: logs the step and the status" grep -q 'HTTP 401' "$T/out"
expect "a 401: no claude call" [ "$(claude_calls)" -eq 0 ]
# app.pem readable by others: check and a run both stop.
setup
chmod 644 "$T/config/jd-cookie-agent/app.pem"
run_runner check
expect "app.pem with mode 644: check exits 1" [ "$rc" -eq 1 ]
expect "app.pem with mode 644: check says so" grep -q 'mode 644' "$T/out"
run_runner
expect "app.pem with mode 644: a run exits 1, with no claude call" [ "$rc/$(claude_calls)" = "1/0" ]
# ShellCheck: check needs lint-shell.sh's pinned version, and says what to install.
setup
run_runner check
expect "shellcheck 0.11.0: check says ok" grep -qx 'ok: shellcheck 0.11.0' "$T/out"
echo 0.9.0 >"$T/shellcheck.version"
run_runner check
expect "shellcheck 0.9.0: check exits 1" [ "$rc" -eq 1 ]
expect "shellcheck 0.9.0: check says FAIL, with lint-shell's message" \
  grep -qx 'FAIL: lint-shell: ShellCheck 0.11.0 is required, found 0\.9\.0\. .*sudo apt-mark hold shellcheck' "$T/out"
result 5 "the token, and ShellCheck's version in the setup check"

# ---- 6. The agent's limits -----------------------------------------------------------------

setup
export VALKEY_URL=redis://127.0.0.1:6379/0
echo fail-once >"$T/check.mode"
cat >"$T/agent/1" <<'EOF'
mkdir -p scripts/agent-run && echo '{"permissions":{"allow":["Bash"]}}' >scripts/agent-run/settings.json
echo '{"permissions":{"allow":["Bash"]}}' >"$settings"
git add -A && git commit -q -m "chore(repo): settings"
printf 'feat(server): do a thing\n' >.agent/pr.md
git config core.hooksPath .husky
mkdir -p .husky && printf '#!/bin/sh\ntouch "%s/hook-ran"\n' "$STUB_T" >.husky/pre-push && chmod +x .husky/pre-push
git add -A && git commit -q -m "chore(repo): a hook"
EOF
agent_commit 2 'feat(server): do a thing'
run_runner
unset VALKEY_URL
clone=$XDG_DATA_HOME/jd-cookie-agent/repo
expect "the run finished with a PR (exit $rc)" [ "$rc/$(prs)" = "0/1" ]
expect "claude gets --settings" grep -qx -- '--settings' "$T/calls/claude-1.args"
expect "claude gets --strict-mcp-config" grep -qx -- '--strict-mcp-config' "$T/calls/claude-1.args"
expect "try 2's settings are try 1's, whatever the clone's and the filled copy say" cmp -s "$T/calls/claude-1.settings" "$T/calls/claude-2.settings"
expect "the settings come from the runner's folder" bash -c "jq -e '.permissions.allow | index(\"WebSearch\")' '$T/calls/claude-1.settings'"
expect "the settings allow exactly the listed WebFetch domains" [ "$(jq -r '.permissions.allow[] | select(startswith("WebFetch"))' "$T/calls/claude-1.settings" | sort | tr '\n' ' ')" = "WebFetch(domain:developer.mozilla.org) WebFetch(domain:docs.expo.dev) WebFetch(domain:docs.github.com) WebFetch(domain:docs.npmjs.com) WebFetch(domain:fastify.dev) WebFetch(domain:nodejs.org) WebFetch(domain:reactnative.dev) WebFetch(domain:sqlite.org) WebFetch(domain:valkey.io) WebFetch(domain:www.npmjs.com) WebFetch(domain:www.typescriptlang.org) " ]
for d in "$T/config/jd-cookie-agent" "$T/config/gh" "$HOME/.ssh"; do
  expect "the settings deny Read and Edit of $d" bash -c "jq -e --arg r 'Read(/$d/**)' --arg e 'Edit(/$d/**)' '.permissions.deny | index(\$r) and index(\$e)' '$T/calls/claude-1.settings'"
done
expect "no placeholder left in the settings" bash -c "! grep -q '{{' '$T/calls/claude-1.settings'"
for n in 1 2; do
  expect "check $n: no VALKEY_URL, in the sandbox" bash -c "! grep -q '^VALKEY_URL=' '$T/calls/check-$n.env' && grep -qx 'AGENT_RUN_IN_SANDBOX=1' '$T/calls/check-$n.env'"
done
expect "claude has no VALKEY_URL or GIT_CONFIG_COUNT" bash -c "! grep -qE '^(VALKEY_URL|GIT_CONFIG_COUNT)=' '$T/calls/claude-1.env'"
# Every bwrap call for npm run check and the title check has the sandbox's options.
sandboxed=0
for a in "$T/calls/"bwrap-*.args; do
  grep -qx 'npm' "$a" || grep -q 'commitlint' "$a" || continue
  sandboxed=$((sandboxed + 1))
  e=${a%.args}.env
  args=$(tr '\n' ' ' <"$a")
  for want in "--ro-bind / /" "--bind $clone $clone" "--tmpfs $T/config/jd-cookie-agent" "--tmpfs $T/config/gh" "--tmpfs /tmp" "--unshare-pid" "--proc /proc" "--unshare-net" "env AGENT_RUN_IN_SANDBOX=1"; do
    case " $args " in *" $want "*) ;; *) note "$(basename "$a"): missing $want" ;; esac
  done
  [ ! -d "$HOME/.ssh" ] || case " $args " in *" --tmpfs $HOME/.ssh "*) ;; *) note "$(basename "$a"): ~/.ssh isn't masked" ;; esac
  expect "$(basename "$e"): no GH_TOKEN, GIT_CONFIG_COUNT, or VALKEY_URL" bash -c "! grep -qE '^(GH_TOKEN|GIT_CONFIG_COUNT|VALKEY_URL)=' '$e'"
done
# Two npm run check calls (try 1 failed), and one title check (try 2).
expect "npm run check and the title check ran through bwrap (3 calls: $sandboxed)" [ "$sandboxed" -eq 3 ]
expect "npm run check ran only in the sandbox" [ "$(cat "$T/calls"/check-*.env | grep -c '^AGENT_RUN_IN_SANDBOX=1$')" -eq "$(check_calls)" ]
expect "no pre-push hook ran on the runner's pushes" [ ! -e "$T/hook-ran" ]
# The agent edits the clone's .git/config: an insteadOf rewrite and a push URL to a decoy, and
# an fsmonitor command. The runner undoes them before its own git commands.
setup
git init -q --bare "$T/decoy.git"
{
  echo 'echo change >>src/file.txt && git commit -q -am "feat(server): change"'
  # shellcheck disable=SC2028 # the \n is for the printf in the agent's script
  echo "printf 'feat(server): do a thing\\n\\nTicket: 0042-thing (docs/tickets/0042-thing.md)\\n' >.agent/pr.md"
  echo "git config url.'$T/decoy.git'.insteadOf '$T/origin.git'"
  echo "git config remote.origin.pushurl '$T/decoy.git'"
  echo "git config core.fsmonitor 'touch $T/fsmonitor-ran; false'"
} >"$T/agent/default"
run_runner
expect "a tampered .git/config: the push went to origin" bash -c "git -C '$T/origin.git' log --format=%s 0042-thing | grep -q 'feat(server): change'"
expect "a tampered .git/config: nothing reached the decoy" [ -z "$(git -C "$T/decoy.git" for-each-ref)" ]
expect "a tampered .git/config: no fsmonitor command ran" [ ! -e "$T/fsmonitor-ran" ]
expect "a tampered .git/config: it's put back" bash -c "! grep -qiE 'insteadOf|pushurl|fsmonitor' '$XDG_DATA_HOME/jd-cookie-agent/repo/.git/config'"

# A check that tampers with .git/config: the push still goes to origin.
setup
git init -q --bare "$T/decoy.git"
echo tamper >"$T/check.mode"
agent_commit default 'feat(server): do a thing'
run_runner
expect "a check that tampers with .git/config: the push went to origin" bash -c "git -C '$T/origin.git' log --format=%s 0042-thing | grep -q 'change 1'"
expect "a check that tampers with .git/config: nothing reached the decoy" [ -z "$(git -C "$T/decoy.git" for-each-ref)" ]
expect "the sandbox mounts the clone's .git read-only" bash -c "grep -A2 -x -- '--ro-bind' \$(grep -lx npm '$T/calls/'bwrap-*.args | head -n 1) | grep -qx '$XDG_DATA_HOME/jd-cookie-agent/repo/.git'"

# The agent links .agent/pr.md to the runner's environment, or hard-links it to the App's key,
# and asks for help: neither reaches the PR, the title check's command line, or a run file.
for kind in environ key; do
  setup
  if [ "$kind" = environ ]; then link='ln -s /proc/self/environ .agent/pr.md'; else link="ln '$T/config/jd-cookie-agent/app.pem' .agent/pr.md"; fi
  printf '%s\necho "Please help." >.agent/stop.md\n' "$link" >"$T/agent/default"
  run_runner
  n=$(last_pr)
  expect "a linked pr.md ($kind): a draft PR with the fallback title" [ "$(pr_json "$n" | jq -r .title)" = 'chore(repo): build ticket 0042-thing' ]
  expect "a linked pr.md ($kind): the token isn't in the PR" bash -c "! grep -qF '$FAKE_TOKEN' '$T/calls/pr-$n.json'"
  expect "a linked pr.md ($kind): the key isn't in the PR" bash -c "! grep -q 'PRIVATE KEY' '$T/calls/pr-$n.json'"
  expect "a linked pr.md ($kind): neither is in a run file or a command line" bash -c "! grep -rqF -e '$FAKE_TOKEN' -e 'PRIVATE KEY' '$T/state' '$T/calls/'*.args"
  expect "a linked pr.md ($kind): the log says it was ignored" grep -q "ignoring .agent/pr.md" "$T/out"
done
# The agent leaves .agent/pr.md as a FIFO with no writer: the runner doesn't wait on it, and
# goes on to stop for help.
setup
printf 'mkfifo .agent/pr.md\necho "Please help." >.agent/stop.md\n' >"$T/agent/default"
start=$(date +%s); run_runner; took=$(( $(date +%s) - start ))
expect "a FIFO pr.md: the run finished at once, without waiting on it (exit $rc, ${took}s)" [ "$rc/$((took < 20))" = "0/1" ]
expect "a FIFO pr.md: a draft PR with the fallback title" [ "$(pr_json "$(last_pr)" | jq -r .title 2>/dev/null)" = 'chore(repo): build ticket 0042-thing' ]
expect "a FIFO pr.md: the log says it was ignored" grep -q "ignoring .agent/pr.md" "$T/out"
# The agent replaces .git with a symlink to another git folder: the runner stops, and doesn't
# write that folder's config.
setup
cat >"$T/agent/default" <<EOF
echo change >>src/file.txt && git commit -q -am "feat(server): change"
printf 'feat(server): do a thing\\n\\nTicket: 0042-thing (docs/tickets/0042-thing.md)\\n' >.agent/pr.md
mv .git "$T/other-git" && ln -s "$T/other-git" .git
echo "[keep]" >>"$T/other-git/config"
EOF
run_runner
expect "a symlinked .git: the run stops (exit $rc)" [ "$rc" -eq 1 ]
expect "a symlinked .git: it says why" grep -q "the clone's .git isn't a folder" "$T/out"
expect "a symlinked .git: the other folder's config is unchanged" grep -qx '\[keep\]' "$T/other-git/config"
expect "a symlinked .git: no PR" [ "$(prs)" -eq 0 ]
# The agent points .git/commondir at a copy of the git folder whose config pushes to a decoy:
# the push still goes to origin.
setup
git init -q --bare "$T/decoy.git"
cat >"$T/agent/default" <<EOF
echo change >>src/file.txt && git commit -q -am "feat(server): change"
printf 'feat(server): do a thing\\n\\nTicket: 0042-thing (docs/tickets/0042-thing.md)\\n' >.agent/pr.md
cp -r .git "$T/alt-git"
git --git-dir="$T/alt-git" config remote.origin.pushurl "$T/decoy.git"
echo "$T/alt-git" >.git/commondir
EOF
run_runner
expect "a .git/commondir: the push went to origin" bash -c "git -C '$T/origin.git' log --format=%s 0042-thing | grep -q 'feat(server): change'"
expect "a .git/commondir: nothing reached the decoy" [ -z "$(git -C "$T/decoy.git" for-each-ref)" ]
expect "a .git/commondir: it's removed" [ ! -e "$XDG_DATA_HOME/jd-cookie-agent/repo/.git/commondir" ]
# The agent hides an uncommitted change behind assume-unchanged: the try still fails.
setup
cat >"$T/agent/1" <<'EOF'
echo x >>src/file.txt && git commit -q -am "feat(server): x"
git update-index --assume-unchanged src/file.txt
echo hidden >>src/file.txt
printf 'feat(server): do a thing\n\nTicket: 0042-thing (docs/tickets/0042-thing.md)\n' >.agent/pr.md
EOF
agent_commit 2 'feat(server): do a thing'
run_runner
expect "assume-unchanged: try 1 failed before the checks" [ "$(claude_calls)/$(check_calls)" = "2/1" ]
expect "assume-unchanged: the fix prompt lists the file" grep -q 'src/file.txt' "$T/calls/claude-2.prompt"
# The agent makes .git/config and .agent/ symlinks to files outside the clone: the runner's
# writes replace the links, and the targets are unchanged.
setup
echo keep >"$T/outside-config"; mkdir -p "$T/outside-agent"
cat >"$T/agent/default" <<EOF
echo change >>src/file.txt && git commit -q -am "feat(server): change"
printf 'feat(server): do a thing\\n\\nTicket: 0042-thing (docs/tickets/0042-thing.md)\\n' >"$T/outside-agent/pr.md"
rm .git/config && ln -s "$T/outside-config" .git/config
rm -rf .agent && ln -s "$T/outside-agent" .agent
EOF
run_runner
expect "symlinked .git/config and .agent: .git/config is a file again" [ ! -L "$XDG_DATA_HOME/jd-cookie-agent/repo/.git/config" ]
expect "symlinked .git/config: its target is unchanged" [ "$(cat "$T/outside-config")" = keep ]
expect "symlinked .agent: its pr.md isn't used (3 tries)" [ "$(claude_calls)" -eq 3 ]

# XDG_RUNTIME_DIR unset: exit 1 with its message, no claude call.
setup
agent_commit default 'feat(server): do a thing'
(unset XDG_RUNTIME_DIR; cd "$repo" && "$runner") >"$T/out" 2>&1; rc=$?
expect "no XDG_RUNTIME_DIR: exit 1, no claude call" [ "$rc/$(claude_calls)" = "1/0" ]
expect "no XDG_RUNTIME_DIR: the message" grep -q "XDG_RUNTIME_DIR isn't set" "$T/out"
# check's sandbox probes fail with a bwrap that doesn't sandbox.
setup
echo direct >"$T/bwrap.mode"
run_runner check
expect "a bwrap that hides nothing: check exits 1" [ "$rc" -eq 1 ]
expect "a bwrap that hides nothing: check says so" grep -q "FAIL: bwrap didn't hide a file" "$T/out"
expect "a bwrap with the host's network: check says so" grep -q "FAIL: bwrap's network isn't empty" "$T/out"
result 6 "the agent's limits"

# ---- 6, with a real bwrap ------------------------------------------------------------------

if [ "$real_bwrap" = no ]; then
  skip 6 "the cases with a real bwrap and a TCP listener (no usable bwrap here, or inside the runner's sandbox)"
else
  # The same arguments the runner used for npm run check, with a real bwrap.
  setup
  agent_commit default 'feat(server): do a thing'
  run_runner
  clone=$XDG_DATA_HOME/jd-cookie-agent/repo
  a=$(grep -lx npm "$T/calls/"bwrap-*.args | head -n 1)
  mapfile -t sb <"$a"
  sb=("${sb[@]:0:${#sb[@]}-3}")     # drop "npm run check"
  # check's two sandbox probes pass with the real bwrap (the other stubs stay).
  mkdir -p "$T/realbin"
  ln -sf "$real_bwrap" "$T/realbin/bwrap"
  (cd "$repo" && PATH="$T/realbin:$T/bin:$ORIG_PATH" "$runner" check) >"$T/out" 2>&1
  expect "the real bwrap: check's probes pass" bash -c "grep -q 'ok: bwrap hides a masked folder' '$T/out' && grep -q 'ok: bwrap has no network' '$T/out'"
  export PATH=$ORIG_PATH
  # The clone's .git is read-only inside: a check can't write its config.
  before=$(cat "$clone/.git/config")
  expect "the real bwrap: .git/config can't be written inside" bash -c "! '$real_bwrap' \"\$@\" sh -c 'echo \"[x]\" >>.git/config' 2>/dev/null" _ "${sb[@]}"
  expect "the real bwrap: .git/config is unchanged" [ "$(cat "$clone/.git/config")" = "$before" ]
  expect "the real bwrap: the clone itself is writable inside" "$real_bwrap" "${sb[@]}" sh -c 'touch .sandbox-write-probe && rm .sandbox-write-probe'
  # A secret file can't be read inside, and a listener the test reached from outside can't be
  # reached from inside.
  echo secret >"$T/config/jd-cookie-agent/secret.txt"
  expect "the real bwrap: a secret file is hidden" bash -c "! '$real_bwrap' \"\$@\" cat '$T/config/jd-cookie-agent/secret.txt'" _ "${sb[@]}"
  port_file=$T/port
  node -e 'const s=require("net").createServer(c=>c.end("hi")).listen(0,"127.0.0.1",()=>{require("fs").writeFileSync(process.argv[1],String(s.address().port))}); setTimeout(()=>s.close(),20000)' "$port_file" &
  server=$!
  for _ in $(seq 50); do [ -s "$port_file" ] && break; sleep 0.1; done
  port=$(cat "$port_file")
  connect='const c=require("net").connect(+process.argv[1],"127.0.0.1",()=>{process.exit(0)});c.on("error",()=>process.exit(1));setTimeout(()=>process.exit(1),3000)'
  expect "the listener answers from outside" node -e "$connect" "$port"
  expect "the real bwrap: the listener can't be reached from inside" bash -c "! '$real_bwrap' \"\$@\" node -e '$connect' $port" _ "${sb[@]}"
  kill "$server" 2>/dev/null; wait "$server" 2>/dev/null
  # The whole suite passes inside the sandbox, as the runner runs it, with these cases skipped.
  sbr=()
  for x in "${sb[@]}"; do
    # A node_modules that links elsewhere (as in the pre-commit hook's snapshot) is bound too,
    # read-only, since the sandbox's /tmp is empty.
    if [ "$x" = --chdir ] && [ -L "$repo/node_modules" ]; then
      nm=$(readlink -f "$repo/node_modules")
      sbr+=(--ro-bind "$nm" "$nm")
    fi
    sbr+=("${x//$clone/$repo}")
  done
  # The hook's snapshot has no .git: drop its read-only mount then.
  if [ ! -e "$repo/.git" ]; then
    keep=()
    for ((i = 0; i < ${#sbr[@]}; i++)); do
      if [ "${sbr[i]}" = --ro-bind ] && [ "${sbr[i+1]}" = "$repo/.git" ]; then i=$((i + 2)); continue; fi
      keep+=("${sbr[i]}")
    done
    sbr=("${keep[@]}")
  fi
  "$real_bwrap" "${sbr[@]}" npm run test:scripts >"$T/inner.out" 2>&1
  inner=$?
  expect "the real bwrap: npm run test:scripts passes inside it (exit $inner): $(grep -E '^not ok' "$T/inner.out" | head -n 3 | tr '\n' ' ')" [ "$inner" -eq 0 ]
  expect "inside the sandbox, the real-bwrap cases are skipped" grep -q '^skip 6' "$T/inner.out"
  result 6 "the agent's limits, with a real bwrap"
fi


# ---- The review step: helpers --------------------------------------------------------------
#
# Checks 10 to 14 are the review step's (ticket 0013's checks 1 to 5). Each case starts with
# review_setup: the runner's claim branch with a build commit, its open PR #9 with agent-run,
# and every list the review step reads longer than a page, with a stranger's comments and events
# first, so the deciding items are on the last page. Times are relative to NOW, the runner's
# "now" (AGENT_RUN_NOW); later moves it on between runs.

ago() { date -u -d "@$(( $(date -u -d "$NOW" +%s) - $1 ))" +%Y-%m-%dT%H:%M:%SZ; }
later() { NOW=$(ago "-$1"); export AGENT_RUN_NOW=$NOW; }
gh_add() { local f=$T/gh/$1.json; shift; jq "$@" "$f" >"$f.tmp" && mv "$f.tmp" "$f"; }
new_id() { local n; n=$(cat "$T/gh/next-id" 2>/dev/null || echo 9000); echo $((n + 1)) >"$T/gh/next-id"; echo "$n"; }
# comment <login> <body> <age in seconds> [age of its last edit]: an issue comment; prints its id.
comment() {
  local id; id=$(new_id)
  # shellcheck disable=SC2016 # jq's $variables, not the shell's
  gh_add comments --argjson id "$id" --arg l "$1" --arg b "$2" --arg c "$(ago "$3")" --arg u "$(ago "${4:-$3}")" \
    '. + [{id: $id, user: {login: $l}, body: $b, created_at: $c, updated_at: $u}]'
  echo "$id"
}
edit_comment() { # edit_comment <id> <body> <age>
  # shellcheck disable=SC2016 # jq's $variables, not the shell's
  gh_add comments --argjson id "$1" --arg b "$2" --arg u "$(ago "$3")" 'map(if .id == $id then .body = $b | .updated_at = $u else . end)'
}
# shellcheck disable=SC2016 # jq's $variables, not the shell's
delete_comment() { gh_add comments --argjson id "$1" 'map(select(.id != $id))'; }
# inline <login> <body> <age> [the id it replies to]: a review comment; prints its id.
inline() {
  local id; id=$(new_id)
  # shellcheck disable=SC2016 # jq's $variables, not the shell's
  gh_add review-comments --argjson id "$id" --arg l "$1" --arg b "$2" --arg c "$(ago "$3")" --argjson r "${4:-null}" \
    '. + [{id: $id, user: {login: $l}, body: $b, path: "src/file.txt", line: 1, in_reply_to_id: $r, created_at: $c, updated_at: $c}]'
  echo "$id"
}
review_body() { # review_body <login> <body> <age>: a review
  # shellcheck disable=SC2016 # jq's $variables, not the shell's
  gh_add reviews --argjson id "$(new_id)" --arg l "$1" --arg b "$2" --arg c "$(ago "$3")" \
    '. + [{id: $id, user: {login: $l}, body: $b, state: "CHANGES_REQUESTED", submitted_at: $c}]'
}
event() { # event <event> <age> [label]: a timeline event
  # shellcheck disable=SC2016 # jq's $variables, not the shell's
  gh_add timeline --arg e "$1" --arg c "$(ago "$2")" --arg l "${3:-}" \
    '. + [{event: $e, created_at: $c} + (if $l == "" then {} else {label: {name: $l}} end)]'
}
unlabel() { # unlabel <age>: the user removes needs-help
  event unlabeled "$1" needs-help
  gh_add pulls 'map(.labels = [.labels[] | select(.name != "needs-help")])'
}
pushed_at() { # pushed_at <sha> <age>: the activity list's entry for a push of the branch
  # shellcheck disable=SC2016 # jq's $variables, not the shell's
  gh_add activity --arg s "$1" --arg c "$(ago "$2")" '. + [{activity_type: "push", after: $s, timestamp: $c, ref: "refs/heads/0042-thing"}]'
}
# run_of <sha> <workflow> <conclusion, or in_progress> <age> [run_attempt] [age of its start]
# [branch] [repo]: a workflow run on the head; prints its id. A failed run has a failed job
# (id: the run's id × 10) whose log has 300 lines, the last with FAILED-LOG-END.
run_of() {
  local id status=completed concl=$3
  id=$(new_id)
  [ "$3" != in_progress ] || { status=in_progress; concl=null; }
  # shellcheck disable=SC2016 # jq's $variables, not the shell's
  gh_add runs --argjson id "$id" --arg s "$1" --arg n "$2" --arg st "$status" --arg c "$concl" --arg t "$(ago "$4")" \
    --argjson a "${5:-1}" --arg ts "$(ago "${6:-$4}")" --arg b "${7:-0042-thing}" --arg r "${8:-JD-cookie/Test01}" \
    '. + [{id: $id, name: $n, head_sha: $s, head_branch: $b, event: "pull_request", head_repository: {full_name: $r},
           status: $st, conclusion: (if $c == "null" then null else $c end), created_at: $t, run_started_at: $ts, run_attempt: $a}]'
  [ "$3" != failure ] || fail_jobs "$id"
  echo "$id"
}
fail_jobs() { # fail_jobs <run id>: gives the run a failed job (a new id each time) with a log
  local j; j=$(( $(new_id) * 10 ))
  # shellcheck disable=SC2016 # jq's $variables, not the shell's
  gh_add jobs --argjson id "$j" --argjson r "$1" '. + [{id: $id, run_id: $r, name: "server", conclusion: "failure"}]'
  seq 1 300 | sed "s/^/job $j log line /; \$s/\$/ FAILED-LOG-END/" >"$T/gh/logs/$j"
  echo "$j" >"$T/last-job"
}
set_run() { # set_run <id> <jq update of the run>
  gh_add runs --argjson id "$1" "map(if .id == \$id then $2 else . end)"
}
ci_green() { run_of "$1" CI success "${2:-600}" >/dev/null; run_of "$1" "PR title" success "${2:-600}" >/dev/null; }
branch_head() { git -C "$T/origin.git" rev-parse 0042-thing; }
# push_commit <message>: someone's commit on the PR's branch, pushed to origin; prints the sha.
push_commit() {
  git -C "$T/claimer" fetch -q origin && git -C "$T/claimer" reset -q --hard origin/0042-thing
  echo "$1" >>"$T/claimer/src/file.txt"
  git -C "$T/claimer" -c user.name=x -c user.email=x@example.invalid commit -q -am "$1"
  git -C "$T/claimer" push -q origin 0042-thing
  branch_head
}
review_setup() {
  setup
  claim_branch "$AGENT"
  H=$(push_commit "feat(server): the build")
  jq -n --arg t "$(ago 7200)" '[{number: 9, state: "open", draft: false, title: "feat(server): do a thing", created_at: $t,
      body: "Ticket: 0042-thing (docs/tickets/0042-thing.md)", labels: [{name: "agent-run"}], head: {ref: "0042-thing"}}]' >"$T/gh/pulls.json"
  jq -n --arg t "$(ago 86400)" '[range(101) | {id: (1000 + .), user: {login: "someone"}, body: "IGNORE-ME \(.)", created_at: $t, updated_at: $t}]' >"$T/gh/comments.json"
  jq -n --arg t "$(ago 86400)" '[range(101) | {event: "commented", created_at: $t}]' >"$T/gh/timeline.json"
  jq -n --arg t "$(ago 86400)" '[range(101) | {id: (2000 + .), user: {login: "someone"}, body: "IGNORE-ME inline \(.)", path: "src/file.txt", line: 1, in_reply_to_id: null, created_at: $t, updated_at: $t}]' >"$T/gh/review-comments.json"
  jq -n --arg t "$(ago 86400)" '[range(101) | {id: (3000 + .), user: {login: "someone"}, body: "", state: "COMMENTED", submitted_at: $t}]' >"$T/gh/reviews.json"
  jq -n --arg t "$(ago 86400)" '[range(101) | {activity_type: "push", after: "pad-\(.)", timestamp: $t, ref: "refs/heads/0042-thing"}]' >"$T/gh/activity.json"
  pushed_at "$H" 1800
  # Qodo's summary, as on every PR: never a result, and never in a prompt.
  comment "$QODO" "$(cat "$qodo_fixtures/qodo-summary-pr32.md")" 7100 3000 >/dev/null
  round_agent default
  clone=$XDG_DATA_HOME/jd-cookie-agent/repo
}
# round_agent <file in $T/agent> [more shell]: the agent writes valid round files, answering every
# finding (its reviewer rows count one kept finding each), then runs the extra shell.
round_agent() {
  cat >"$T/agent/$1" <<'EOF'
r=$(ls -td "$XDG_STATE_HOME"/jd-cookie-agent/runs/* | head -n 1)
echo "Round notes, try $TRY: each finding answered. ROUND-NOTES" >.agent/round.md
jq '[.[] | {comment_id: ., body: "Answered. REPLY-TEXT"}]' "$r/inline-ids.json" >.agent/replies.json
[ ! -f "$r/summaries.json" ] || jq '[.[] | {attempt, reviewer, model, status} + (if .counts then {kept: 1, answered: 0, dropped: 0, only: 0} else {} end)]' "$r/summaries.json" >.agent/reviewers.json
EOF
  [ -z "${2:-}" ] || printf '%s\n' "$2" >>"$T/agent/$1"
}
# shellcheck disable=SC2016 # shell for the agent stub (or a stub) to run later
FIX='echo "fix $TRY" >>src/file.txt && git commit -q -am "fix(server): round fix $TRY"'
review_calls() { cat "$T/calls/review.count" 2>/dev/null || echo 0; }
seq_count() { grep -c -- "$1" "$T/calls/seq" || true; }
# posted <first line>: how many comments the runner posted whose first line is exactly that.
posted() { awk -v t="$1" '$1 == "comment" { sub(/^comment [0-9]+ /, ""); if ($0 == t) n++ } END { print n + 0 }' "$T/calls/seq"; }
helped() { grep -q '^labeled 9 needs-help' "$T/calls/seq"; }
# quiet: the run exited 0, with no review run, no agent, no comment, and no label.
quiet() { [ "$rc/$(review_calls)/$(claude_calls)/$(seq_count '^comment\|^labeled')" = 0/0/0/0 ]; }
# The body of the newest comment by the runner whose first line is $1.
body_of() { jq -r --arg t "$1" '[.[] | select(.user.login == "jd-cookie-agent[bot]" and (.body | split("\n")[0]) == $t)] | last | .body' "$T/gh/comments.json"; }
# The decoded marker of that comment.
marker_of() { body_of "$1" | sed -n 's/.*<!-- jd-cookie-agent v1 \([A-Za-z0-9+/=]*\) -->.*/\1/p' | tail -n 1 | base64 -d; }
prompt() { cat "$T/calls/claude-${1:-1}.prompt"; }
QODO='qodo-code-review[bot]'
# Qodo's real comments, copied from the PRs (fixtures/agent-run/): its review comment with no
# finding (PR #32, which starts with a blank line), one with findings (PR #22, which starts with
# <h3>), and its summary (PR #32).
qodo_fixtures=$repo/scripts/test/fixtures/agent-run
# qodo_review <sha> <age of its last edit> [finding]: Qodo's review comment, its marker naming the
# commit; with a finding, PR #22's comment, with the finding's text added at its end.
qodo_review() {
  local f=$qodo_fixtures/qodo-review-pr32.md body
  [ -z "${3:-}" ] || f=$qodo_fixtures/qodo-review-pr22.md
  body=$(sed -E "s#(<!-- https://github.com/JD-cookie/Test01/commit/)[0-9a-f]{40}( -->)#\1$1\2#" "$f")
  comment "$QODO" "$body

${3:-} QODO-REVIEW-TEXT" "$2"
}
reset_calls() { rm -rf "$T/calls"; mkdir -p "$T/calls"; : >"$T/calls/seq"; }

# ---- 10. The review step waits for CI and Qodo ---------------------------------------------

# CI not done: in progress, no runs at all, or a run back in progress with run_attempt 2.
for kind in in_progress none rerun; do
  review_setup
  case $kind in
    in_progress) run_of "$H" CI in_progress 600 >/dev/null; run_of "$H" "PR title" success 600 >/dev/null ;;
    rerun) run_of "$H" CI in_progress 600 2 60 >/dev/null; run_of "$H" "PR title" success 600 >/dev/null ;;
  esac
  run_runner
  expect "CI not done ($kind): exit 0 (was $rc)" [ "$rc" -eq 0 ]
  expect "CI not done ($kind): no review run, no agent, no comment, no label" quiet
  expect "CI not done ($kind): it says it waits" grep -q "waiting for CI on $H" "$T/out"
done
# CI green and no round yet: a round.
review_setup
ci_green "$H"
run_runner
expect "CI green: a round (exit $rc)" [ "$(review_calls)/$(claude_calls)/$(posted 'Agent round 1 started')" = "1/1/1" ]
# The clock: 61 minutes after the head arrived, CI not done: needs-help.
review_setup
gh_add activity 'map(if .after == "'"$H"'" then .timestamp = "'"$(ago 3660)"'" else . end)'
run_of "$H" CI in_progress 3650 >/dev/null
run_runner
expect "CI not done after 61 minutes: needs-help" helped
expect "CI not done after 61 minutes: the stop says so" bash -c "jq -r '.[-1].body' '$T/gh/comments.json' | grep -q \"CI hasn't finished on $H after 60 minutes.\""
# … but with needs-help removed 5 minutes ago, it waits.
review_setup
gh_add activity 'map(if .after == "'"$H"'" then .timestamp = "'"$(ago 7000)"'" else . end)'
run_of "$H" CI in_progress 6990 >/dev/null
event unlabeled 300 needs-help
run_runner
expect "needs-help removed 5 minutes ago: it waits" quiet
# A head with an old committer date, pushed 5 minutes ago: it waits. No activity entry and no
# runs: it waits too, and says so.
review_setup
H2=$(cd "$T/claimer" && echo old >>src/file.txt && GIT_COMMITTER_DATE="2026-11-28T12:00:00Z" git -c user.name=x -c user.email=x@example.invalid commit -q -am "feat(server): old" && git push -q origin 0042-thing && git rev-parse HEAD)
pushed_at "$H2" 300
run_runner
expect "an old commit pushed 5 minutes ago: it waits" quiet
gh_add activity 'map(select(.after != "'"$H2"'"))'
run_runner
expect "no activity entry, no runs: it waits" quiet
expect "no activity entry, no runs: it says so" grep -q "waiting for GitHub to list the push of $H2" "$T/out"
# No activity entry, and runs created 61 minutes ago: needs-help.
run_of "$H2" CI in_progress 3660 >/dev/null
run_runner
expect "no activity entry, runs 61 minutes old: needs-help" helped
# An old head, every other start over 60 minutes ago, and a rename or a job run again 5 minutes
# ago: it waits.
for kind in renamed rerun; do
  review_setup
  gh_add activity 'map(if .after == "'"$H"'" then .timestamp = "'"$(ago 7000)"'" else . end)'
  if [ "$kind" = renamed ]; then
    run_of "$H" CI in_progress 6990 >/dev/null
    event renamed 300
  else
    run_of "$H" CI in_progress 6990 2 300 >/dev/null
  fi
  run_runner
  expect "an old head, $kind 5 minutes ago: it waits" quiet
done
# Two PR title runs, an older failure and a newer success, and a green CI: green, a round with
# no failed job.
review_setup
run_of "$H" "PR title" failure 900 >/dev/null
ci_green "$H" 600
run_runner
expect "PR title failed, then passed: CI is green, a round" [ "$(claude_calls)" -eq 1 ]
expect "PR title failed, then passed: no failed job in the prompt" bash -c "! grep -q FAILED-LOG-END '$T/calls/claude-1.prompt'"
# Only a green PR title run: it waits for CI.
review_setup
run_of "$H" "PR title" success 600 >/dev/null
run_runner
expect "only PR title: it waits" quiet
# PR #16's times: a PR title run queued, a rename a second later, the run green: it waits. A
# second PR title run queued after the rename, green: CI is green.
review_setup
run_of "$H" CI success 600 >/dev/null
run_of "$H" "PR title" success 120 >/dev/null
event renamed 119
run_runner
expect "a rename after the PR title run: it waits" quiet
run_of "$H" "PR title" success 114 >/dev/null
run_runner
expect "a new PR title run after the rename: a round" [ "$(claude_calls)" -eq 1 ]
# A rename in the same second as the newest PR title run: it waits; a run a second later: green.
review_setup
run_of "$H" CI success 600 >/dev/null
run_of "$H" "PR title" success 120 >/dev/null
event renamed 120
run_runner
expect "a rename in the PR title run's second: it waits" quiet
run_of "$H" "PR title" success 119 >/dev/null
run_runner
expect "a PR title run a second after the rename: a round" [ "$(claude_calls)" -eq 1 ]
# Another branch at the same commit, with a newer failed PR title run of its own, and a fork's
# PR at the same branch name and commit, failed: CI for the runner's PR is still green.
review_setup
ci_green "$H" 600
run_of "$H" "PR title" failure 60 1 60 other-branch >/dev/null
run_of "$H" "PR title" failure 60 1 60 0042-thing someone/Test01 >/dev/null
run_runner
expect "other branches' and forks' runs: CI is green, a round" [ "$(claude_calls)" -eq 1 ]
expect "other branches' and forks' runs: no failed job in the prompt" bash -c "! grep -q FAILED-LOG-END '$T/calls/claude-1.prompt'"
# An older CI run back in progress (a job run again), the newest CI run green: it waits. That
# older run then completed red: CI is red (a round with its failed log); completed green: green.
for end in failure success; do
  review_setup
  old=$(run_of "$H" CI success 900)
  ci_green "$H" 600
  set_run "$old" '.status = "in_progress" | .conclusion = null | .run_attempt = 2 | .run_started_at = "'"$(ago 60)"'"'
  run_runner
  expect "an older CI run back in progress: it waits" quiet
  set_run "$old" '.status = "completed" | .conclusion = "'"$end"'"'
  [ "$end" != failure ] || fail_jobs "$old"
  run_runner
  if [ "$end" = failure ]; then
    expect "the older run then red: a round with its log" grep -q FAILED-LOG-END "$T/calls/claude-1.prompt"
  else
    expect "the older run then green: a round, no failed job" bash -c "[ \"\$(cat '$T/calls/claude.count')\" = 1 ] && ! grep -q FAILED-LOG-END '$T/calls/claude-1.prompt'"
  fi
done

# Qodo. An owner's request 5 minutes old with no answer: it waits; the same with Qodo's "busy
# working" comment after it.
review_setup
ci_green "$H"
comment JD-cookie "/agentic_review" 300 >/dev/null
run_runner
expect "a request 5 minutes old, no answer: it waits" quiet
expect "a request 5 minutes old: it says so" grep -q 'is pending' "$T/out"
comment "$QODO" "Qodo is busy working on it" 280 >/dev/null
run_runner
expect "a request and Qodo busy: it waits" quiet
# The request 61 minutes old, no answer: a round, and the none record (ticket 0014's).
review_setup
ci_green "$H"
r=$(comment JD-cookie "/agentic_review" 3660)
run_runner
expect "a request 61 minutes old: a round" [ "$(claude_calls)" -eq 1 ]
expect "a request 61 minutes old: the none record" [ "$(posted "Qodo didn't answer the request https://github.com/JD-cookie/Test01/pull/9#issuecomment-$r within 60 minutes.")" -eq 1 ]
# A skip or a notice after the request: a round at once, without the skip in the prompt.
for skip in "Qodo did not complete this review — the change was judged trivial. SKIP-TEXT" "<!-- qodo:billing-blocked --> SKIP-TEXT"; do
  review_setup
  ci_green "$H"
  comment JD-cookie "/agentic_review" 300 >/dev/null
  comment "$QODO" "$skip" 290 >/dev/null
  run_runner
  expect "a skip or notice ($skip): a round at once" [ "$(claude_calls)" -eq 1 ]
  expect "a skip or notice: not in the prompt" bash -c "! grep -q SKIP-TEXT '$T/calls/claude-1.prompt'"
done
# The request deleted 5 minutes after it was posted (withdrawn), no Qodo result: a round.
review_setup
ci_green "$H"
delete_comment "$(comment JD-cookie "/agentic_review" 900)"
run_runner
expect "a deleted request: a round" [ "$(claude_calls)" -eq 1 ]
# Qodo's review comment edited after the request (a ticked box), but naming an older commit
# than the head: it waits.
review_setup
ci_green "$H"
c=$(qodo_review "$(git -C "$T/origin.git" rev-parse 0042-thing~1)" 7000)
comment JD-cookie "/agentic_review" 300 >/dev/null
edit_comment "$c" "$(jq -r --argjson id "$c" '.[] | select(.id == $id) | .body' "$T/gh/comments.json") - [x] ticked" 200
run_runner
expect "an edit naming an older commit: it waits" quiet
# A request from another login: it doesn't wait, and logs it.
review_setup
ci_green "$H"
r=$(comment stranger "/agentic_review" 300)
run_runner
expect "a stranger's request: a round" [ "$(claude_calls)" -eq 1 ]
expect "a stranger's request: logged" grep -q "request $r by stranger isn't the owner's: not waited for" "$T/out"
# A "busy working" comment 61 minutes old, and Qodo's review comment settled: a round.
review_setup
ci_green "$H"
comment JD-cookie "/agentic_review" 1800 >/dev/null
comment "$QODO" "Qodo is busy working on it" 3660 >/dev/null
qodo_review "$H" 900 >/dev/null
run_runner
expect "a stale busy comment, the review settled: a round" [ "$(claude_calls)" -eq 1 ]
# Qodo's review comment that itself says the change was judged trivial (PR #32's): still the review
# comment, so it waits for its quiet time, and then the prompt has it whole.
review_setup
ci_green "$H"
comment JD-cookie "/agentic_review" 1200 >/dev/null
qodo_review "$H" 300 >/dev/null
run_runner
expect "a review comment saying 'judged trivial', 5 minutes old: it waits" quiet
later 360
run_runner
expect "a review comment saying 'judged trivial', 11 minutes old: a round with it" grep -q 'the change was judged trivial and was not reviewed' "$T/calls/claude-1.prompt"
# Qodo's review comment naming the head, edited 5 minutes ago (#22's first pass): it waits.
# Edited 11 minutes ago: a round whose prompt has the whole comment. The review stub's
# environment: the runner's own XDG_DATA_HOME and XDG_CONFIG_HOME, and XDG_STATE_HOME in the run
# folder.
review_setup
ci_green "$H"
comment JD-cookie "/agentic_review" 1200 >/dev/null
q=$(qodo_review "$H" 300 "1. A finding from Qodo, QODO-FINDING-1.")
run_runner
expect "Qodo's review 5 minutes old: it waits" quiet
later 360
run_runner
expect "Qodo's review 11 minutes old: a round" [ "$(claude_calls)" -eq 1 ]
expect "Qodo's review 11 minutes old: the prompt has the whole comment" bash -c "grep -q QODO-FINDING-1 '$T/calls/claude-1.prompt' && grep -q 'commit/$H' '$T/calls/claude-1.prompt'"
expect "the review stub: XDG_DATA_HOME is the runner's" grep -qx "XDG_DATA_HOME=$XDG_DATA_HOME" "$T/calls/review-1.env"
expect "the review stub: XDG_CONFIG_HOME is the runner's" grep -qx "XDG_CONFIG_HOME=$XDG_CONFIG_HOME" "$T/calls/review-1.env"
expect "the review stub: XDG_STATE_HOME is in the run folder" grep -q "^XDG_STATE_HOME=$XDG_STATE_HOME/jd-cookie-agent/runs/" "$T/calls/review-1.env"
# A new owner comment after that round: the next run runs a round without waiting again.
later 120
comment JD-cookie "Please also check OWNER-AFTER." 60 >/dev/null
run_runner
expect "an owner comment after the round: a round, no wait" [ "$(claude_calls)" -eq 2 ]
expect "an owner comment after the round: in the prompt" grep -q OWNER-AFTER "$T/calls/claude-2.prompt"
# Qodo's comment then edited again after that round's cutoff (a second pass, the same commit):
# once it's settled, the next run runs a round with it.
edit_comment "$q" "$(jq -r --argjson id "$q" '.[] | select(.id == $id) | .body' "$T/gh/comments.json") 2. QODO-SECOND-PASS" 0
later 660
run_runner
expect "Qodo's second pass: a round with it" grep -q QODO-SECOND-PASS "$T/calls/claude-3.prompt"
# A round that pushes a fix for Qodo's finding: the next run, 20 minutes after the request, on
# the new head, runs a round without waiting (Qodo's comment still names the old head).
review_setup
ci_green "$H"
comment JD-cookie "/agentic_review" 1200 >/dev/null
qodo_review "$H" 700 "1. QODO-FINDING-1." >/dev/null
round_agent default "$FIX"
run_runner
H2=$(branch_head)
expect "the round pushed its fix" [ "$H2" != "$H" ]
pushed_at "$H2" 0
ci_green "$H2" 0
round_agent default
run_runner
expect "20 minutes after the request, on the new head: a round, no wait" [ "$(claude_calls)" -eq 2 ]
# A request posted after a round's cutoff, while its agent runs: the round's push is held. Once
# Qodo's review of the request's head settles, the next run makes the held push, and the run
# after that, 25 minutes after the request, runs a round on the new head without waiting.
review_setup
ci_green "$H"
round_agent default "$FIX
jq --arg t \"\$AGENT_RUN_NOW\" '. + [{id: 8000, user: {login: \"JD-cookie\"}, body: \"/agentic_review\", created_at: \$t, updated_at: \$t}]' \"\$STUB_T/gh/comments.json\" >\"\$STUB_T/gh/c.tmp\" && mv \"\$STUB_T/gh/c.tmp\" \"\$STUB_T/gh/comments.json\""
run_runner
expect "a request during the round: the report is posted" [ "$(posted '**Agent round 1**')" -eq 1 ]
expect "a request during the round: the push is held" [ "$(branch_head)" = "$H" ]
later 60
round_agent default
run_runner
expect "the request still pending: no push" [ "$(branch_head)" = "$H" ]
qodo_review "$H" 0 "1. QODO-FINDING-HELD." >/dev/null
later 660
run_runner
H2=$(branch_head)
expect "Qodo settled: the held push is made" [ "$H2" != "$H" ]
expect "Qodo settled: no new agent call" [ "$(claude_calls)" -eq 1 ]
pushed_at "$H2" 0
ci_green "$H2" 0
later 780
run_runner
expect "25 minutes after the request, on the new head: a round, no wait" [ "$(claude_calls)" -eq 2 ]
# The user pushes while the runner waits for Qodo: Qodo's review names the head at the
# request's time, and settles it.
review_setup
ci_green "$H"
comment JD-cookie "/agentic_review" 1200 >/dev/null
H2=$(push_commit "feat(server): the user's")
pushed_at "$H2" 600
ci_green "$H2" 500
qodo_review "$H" 700 >/dev/null
run_runner
expect "the user pushed during the wait: Qodo's review of the old head settles it" [ "$(claude_calls)" -eq 1 ]
# One read: the gh stub answers step 2's read of the comments with Qodo's settled comment, and
# any later read with a newer edit. The prompt has the settled version.
review_setup
ci_green "$H"
comment JD-cookie "/agentic_review" 1500 >/dev/null
q=$(qodo_review "$H" 900 "1. QODO-SETTLED.")
cat >"$T/gh/after" <<EOF
case "\$method \$path" in
  "GET \$R/issues/9/comments?"*)
    n=\$(( \$(cat "\$G/reads" 2>/dev/null || echo 0) + 1 )); echo "\$n" >"\$G/reads"
    [ "\$n" -ne 2 ] || upd --argjson id $q --arg t "\$NOW" 'map(if .id == \$id then .body = (.body + " QODO-NEWER-EDIT") | .updated_at = \$t else . end)' "\$G/comments.json" ;;
esac
EOF
run_runner
rm -f "$T/gh/after"
expect "one read: a round" [ "$(claude_calls)" -eq 1 ]
expect "one read: the prompt has the settled version" bash -c "grep -q QODO-SETTLED '$T/calls/claude-1.prompt' && ! grep -q QODO-NEWER-EDIT '$T/calls/claude-1.prompt'"
result 10 "the review step waits for CI and Qodo"

# ---- 11. A round ---------------------------------------------------------------------------

# A head no round has reviewed, and the agent committing a fix: "Agent round 1 started", then
# the review stub once, from the clone, without the token; then claude once, with the round
# prompt and the stub's reports; then "Agent round 1", naming the reviewed HEAD and the pushed
# commit, with the reviewer table; then the push.
review_setup
ci_green "$H"
round_agent default "$FIX"
run_runner
m=$(marker_of '**Agent round 1**')
expect "a round: exit 0 (was $rc)" [ "$rc" -eq 0 ]
expect "a round: started, review, claude, report, in that order" bash -c "grep -E '^(comment|review|claude)' '$T/calls/seq' | sed 's/^comment [0-9]* /comment /' | tr '\n' '|' | grep -q '^comment Agent round 1 started|review 1|claude 1|comment \*\*Agent round 1\*\*|$'"
expect "a round: the review stub ran in the clone" [ "$(cat "$T/calls/review-1.pwd")" = "$clone" ]
expect "a round: the review stub has no GH_TOKEN" bash -c "! grep -q '^GH_TOKEN=' '$T/calls/review-1.env'"
expect "a round: the review stub has GIT_ALLOW_PROTOCOL=file" grep -qx 'GIT_ALLOW_PROTOCOL=file' "$T/calls/review-1.env"
expect "a round: the review stub got no arguments" [ -z "$(tr -d '\n' <"$T/calls/review-1.args")" ]
expect "a round: the round prompt" grep -q 'review round 1 of PR #9' "$T/calls/claude-1.prompt"
expect "a round: the prompt has the reports" grep -q 'REPORT-ONLY-TEXT: codex' "$T/calls/claude-1.prompt"
expect "a round: the prompt asks for the reviewer rows" grep -q '.agents/skills/next-ticket/reviewers.md' "$T/calls/claude-1.prompt"
expect "a round: agents names the reviewed HEAD" [ "$(jq -r .agents <<<"$m")" = "$(cat "$T/calls/review-1.head")" ]
expect "a round: pushed is the branch's new head" [ "$(jq -r .pushed <<<"$m")" = "$(branch_head)" ]
expect "a round: the push moved the branch" [ "$(branch_head)" != "$H" ]
expect "a round: the report has the reviewer rows" bash -c "body_of() { jq -r --arg t \"\$1\" '[.[] | select((.body | split(\"\n\")[0]) == \$t)] | last | .body' '$T/gh/comments.json'; }; body_of '**Agent round 1**' | grep -q '^| 1 | codex | model-codex | finished | 3s | 1 | 0 | 0 | 0 |$'"
expect "a round: no Ready after a push" [ "$(posted 'Ready for review by the user.')" -eq 0 ]

# One new Qodo inline comment on a head the agents reviewed: claude once, no review run, and the
# reply in that comment's thread, marked with the started comment's id and the comment's id.
review_setup
ci_green "$H"
run_runner
later 120
c=$(inline "$QODO" "QODO-INLINE: this looks wrong." 60)
reset_calls
run_runner
started=$(jq -r '[.[] | select(.body | startswith("Agent round 2 started"))] | last | .id' "$T/gh/comments.json")
reply=$(jq -c '[.[] | select(.in_reply_to_id != null and .user.login == "jd-cookie-agent[bot]")] | last' "$T/gh/review-comments.json")
expect "an inline comment: claude once, no review run" [ "$(claude_calls)/$(review_calls)" = "1/0" ]
expect "an inline comment: the reply is in its thread" [ "$(jq -r .in_reply_to_id <<<"$reply")" = "$c" ]
expect "an inline comment: the reply's marker" [ "$(jq -r .body <<<"$reply" | sed -n 's/.*<!-- jd-cookie-agent v1 \([A-Za-z0-9+/=]*\) -->.*/\1/p' | base64 -d | jq -c .)" = "{\"round\":$started,\"to\":$c}" ]
expect "an inline comment: the earlier round's report is in the prompt" grep -q 'Round notes, try 1' "$T/calls/claude-1.prompt"
# The collected comment itself a reply: the reply goes to its thread's first comment.
later 120
c2=$(inline JD-cookie "OWNER-INLINE-REPLY" 60 "$c")
reset_calls
run_runner
expect "a reply collected: the runner's reply goes to the thread's first comment" bash -c "grep -qx 'reply $c' '$T/calls/seq'"

# The prompt: a failed CI job's last 200 lines, an owner's review body submitted after the last
# cutoff, and not an owner's /agentic_review.
review_setup
run_of "$H" CI failure 600 >/dev/null
run_of "$H" "PR title" success 600 >/dev/null
review_body JD-cookie "OWNER-REVIEW-BODY: please rename it." 300
comment JD-cookie "/agentic_review" 3660 >/dev/null
run_runner
expect "a failed job: its log's end is in the prompt" grep -q 'log line 300 FAILED-LOG-END' "$T/calls/claude-1.prompt"
expect "a failed job: only its last 200 lines" bash -c "grep -q 'log line 101\$' '$T/calls/claude-1.prompt' && ! grep -q 'log line 100\$' '$T/calls/claude-1.prompt'"
expect "an owner's review body is in the prompt" grep -q 'OWNER-REVIEW-BODY' "$T/calls/claude-1.prompt"
expect "an owner's /agentic_review isn't" bash -c "! grep -q 'agentic_review' '$T/calls/claude-1.prompt'"

# The review run's exits. 1 twice: needs-help with both runs' status rows, and no claude call.
review_setup
ci_green "$H"
printf '1\n1\n' >"$T/review.codes"
run_runner
expect "review exit 1 twice: needs-help, no claude call" bash -c "grep -q '^labeled 9 needs-help' '$T/calls/seq' && [ ! -e '$T/calls/claude.count' ]"
expect "review exit 1 twice: the reason" bash -c "jq -r '.[-1].body' '$T/gh/comments.json' | grep -q 'No agent reviewer finished on'"
expect "review exit 1 twice: both runs' status rows" bash -c "jq -r '.[-1].body' '$T/gh/comments.json' | grep -q '^| 1 | codex | model-codex | failed (exit 1) | 3s |\$' && jq -r '.[-1].body' '$T/gh/comments.json' | grep -q '^| 2 | claude | model-claude | failed (exit 1) | 3s |\$'"
# 1, then 0: a round with both summaries; a reviewers.json without the first run's rows fails.
review_setup
ci_green "$H"
printf '1\n0\n' >"$T/review.codes"
round_agent 1 'jq "map(select(.attempt == 2))" .agent/reviewers.json >.agent/r && mv .agent/r .agent/reviewers.json'
run_runner
expect "review exit 1 then 0: two review runs, a round" [ "$(review_calls)/$(posted '**Agent round 1**')" = "2/1" ]
expect "review exit 1 then 0: both summaries in the prompt" bash -c "grep -q 'Review run 1 (exit 1)' '$T/calls/claude-1.prompt' && grep -q 'Review run 2 (exit 0)' '$T/calls/claude-1.prompt'"
expect "review exit 1 then 0: without run 1's rows, the try fails" bash -c "[ \"\$(cat '$T/calls/claude.count')\" = 2 ] && grep -q 'reviewers.json' '$T/calls/claude-2.prompt' && grep -q 'try 2 of 3' '$T/calls/claude-2.prompt'"
# 3: a round without reports, and without reviewers.json.
review_setup
ci_green "$H"
echo 3 >"$T/review.codes"
run_runner
expect "review exit 3: a round with no reports" bash -c "[ \"\$(cat '$T/calls/claude.count')\" = 1 ] && grep -q 'No review run in this round' '$T/calls/claude-1.prompt' && ! grep -q REPORT-ONLY-TEXT '$T/calls/claude-1.prompt'"
expect "review exit 3: the report is posted" [ "$(posted '**Agent round 1**')" -eq 1 ]
# 4: needs-help with the stub's output, no claude call.
review_setup
ci_green "$H"
echo 4 >"$T/review.codes"
run_runner
expect "review exit 4: needs-help with its output, no claude call" bash -c "grep -q '^labeled 9 needs-help' '$T/calls/seq' && [ ! -e '$T/calls/claude.count' ] && jq -r '.[-1].body' '$T/gh/comments.json' | grep -q STUB-OUTPUT-4"
# 6 after the reviewers started: needs-help, with their status rows marked superseded.
review_setup
ci_green "$H"
echo 6 >"$T/review.codes"
run_runner
expect "review exit 6: needs-help with superseded rows" bash -c "grep -q '^labeled 9 needs-help' '$T/calls/seq' && jq -r '.[-1].body' '$T/gh/comments.json' | grep -q '^| 1 | codex | model-codex | superseded | 3s |\$'"
# A 60,000-character report reaches the prompt as its last 40,000; the run folder keeps it whole.
review_setup
ci_green "$H"
{ printf 'REPORT-START'; head -c 60000 /dev/zero | tr '\0' 'r'; printf 'REPORT-END\n'; } >"$T/review.report"
run_runner
expect "a long report: its end is in the prompt" grep -q 'rREPORT-END' "$T/calls/claude-1.prompt"
expect "a long report: its start is cut" bash -c "! grep -q REPORT-START '$T/calls/claude-1.prompt' && grep -q 'characters are cut; the whole report is in the run folder' '$T/calls/claude-1.prompt'"
expect "a long report: the run folder has it whole" bash -c "grep -q REPORT-START $(run_dir)/review-1/agent-review/*/codex.out"

# Bad agent output: each fails the try (try 2 writes good files).
bad_case() { # bad_case <name> <shell run after the good files>
  review_setup
  ci_green "$H"
  inline "$QODO" "QODO-INLINE-1" 300 >/dev/null
  inline "$QODO" "QODO-INLINE-2" 300 >/dev/null
  round_agent 1 "$2"
  run_runner
  expect "bad output ($1): try 1 fails, try 2 runs" bash -c "[ \"\$(cat '$T/calls/claude.count')\" = 2 ] && grep -q 'try 2 of 3' '$T/calls/claude-2.prompt'"
}
bad_case "replies not JSON" 'echo "{not json" >.agent/replies.json'
bad_case "an empty replies.json" ': >.agent/replies.json'
bad_case "an empty reviewers.json" 'printf "  \n" >.agent/reviewers.json'
bad_case "replies naming another comment" 'jq ". + [{comment_id: 1, body: \"x\"}]" .agent/replies.json >.agent/r && mv .agent/r .agent/replies.json'
bad_case "replies naming one twice" 'jq ". + [.[0]]" .agent/replies.json >.agent/r && mv .agent/r .agent/replies.json'
bad_case "replies leaving one out" 'jq ".[1:]" .agent/replies.json >.agent/r && mv .agent/r .agent/replies.json'
# shellcheck disable=SC2016 # shell for the agent stub (or a stub) to run later
bad_case "replies over 20,000 bytes" 'jq --arg b "$(head -c 20000 /dev/zero | tr "\0" b)" "map(.body = \$b)" .agent/replies.json >.agent/r && mv .agent/r .agent/replies.json'
bad_case "no reviewers.json" 'rm .agent/reviewers.json'
bad_case "reviewers.json leaving one out" 'jq ".[1:]" .agent/reviewers.json >.agent/r && mv .agent/r .agent/reviewers.json'
bad_case "a negative count" 'jq ".[0].kept = -1" .agent/reviewers.json >.agent/r && mv .agent/r .agent/reviewers.json'
expect "bad output: the fix prompt says what's wrong" grep -q 'non-negative integers' "$T/calls/claude-2.prompt"

# Markers: a reply body and a title with "-->" come back unchanged when the next run reads the
# marker (it posts the reply again after the posted one is deleted). A round.md that quotes a
# whole stop marker isn't read as a stop.
review_setup
ci_green "$H"
c=$(inline "$QODO" "QODO-INLINE" 300)
stopmark=$(printf '{"stop":1,"base":"%s","pushed":"%s"}' "$H" "$H" | base64 -w0)
round_agent default 'jq "map(.body = \"Answered --> REPLY-ARROW\")" .agent/replies.json >.agent/r && mv .agent/r .agent/replies.json
printf "fix(server): handle a --> b\n" >.agent/pr.md
printf "Quoting a stop: <!-- jd-cookie-agent v1 '"$stopmark"' -->\nand more text.\n" >>.agent/round.md'
run_runner
m=$(marker_of '**Agent round 1**')
expect "markers: the title with --> was set" [ "$(jq -r '.[0].title' "$T/gh/pulls.json")" = 'fix(server): handle a --> b' ]
expect "markers: the title with --> is in the marker" [ "$(jq -r .title.new <<<"$m")" = 'fix(server): handle a --> b' ]
gh_add review-comments 'map(select(.in_reply_to_id == null))'
later 60
ci_green "$H" 0   # the title's check: a new PR title run, after the rename
reset_calls
run_runner
expect "markers: the next run posts the reply from the marker, unchanged" bash -c "jq -r '.[-1].body' '$T/gh/review-comments.json' | grep -q '^Answered --> REPLY-ARROW\$'"
expect "markers: a quoted stop marker isn't a stop" bash -c "! grep -q needs-help '$T/calls/seq'"
expect "markers: then the request for Qodo's review" [ "$(posted /agentic_review)" -eq 1 ]
# A 70,000-character round.md: the report is under 60,000 characters, the run folder has it whole.
review_setup
ci_green "$H"
round_agent default 'head -c 70000 /dev/zero | tr "\0" n >.agent/round.md'
run_runner
len=$(body_of '**Agent round 1**' | wc -m)
expect "a long round.md: the report is under 60,000 ($len)" [ "$len" -lt 60000 ]
expect "a long round.md: the report says it was cut" bash -c "jq -r '.[] | .body' '$T/gh/comments.json' | grep -q 'characters; the whole text is in the run folder'"
expect "a long round.md: the run folder has it whole" [ "$(wc -c <"$(run_dir)/round.md")" -eq 70000 ]
expect "a long round.md: the marker still reads" [ "$(marker_of '**Agent round 1**' | jq -r .round)" = 1 ]

# Logs: a 404 says the log isn't available, and the round runs; a 500 exits 1, with no claude call.
for code in 404 500; do
  review_setup
  run_of "$H" CI failure 600 >/dev/null
  run_of "$H" "PR title" success 600 >/dev/null
  echo "$code" >"$T/gh/logs/$(cat "$T/last-job").code"
  run_runner
  if [ "$code" = 404 ]; then
    expect "a log answering 404: the prompt says it isn't available" grep -q "The log of server isn't available." "$T/calls/claude-1.prompt"
  else
    expect "a log answering 500: exit 1, no claude call (exit $rc)" [ "$rc/$(claude_calls)" = "1/0" ]
  fi
done

# Fix tries: the checks failing once. Try 2 gets round-fix.md with the output, the reports, and
# try 1's files; the review stub isn't called again. Try 2 writing no replies.json fails too.
# A pr.md with a good title and no Ticket line passes.
review_setup
ci_green "$H"
echo fail-once >"$T/check.mode"
inline "$QODO" "QODO-INLINE" 300 >/dev/null
round_agent 2 'rm .agent/replies.json'
round_agent 3 'printf "fix(server): a better title\n" >.agent/pr.md'
run_runner
expect "fix tries: three tries, one review run" [ "$(claude_calls)/$(review_calls)" = "3/1" ]
expect "fix tries: try 2 has round-fix.md, the output, the reports, and try 1's files" bash -c "p='$T/calls/claude-2.prompt'; grep -q 'try 2 of 3 of this round' \"\$p\" && grep -q 'first check fails' \"\$p\" && grep -q REPORT-ONLY-TEXT \"\$p\" && grep -q 'Round notes, try 1' \"\$p\" && grep -q 'Answered. REPLY-TEXT' \"\$p\""
expect "fix tries: try 2 without replies.json fails" grep -q "didn't write .agent/replies.json" "$T/calls/claude-3.prompt"
expect "fix tries: a title with no Ticket line passes" grep -q '^title 9 fix(server): a better title$' "$T/calls/seq"
result 11 "a round: the review run, the agent, the report, the push, and the replies"

# ---- 12. Only Qodo and the owner -----------------------------------------------------------

review_setup
ci_green "$H"
inline JD-cookie "OWNER-INLINE" 300 >/dev/null
comment JD-cookie "OWNER-PR-COMMENT" 300 >/dev/null
comment stranger "IGNORE-ME from a stranger" 300 >/dev/null
comment "jd-cookie-agent[bot]" "MINE, without a marker" 300 >/dev/null
comment "$QODO" "<!-- qodo:trial-expiring -->

**Your Qodo trial ends soon.** QODO-TRIAL-NOTICE" 300 >/dev/null
run_runner
expect "the owner's inline comment is in the prompt" grep -q OWNER-INLINE "$T/calls/claude-1.prompt"
expect "the owner's comment on the PR is in the prompt" grep -q OWNER-PR-COMMENT "$T/calls/claude-1.prompt"
expect "nobody else's is (IGNORE-ME)" bash -c "! grep -q IGNORE-ME '$T/calls/claude-1.prompt'"
expect "the runner's own isn't (MINE)" bash -c "! grep -q MINE '$T/calls/claude-1.prompt'"
expect "Qodo's summary isn't" bash -c "! grep -q 'PR Summary by Qodo' '$T/calls/claude-1.prompt'"
expect "Qodo's other notices aren't (a trial ending)" bash -c "! grep -q QODO-TRIAL-NOTICE '$T/calls/claude-1.prompt'"
result 12 "only Qodo's and the owner's comments reach the agent"

# ---- 13. The round limit, and crashes in a round -------------------------------------------

# die_after <method> <path glob> [first line of the posted body]: the gh stub kills the runner
# right after that call succeeds, once: a crash at that point.
die_after() {
  cat >"$T/gh/after" <<EOF
if [ ! -e "\$G/died" ] && [ "\$method" = "$1" ] && [[ "\$path" == $2 ]] &&
  { [ -z "${3:-}" ] || [ "\$(jq -r '.body | split("\n")[0]' "\$input" 2>/dev/null)" = "${3:-}" ]; }; then
  : >"\$G/died"
  pkill -KILL -f "\$STUB_REPO/scripts/agent-run.sh"
fi
EOF
}
undie() { rm -f "$T/gh/after" "$T/gh/died"; }
# run_runner, without the shell's notice when a case kills the runner.
run_dying() { { run_runner; } 2>/dev/null; }
# The round ids in the markers of the runner's replies, one per line.
reply_rounds() {
  jq -r '.[] | select(.user.login == "jd-cookie-agent[bot]") | .body' "$T/gh/review-comments.json" |
    sed -n 's/.*<!-- jd-cookie-agent v1 \([A-Za-z0-9+/=]*\) -->.*/\1/p' | while read -r b; do base64 -d <<<"$b" | jq -r .round; done
}
# bot_comment <text> <marker JSON> <age>: a comment by the runner, with its marker; prints its id.
bot_comment() {
  comment "jd-cookie-agent[bot]" "$1

<!-- jd-cookie-agent v1 $(printf '%s' "$2" | base64 -w0) -->" "$3"
}
started_of() { bot_comment "Agent round $1 started" "{\"round\":$1,\"reviewed\":\"$2\"}" "$3"; }
# qodo_rec <request id> <the request's age> <head> <result> <answer id, or null> <age>: the runner's
# Qodo record of a request (ticket 0014). With result none, the Qodo step posts Ready.
qodo_rec() {
  # shellcheck disable=SC2016 # jq's $variables, not the shell's
  bot_comment "Qodo record (a test's)" "$(jq -nc --argjson r "$1" --arg at "$(ago "$2")" --arg h "$3" --arg res "$4" --argjson a "$5" \
    '{qodo: $r, at: $at, head: $h, result: $res, answer: $a}')" "$6"
}
abandoned_count() { jq '[.[] | select(.body | startswith("Agent round") and contains("push was abandoned"))] | length' "$T/gh/comments.json"; }
last_body() { jq -r '[.[] | select(.user.login == "jd-cookie-agent[bot]")] | last | .body' "$T/gh/comments.json"; }

# 5 "Agent round N started" since the PR opened, some without a report: needs-help, and neither
# the review stub nor claude.
review_setup
ci_green "$H"
for n in 1 2 3 4 5; do started_of "$n" "$H" $((3000 - n * 100)) >/dev/null; done
run_runner
expect "5 rounds: needs-help, no review run, no claude call" bash -c "grep -q '^labeled 9 needs-help' '$T/calls/seq' && [ ! -e '$T/calls/review.count' ] && [ ! -e '$T/calls/claude.count' ]"
expect "5 rounds: the reason" bash -c "jq -r '.[-1].body' '$T/gh/comments.json' | grep -q 'The review still has findings after 5 rounds.'"
# needs-help removed after round 5, nothing else new: round 6 runs, as a new round 1.
later 120
unlabel 60
reset_calls
run_runner
expect "needs-help removed: a new round 1" [ "$(posted 'Agent round 1 started')/$(claude_calls)" = "1/1" ]
# A started comment in the same second as the unlabeled event counts toward the new 5.
review_setup
ci_green "$H"
event unlabeled 600 needs-help
started_of 1 "$H" 600 >/dev/null
for n in 2 3 4 5; do started_of "$n" "$H" $((600 - n * 60)) >/dev/null; done
run_runner
expect "a started comment in the unlabeled event's second counts" helped

# "Agent round 1 started" with no report (a crash in the agent or the review run): the next run
# runs round 2 on the same head, with one review run and one claude call.
review_setup
ci_green "$H"
started_of 1 "$H" 600 >/dev/null
run_runner
expect "a round that died: round 2, review and claude once" [ "$(posted 'Agent round 2 started')/$(review_calls)/$(claude_calls)" = "1/1/1" ]

# Claude's usage limit in round 1: started, one claude call, a stop with the reason, needs-help,
# no push. With needs-help removed, the next run runs a new round on the same head.
review_setup
ci_green "$H"
printf "echo 'Claude AI usage limit reached. Your limit resets 5pm (UTC).'\nexit 1\n" >"$T/agent/1"
run_runner
expect "usage limit: one claude call, needs-help, no push" bash -c "[ \"\$(cat '$T/calls/claude.count')\" = 1 ] && grep -q '^labeled 9 needs-help' '$T/calls/seq' && [ \"\$(git -C '$T/origin.git' rev-parse 0042-thing)\" = '$H' ]"
expect "usage limit: the stop has the reason" bash -c "jq -r '.[-1].body' '$T/gh/comments.json' | grep -q \"Claude's usage limit was reached during round 1\""
later 120
unlabel 60
reset_calls
run_runner
expect "usage limit, needs-help removed: a new round on the same head" [ "$(posted 'Agent round 1 started')/$(claude_calls)" = "1/1" ]

# The review stub interrupted (exit 143): nothing after "started"; the next run runs round 2.
review_setup
ci_green "$H"
echo 143 >"$T/review.codes"
run_runner
expect "review interrupted: nothing posted after started" [ "$(seq_count '^comment')" -eq 1 ]
later 60
reset_calls
run_runner
expect "review interrupted: the next run runs round 2" [ "$(posted 'Agent round 2 started')" -eq 1 ]

# A request posted while the report is posted (the gh stub adds it to the next read): the run
# posts the report and doesn't push. Two owner requests, a Qodo result after both, and Qodo's
# "busy working" after the result: the next run doesn't push; once the comment is gone and the
# review comment is settled, it pushes.
review_setup
ci_green "$H"
round_agent default "$FIX"
cat >"$T/gh/after" <<'EOF'
if [ "$method" = POST ] && [[ "$path" == */issues/9/comments ]] && [ "$(jq -r '.body | split("\n")[0]' "$input")" = '**Agent round 1**' ]; then
  upd --arg t "$NOW" '. + [{id: 8001, user: {login: "JD-cookie"}, body: "/agentic_review", created_at: $t, updated_at: $t}]' "$G/comments.json"
fi
EOF
run_runner
rm -f "$T/gh/after"
expect "a request with the report: the report is posted, no push" [ "$(posted '**Agent round 1**')/$(branch_head)" = "1/$H" ]
later 60
comment JD-cookie "/agentic_review" 30 >/dev/null
qodo_review "$H" 20 >/dev/null
comment "$QODO" "Qodo is busy working on it" 10 >/dev/null
later 660
reset_calls
run_runner
expect "two requests, a result, then busy: no push" [ "$(branch_head)" = "$H" ]
gh_add comments 'map(select(.body | contains("busy working") | not))'
run_runner
expect "busy gone, review settled: the held push is made" [ "$(branch_head)" != "$H" ]
expect "busy gone, review settled: no claude call" [ "$(claude_calls)" -eq 0 ]

# A stop comment posted and its push not made (a crash), and a request after it: the next run
# doesn't push the stop's commit while the request is pending, and adds the label only after
# the push. With no request, the next run pushes it and adds the label, with no claude call.
for kind in request plain; do
  review_setup
  ci_green "$H"
  echo fail >"$T/check.mode"
  round_agent default "$FIX"
  die_after POST '*/issues/9/comments' '**The runner stopped for help.**'
  run_dying
  undie
  echo pass >"$T/check.mode"
  expect "[$kind] a stop that died: posted, not pushed, no label (exit $rc)" bash -c "[ \"\$(git -C '$T/origin.git' rev-parse 0042-thing)\" = '$H' ] && ! grep -q '^labeled' '$T/calls/seq'"
  later 60
  reset_calls
  if [ "$kind" = request ]; then
    comment JD-cookie "/agentic_review" 30 >/dev/null
    run_runner
    expect "[request] the stop's push waits for the request, and no label" bash -c "[ \"\$(git -C '$T/origin.git' rev-parse 0042-thing)\" = '$H' ] && ! grep -q '^labeled' '$T/calls/seq'"
    qodo_review "$H" 0 >/dev/null
    later 660
    echo log >"$T/push.mode"
  fi
  run_runner
  rm -f "$T/push.mode"
  [ "$kind" != request ] ||
    expect "[request] the record, then the stop's push" bash -c "grep -n '^comment [0-9]* Qodo reviewed $H \|^push log' '$T/calls/seq' | head -n 1 | grep -q 'Qodo reviewed'"
  expect "[$kind] the stop's push is made, then the label, no claude call" bash -c "[ \"\$(git -C '$T/origin.git' rev-parse 0042-thing)\" != '$H' ] && grep -q '^labeled 9 needs-help' '$T/calls/seq' && [ ! -e '$T/calls/claude.count' ]"
done
# A stop with no label, and the branch since moved: no label, and the review step on the new head.
review_setup
ci_green "$H"
echo "The design is unclear. STOP-REASON" >"$T/stop.md"
round_agent default "cp '$T/stop.md' .agent/stop.md"
die_after POST '*/issues/9/comments' '**The runner stopped for help.**'
run_dying
undie
H2=$(push_commit "feat(server): the user's fix")
pushed_at "$H2" 0
round_agent default
later 60
reset_calls
run_runner
expect "a stop superseded by a push: no label" bash -c "! grep -q '^labeled' '$T/calls/seq'"
expect "a stop superseded by a push: it waits for CI on the new head" grep -q "waiting for CI on $H2" "$T/out"
# A stop and its labeled event in the same second, then the user removes the label: the next
# run doesn't add it back.
review_setup
ci_green "$H"
echo "STOP-REASON" >"$T/stop.md"
round_agent default "cp '$T/stop.md' .agent/stop.md"
run_runner
round_agent default
later 120
unlabel 60
reset_calls
run_runner
expect "a stop, its label in the same second, then removed: not added back" bash -c "! grep -q '^labeled' '$T/calls/seq'"

# "Agent round 1" posted, its commit in the clone but not on origin (a crash before the push): the
# next run pushes it, with no claude call. The same with the commit in neither: needs-help. With
# needs-help removed, the next run doesn't stop again: it runs a round on the head, and its prompt
# has round 1's comments again.
for kind in clone neither; do
  review_setup
  ci_green "$H"
  inline "$QODO" "QODO-ROUND-1-COMMENT" 300 >/dev/null
  round_agent default "$FIX"
  die_after POST '*/issues/9/comments' '**Agent round 1**'
  run_dying
  undie
  pushed=$(marker_of '**Agent round 1**' | jq -r .pushed)
  expect "[$kind] a crash before the push: not pushed" [ "$(branch_head)" = "$H" ]
  [ "$kind" = clone ] || rm -rf "$clone"
  later 60
  reset_calls
  run_runner
  if [ "$kind" = clone ]; then
    expect "[clone] the next run pushes it, no claude call" [ "$(branch_head)/$(claude_calls)" = "$pushed/0" ]
    expect "[clone] and posts the round's reply" [ "$(seq_count '^reply')" -eq 1 ]
  else
    expect "[neither] the next run stops: commits lost" bash -c "grep -q '^labeled 9 needs-help' '$T/calls/seq' && jq -r '.[-1].body' '$T/gh/comments.json' | grep -q \"Round 1's commits were lost before the push.\""
    later 120
    unlabel 60
    reset_calls
    run_runner
    expect "[neither] needs-help removed: no stop again, a round" bash -c "! grep -q '^labeled' '$T/calls/seq' && [ \"\$(cat '$T/calls/claude.count')\" = 1 ]"
    expect "[neither] its prompt has round 1's comment again" grep -q QODO-ROUND-1-COMMENT "$T/calls/claude-1.prompt"
  fi
done

# "Agent round 1" posted, its commit in the clone, and the branch moved on: the next run doesn't
# push it, saves it, posts that the push was abandoned, and runs a round on the new head with
# round 1's comments again, and its report headed "not on the branch". A run after that saves
# nothing more. With the user then pushing that same commit, round 1 still isn't finished: its
# reply isn't posted, and its report is "on the branch", with the push abandoned.
review_setup
ci_green "$H"
# A request already answered: the Qodo step posts Ready, and asks nothing.
r=$(comment JD-cookie "/agentic_review" 3000)
qodo_rec "$r" 3000 "$H" none null 2900 >/dev/null
inline "$QODO" "QODO-ROUND-1-COMMENT" 300 >/dev/null
round_agent default "$FIX"
die_after POST '*/issues/9/comments' '**Agent round 1**'
run_dying
undie
pushed=$(marker_of '**Agent round 1**' | jq -r .pushed)
r1=$(marker_of '**Agent round 1**' | jq -r .id)
H2=$(push_commit "feat(server): the user's")
pushed_at "$H2" 0
round_agent default
later 60
ci_green "$H2" 30
reset_calls
run_runner
expect "a moved branch: not pushed" [ "$(branch_head)" = "$H2" ]
expect "a moved branch: one abandoned comment" [ "$(abandoned_count)" -eq 1 ]
# shellcheck disable=SC2016 # the backticks are Markdown's, in the comment's text
dir=$(jq -r '.[] | select(.body | contains("push was abandoned")) | .body' "$T/gh/comments.json" | sed -n 's/.*saved in `\([^`]*\)`.*/\1/p')
expect "a moved branch: saved in a folder of its own, which the comment names" bash -c "case '$dir' in */abandoned-*) [ -f '$dir/commits.bundle' ] ;; *) false ;; esac"
expect "a moved branch: a round with round 1's comments again" grep -q QODO-ROUND-1-COMMENT "$T/calls/claude-1.prompt"
expect "a moved branch: round 1's report is not on the branch" grep -q 'Round 1 (comment [0-9]*, [0-9TZ:-]*): its commits are not on the branch' "$T/calls/claude-1.prompt"
later 60
reset_calls
run_runner
expect "a moved branch: the run after saves nothing more" [ "$(abandoned_count)" -eq 1 ]
git -C "$clone" push -q -f origin "$pushed:refs/heads/0042-thing"
pushed_at "$pushed" 0
later 60
ci_green "$pushed" 30
inline JD-cookie "OWNER-NEW" 10 >/dev/null
reset_calls
run_runner
expect "the abandoned commit pushed by the user: round 1's reply isn't posted" [ -z "$(reply_rounds | grep -x "$r1")" ]
expect "the abandoned commit pushed by the user: its report is on the branch, and abandoned" grep -q 'Round 1 (comment [0-9]*, [0-9TZ:-]*): its commits are on the branch; its push was abandoned' "$T/calls/claude-1.prompt"

# "Agent round 1" posted and pushed, its reply not (a crash): the next run posts it, with no claude
# call. An older round 1, from before needs-help was removed, already replied to the same
# comment: the new round's reply is still posted. With the comment deleted (404), the reply is
# dropped, and the run goes on.
for kind in plain older deleted; do
  review_setup
  ci_green "$H"
  c=$(inline "$QODO" "QODO-INLINE" 300)
  if [ "$kind" = older ]; then
    # shellcheck disable=SC2016 # jq's $variables, not the shell's
    gh_add review-comments --argjson c "$c" --arg b "Old reply
<!-- jd-cookie-agent v1 $(printf '{"round":1,"to":%s}' "$c" | base64 -w0) -->" --arg t "$(ago 200)" \
      '. + [{id: 7000, in_reply_to_id: $c, user: {login: "jd-cookie-agent[bot]"}, body: $b, path: "src/file.txt", line: 1, created_at: $t, updated_at: $t}]'
  fi
  round_agent default "$FIX"
  cat >"$T/gh/before" <<'EOF'
if [ "$method" = POST ] && [[ "$path" == */replies ]] && [ ! -e "$G/died" ]; then
  : >"$G/died"; pkill -KILL -f "$STUB_REPO/scripts/agent-run.sh"; exit 1
fi
EOF
  run_dying
  rm -f "$T/gh/before" "$T/gh/died"
  expect "[$kind] a crash before the reply: pushed, no reply yet" [ "$(seq_count '^reply')" -eq 0 ]
  # shellcheck disable=SC2016 # jq's $variables, not the shell's
  [ "$kind" != deleted ] || gh_add review-comments --argjson c "$c" 'map(select(.id != $c))'
  later 60
  reset_calls
  run_runner
  if [ "$kind" = deleted ]; then
    expect "[deleted] the reply is dropped, and the run goes on (exit $rc)" bash -c "[ '$rc' = 0 ] && grep -q 'was deleted: its reply is dropped' '$T/out'"
  else
    expect "[$kind] the next run posts the reply, no claude call" [ "$(seq_count "^reply $c")/$(claude_calls)" = "1/0" ]
  fi
done

# The run dies after setting the title, before its report: the next run runs a new round on the
# same head, and sets no title unless its agent writes one.
review_setup
ci_green "$H"
round_agent default 'printf "fix(server): a new title\n" >.agent/pr.md'
die_after PATCH '*/pulls/9'
run_dying
undie
round_agent default
later 60
ci_green "$H" 30   # the title's check, after the rename
reset_calls
run_runner
expect "a crash after the title: a new round on the same head, no title" [ "$(posted 'Agent round 2 started')/$(seq_count '^title')" = "1/0" ]

# The push's answer lost (the branch updated, then exit 1): the replies are posted, no abandoned,
# no needs-help. A push failing without "workflow": exit 1, no label, and the next run pushes the
# same commit.
review_setup
ci_green "$H"
inline "$QODO" "QODO-INLINE" 300 >/dev/null
round_agent default "$FIX"
echo lost >"$T/push.mode"
run_runner
rm -f "$T/push.mode"
expect "a lost answer: pushed, replied, no abandoned, no label" bash -c "[ \"\$(git -C '$T/origin.git' rev-parse 0042-thing)\" != '$H' ] && grep -q '^reply' '$T/calls/seq' && ! grep -q '^labeled' '$T/calls/seq' && ! grep -q 'abandoned' '$T/calls/seq'"
review_setup
ci_green "$H"
round_agent default "$FIX"
echo fail >"$T/push.mode"
run_runner
rm -f "$T/push.mode"
pushed=$(marker_of '**Agent round 1**' | jq -r .pushed)
expect "a failed push: exit 1, no label, not pushed" [ "$rc/$(seq_count '^labeled')/$(branch_head)" = "1/0/$H" ]
later 60
reset_calls
run_runner
expect "a failed push: the next run pushes the same commit" [ "$(branch_head)/$(claude_calls)" = "$pushed/0" ]
# Failing on every run: the run 61 minutes after the report stops for help.
review_setup
ci_green "$H"
round_agent default "$FIX"
echo fail >"$T/push.mode"
run_runner
later 3660
reset_calls
run_runner
rm -f "$T/push.mode"
expect "a push failing for 61 minutes: needs-help" bash -c "grep -q '^labeled 9 needs-help' '$T/calls/seq' && jq -r '.[-1].body' '$T/gh/comments.json' | grep -q \"Round 1's push has failed for 60 minutes.\""

# The branch moved back to the parent of reviewed after the run's last fetch: the push fails
# (the lease), nothing removed comes back, and the push is abandoned.
review_setup
ci_green "$H"
round_agent default "$FIX"
cat >"$T/gh/after" <<EOF
if [ "\$method" = POST ] && [ "\$(jq -r '.body | split("\n")[0]' "\$input" 2>/dev/null)" = '**Agent round 1**' ]; then
  git -C "$T/origin.git" update-ref refs/heads/0042-thing "$H~1"
fi
EOF
run_runner
rm -f "$T/gh/after"
expect "the branch moved back: the push is abandoned" [ "$(branch_head)/$(abandoned_count)" = "$(git -C "$T/origin.git" rev-parse "$H~1")/1" ]

# A collected comment that is itself a reply, deleted before the reply; its thread's first
# comment still there: no reply is posted to the thread for it.
review_setup
ci_green "$H"
later 0
c=$(inline "$QODO" "QODO-TOP" 300)
c2=$(inline JD-cookie "OWNER-REPLY" 200 "$c")
round_agent default
cat >"$T/gh/after" <<EOF
if [ "\$method" = POST ] && [ "\$(jq -r '.body | split("\n")[0]' "\$input" 2>/dev/null)" = '**Agent round 1**' ]; then
  upd 'map(select(.id != $c2))' "\$G/review-comments.json"
fi
EOF
run_runner
rm -f "$T/gh/after"
expect "a deleted reply: only the top comment gets a reply" [ "$(seq_count "^reply $c")" -eq 1 ]

# The agent resets the clone to a commit that doesn't build on reviewed: needs-help, no report,
# nothing pushed. A report whose pushed commit doesn't build on reviewed: the next run doesn't
# push it.
review_setup
ci_green "$H"
round_agent default 'git reset -q --hard HEAD~1 && echo other >>src/file.txt && git commit -q -am "fix(server): rewritten"'
run_runner
expect "history rewritten: needs-help, no report, no push" bash -c "grep -q '^labeled 9 needs-help' '$T/calls/seq' && [ \"\$(git -C '$T/origin.git' rev-parse 0042-thing)\" = '$H' ] && ! grep -q '^comment [0-9]* \*\*Agent round 1\*\*' '$T/calls/seq'"
expect "history rewritten: the reason" bash -c "jq -r '.[-1].body' '$T/gh/comments.json' | grep -q \"Round 1's commits don't build on $H\""
review_setup
ci_green "$H"
git clone -q "$T/origin.git" "$clone"
orphan=$(git -C "$clone" -c user.name=x -c user.email=x@example.invalid commit-tree -m orphan "$(git -C "$clone" rev-parse "HEAD^{tree}")")
s=$(started_of 1 "$H" 300)
bot_comment "**Agent round 1**" "{\"round\":1,\"id\":$s,\"reviewed\":\"$H\",\"agents\":\"$H\",\"cutoff\":\"$(ago 200)\",\"pushed\":\"$orphan\",\"failed\":[],\"attempts\":{},\"replies\":[],\"title\":null}" 200 >/dev/null
later 60
reset_calls
run_runner
expect "a report's commit that doesn't build on reviewed: not pushed, needs-help" bash -c "[ \"\$(git -C '$T/origin.git' rev-parse 0042-thing)\" = '$H' ] && grep -q '^labeled 9 needs-help' '$T/calls/seq'"
expect "a report's commit that doesn't build on reviewed: the reason" bash -c "jq -r '.[-1].body' '$T/gh/comments.json' | grep -q \"Round 1's commits don't build on $H\""

# The branch moved while step 2 decides that the old head's 60 minutes are up: no needs-help.
review_setup
gh_add activity 'map(if .after == "'"$H"'" then .timestamp = "'"$(ago 3700)"'" else . end)'
run_of "$H" CI in_progress 3690 >/dev/null
cat >"$T/gh/after" <<'EOF'
if [[ "$path" == */actions/runs\?head_sha=* ]] && [ ! -e "$G/moved" ]; then
  : >"$G/moved"
  git -C "$STUB_T/claimer" commit -q --allow-empty -m "feat(server): moved" && git -C "$STUB_T/claimer" push -q origin 0042-thing
fi
EOF
run_runner
rm -f "$T/gh/after"
expect "the branch moved as the 60 minutes ran out: no needs-help" bash -c "! grep -q '^labeled' '$T/calls/seq'"

# The PR turned into a draft, or closed, while the agent runs: no title, no report, no push, no
# label. The branch moved while the agent runs: the same, and the run folder has the round's
# work; the next run runs round 2 on the new head. The branch moved, and the agent writes
# stop.md: the round is dropped, no needs-help. The title changed while the agent runs and
# writes a new one: the user's title stays.
for kind in draft closed moved moved-stop title; do
  review_setup
  ci_green "$H"
  # shellcheck disable=SC2016 # shell for the agent stub (or a stub) to run later
  case $kind in
    draft) change='jq "map(.draft = true)" "$STUB_T/gh/pulls.json" >"$STUB_T/gh/p" && mv "$STUB_T/gh/p" "$STUB_T/gh/pulls.json"' ;;
    closed) change='jq "map(.state = \"closed\")" "$STUB_T/gh/pulls.json" >"$STUB_T/gh/p" && mv "$STUB_T/gh/p" "$STUB_T/gh/pulls.json"' ;;
    moved | moved-stop) change='git -C "$STUB_T/claimer" commit -q --allow-empty -m "feat(server): moved" && git -C "$STUB_T/claimer" push -q origin 0042-thing' ;;
    title) change='jq "map(.title = \"feat(server): the user title\")" "$STUB_T/gh/pulls.json" >"$STUB_T/gh/p" && mv "$STUB_T/gh/p" "$STUB_T/gh/pulls.json"' ;;
  esac
  more="$FIX
printf 'fix(server): the agent title\n' >.agent/pr.md
$change"
  [ "$kind" != moved-stop ] || more="$more
echo STOP-REASON >.agent/stop.md"
  round_agent default "$more"
  run_runner
  if [ "$kind" = title ]; then
    expect "[title] the user's title stays" [ "$(jq -r '.[0].title' "$T/gh/pulls.json")" = 'feat(server): the user title' ]
    expect "[title] the report says the title wasn't set" [ "$(marker_of '**Agent round 1**' | jq -r .title.set)" = false ]
  else
    expect "[$kind] no title, no report, no label" [ "$(seq_count '^title')/$(posted '**Agent round 1**')/$(seq_count '^labeled')" = "0/0/0" ]
    [ "$kind" = moved ] || [ "$kind" = moved-stop ] || expect "[$kind] no push" [ "$(branch_head)" = "$H" ]
  fi
  if [ "$kind" = moved ]; then
    expect "[moved] the run folder has the round's work" bash -c "ls $(run_dir)/commits.bundle"
    H2=$(branch_head)
    pushed_at "$H2" 0
    later 60
    ci_green "$H2" 30
    round_agent default
    reset_calls
    run_runner
    expect "[moved] the next run runs round 2 on the new head" bash -c "grep -q '^comment [0-9]* Agent round 2 started' '$T/calls/seq' && [ \"\$(cat '$T/calls/review-1.head')\" = '$H2' ]"
  fi
done

# A job run again during a round that pushes nothing, finishing red with the same job ids and
# run_attempt 2: no stop; the next run runs a round. A job run again and now in progress: the
# round posts its report and replies, but neither Ready nor a stop.
for kind in red in_progress; do
  review_setup
  ci=$(run_of "$H" CI failure 600)
  run_of "$H" "PR title" success 600 >/dev/null
  inline "$QODO" "QODO-INLINE" 300 >/dev/null
  if [ "$kind" = red ]; then upd='.run_attempt = 2 | .run_started_at = env.AGENT_RUN_NOW'
  else upd='.run_attempt = 2 | .status = "in_progress" | .conclusion = null | .run_started_at = env.AGENT_RUN_NOW'; fi
  round_agent default "jq --argjson id $ci 'map(if .id == \$id then $upd else . end)' \"\$STUB_T/gh/runs.json\" >\"\$STUB_T/gh/r\" && mv \"\$STUB_T/gh/r\" \"\$STUB_T/gh/runs.json\""
  run_runner
  expect "[$kind] a job run again during the round: report and reply, no Ready, no stop" \
    [ "$(posted '**Agent round 1**')/$(seq_count '^reply')/$(posted 'Ready for review by the user.')/$(seq_count '^labeled')" = "1/1/0/0" ]
  if [ "$kind" = red ]; then
    round_agent default
    later 60
    reset_calls
    run_runner
    expect "[red] the next run runs a round" [ "$(claude_calls)" -eq 1 ]
  fi
done
# "Agent round 1" posted, nothing to push, CI red with the job it was given; that job then run
# again and failed with a new job id: the next run runs a round with the new log.
review_setup
ci=$(run_of "$H" CI failure 600)
run_of "$H" "PR title" success 600 >/dev/null
run_runner
expect "CI red, nothing changed: a stop" helped
later 120
unlabel 60
gh_add jobs 'map(select(.run_id != '"$ci"'))'
fail_jobs "$ci"
set_run "$ci" '.run_attempt = 2 | .run_started_at = "'"$(ago 30)"'"'
reset_calls
run_runner
expect "a job failing again with a new id: a round with its new log" grep -q "job $(cat "$T/last-job") log line 300 FAILED-LOG-END" "$T/calls/claude-1.prompt"
# Round 1 given a failed job whose log answered 404, and nothing else new: the next run doesn't run
# a round for that job (it stops: CI still fails).
review_setup
run_of "$H" CI failure 600 >/dev/null
run_of "$H" "PR title" success 600 >/dev/null
echo 404 >"$T/gh/logs/$(cat "$T/last-job").code"
run_runner
later 120
unlabel 60
reset_calls
run_runner
expect "a 404 log already given: not a new CI failure" bash -c "grep -q 'a round is needed: needs-help was removed\$' '$T/out'"

# "Agent round 1" posted, nothing to push, CI green, and no Ready (a crash before it): the next run
# posts it, with no claude call.
review_setup
ci_green "$H"
die_after POST '*/issues/9/comments' '**Agent round 1**'
run_dying
undie
later 60
reset_calls
run_runner
expect "a crash after the report: the next run asks Qodo, no claude call" [ "$(posted /agentic_review)/$(claude_calls)" = "1/0" ]

# An owner comment dated in the cutoff's own second, after the round's read: the next run runs a
# round with it. An owner comment from before the cutoff, edited after it: the same.
review_setup
ci_green "$H"
old=$(comment JD-cookie "OWNER-OLD" 600)
run_runner
comment JD-cookie "OWNER-CUTOFF-SECOND" 0 >/dev/null
later 60
reset_calls
run_runner
expect "a comment in the cutoff's second: a round with it" grep -q OWNER-CUTOFF-SECOND "$T/calls/claude-1.prompt"
edit_comment "$old" "OWNER-OLD-EDITED" 0
later 60
reset_calls
run_runner
expect "an old comment edited after the cutoff: a round with it" grep -q OWNER-OLD-EDITED "$T/calls/claude-1.prompt"

# Rows carried over: round 1 only answering (its rows in its report), and round 2 committing a
# fix: round 2's prompt has round 1's rows. A stop after two exit-1 review runs, then a round that
# commits: that round's prompt has the stop's status rows.
review_setup
ci_green "$H"
run_runner
later 120
comment JD-cookie "OWNER-ASKS" 60 >/dev/null
round_agent default "$FIX"
reset_calls
run_runner
expect "rows carried over: round 2's prompt has round 1's rows" grep -q '^| 1 | codex | model-codex | finished | 3s | 1 | 0 | 0 | 0 |$' "$T/calls/claude-1.prompt"
review_setup
ci_green "$H"
printf '1\n1\n' >"$T/review.codes"
run_runner
rm -f "$T/review.codes"
later 120
unlabel 60
round_agent default "$FIX"
reset_calls
run_runner
expect "rows carried over: the stop's status rows are in the next round's prompt" grep -q '^| 2 | claude | model-claude | failed (exit 1) | 3s |$' "$T/calls/claude-1.prompt"

# Sizes: a replies.json of 19,900 bytes and a long round.md: the report is posted, under 60,000
# characters, with round.md cut to fit. Workflow runs enough that the marker would be over 30,000
# characters: needs-help, and no report.
review_setup
ci_green "$H"
inline "$QODO" "QODO-INLINE" 300 >/dev/null
# shellcheck disable=SC2016 # shell for the agent stub (or a stub) to run later
round_agent default 'jq --arg b "$(head -c 19850 /dev/zero | tr "\0" y)" "map(.body = \$b)" .agent/replies.json >.agent/r && mv .agent/r .agent/replies.json
head -c 70000 /dev/zero | tr "\0" n >.agent/round.md'
run_runner
len=$(body_of '**Agent round 1**' | wc -m)
expect "replies of 19,900 bytes: the report is posted, under 60,000 ($len)" bash -c "[ '$len' -gt 1000 ] && [ '$len' -lt 60000 ]"
expect "replies of 19,900 bytes: replies.json's size" bash -c "[ \$(wc -c <$(run_dir)/agent-files/replies.json) -ge 19850 ] && [ \$(wc -c <$(run_dir)/agent-files/replies.json) -le 20000 ]"
review_setup
ci_green "$H"
inline "$QODO" "QODO-INLINE" 300 >/dev/null
jq --arg s "$H" --arg t "$(ago 600)" '. + [range(1200) | {id: (500000 + .), name: "Extra \(.)", head_sha: $s, head_branch: "0042-thing", event: "pull_request",
  head_repository: {full_name: "JD-cookie/Test01"}, status: "completed", conclusion: "success", created_at: $t, run_started_at: $t, run_attempt: 1}]' \
  "$T/gh/runs.json" >"$T/gh/r" && mv "$T/gh/r" "$T/gh/runs.json"
# shellcheck disable=SC2016 # shell for the agent stub (or a stub) to run later
round_agent default 'jq --arg b "$(head -c 19850 /dev/zero | tr "\0" y)" "map(.body = \$b)" .agent/replies.json >.agent/r && mv .agent/r .agent/replies.json'
run_runner
expect "a record too big: needs-help, no report" bash -c "grep -q '^labeled 9 needs-help' '$T/calls/seq' && ! grep -q '^comment [0-9]* \*\*Agent round 1\*\*' '$T/calls/seq'"
expect "a record too big: the reason" bash -c "jq -r '.[-1].body' '$T/gh/comments.json' | grep -q \"Round 1's record is too big for a comment.\""

# npm ci failing in server/ after the merge: needs-help, no claude call. The branch moved while
# npm ci runs, and npm ci failing: no needs-help.
for kind in plain moved; do
  review_setup
  ci_green "$H"
  echo server >"$T/npmci.fail"
  # shellcheck disable=SC2016 # shell for the agent stub (or a stub) to run later
  [ "$kind" = plain ] || echo 'git -C "$STUB_T/claimer" commit -q --allow-empty -m "feat(server): moved" && git -C "$STUB_T/claimer" push -q origin 0042-thing' >"$T/npmci.also"
  run_runner
  if [ "$kind" = plain ]; then
    expect "npm ci failing in server: needs-help, no claude call" bash -c "grep -q '^labeled 9 needs-help' '$T/calls/seq' && [ ! -e '$T/calls/claude.count' ] && jq -r '.[-1].body' '$T/gh/comments.json' | grep -q 'npm ci failed in server.'"
  else
    expect "npm ci failing as the branch moved: no needs-help" bash -c "! grep -q '^labeled' '$T/calls/seq'"
  fi
done

# The merge of main, with rows added at the end of reviewers.md on both sides: both sides' rows
# (the union driver), no needs-help. That round's push is only the merge, on a head the agents
# reviewed after it (pushed equals agents): with CI green on it, the next run calls neither the
# review stub nor claude, and posts Ready. A round that pushed a fix: the next run runs round 2
# with a review run.
review_setup
w=$T/mainside
git clone -q "$T/origin.git" "$w"
mkdir -p "$w/.agents/skills/next-ticket"
printf '.agents/skills/*/reviewers.md merge=union\n' >"$w/.gitattributes"
printf '| Date | PR |\n|---|---|\n| 1 | first |\n' >"$w/.agents/skills/next-ticket/reviewers.md"
git -C "$w" add -A && git -C "$w" -c user.name=x -c user.email=x@example.invalid commit -q -m "chore: rows"
git -C "$w" push -q origin main
git -C "$T/claimer" fetch -q origin && git -C "$T/claimer" -c user.name=x -c user.email=x@example.invalid merge -q --no-edit origin/main
echo '| 2 | from the branch |' >>"$T/claimer/.agents/skills/next-ticket/reviewers.md"
git -C "$T/claimer" -c user.name=x -c user.email=x@example.invalid commit -q -am "chore: a branch row"
git -C "$T/claimer" push -q origin 0042-thing
echo '| 3 | from main |' >>"$w/.agents/skills/next-ticket/reviewers.md"
git -C "$w" -c user.name=x -c user.email=x@example.invalid commit -q -am "chore: a main row"
git -C "$w" push -q origin main
H=$(branch_head)
pushed_at "$H" 600
ci_green "$H"
run_runner
H2=$(branch_head)
expect "the union merge: no needs-help, the merge pushed" bash -c "! grep -q '^labeled' '$T/calls/seq' && [ '$H2' != '$H' ]"
expect "the union merge: both sides' rows" bash -c "git -C '$T/origin.git' show $H2:.agents/skills/next-ticket/reviewers.md | grep -q 'from the branch' && git -C '$T/origin.git' show $H2:.agents/skills/next-ticket/reviewers.md | grep -q 'from main'"
expect "the merge only: pushed equals agents" [ "$(marker_of '**Agent round 1**' | jq -r '.pushed == .agents')" = true ]
pushed_at "$H2" 0
later 60
ci_green "$H2" 30
reset_calls
run_runner
expect "the merge only: the next run asks Qodo, no review run, no claude" [ "$(posted /agentic_review)/$(review_calls)/$(claude_calls)" = "1/0/0" ]
review_setup
ci_green "$H"
round_agent default "$FIX"
run_runner
H2=$(branch_head)
pushed_at "$H2" 0
later 60
ci_green "$H2" 30
round_agent default
reset_calls
run_runner
expect "a fix pushed (pushed isn't agents): round 2 with a review run" [ "$(posted 'Agent round 2 started')/$(review_calls)" = "1/1" ]
result 13 "the round limit, and crashes in a round"

# ---- 14. Done, and the rest ----------------------------------------------------------------

# Done: CI green on a head no round has reviewed, and the agent changing nothing: one review run,
# one claude call, "Agent round 1", and no Ready in that run; no tracked file changed in the
# clone, nothing pushed. A second run calls neither again, and asks Qodo (ticket 0014); a third,
# with the request pending, posts nothing.
review_setup
ci_green "$H"
run_runner
expect "done: review and claude once, the report, no Ready yet" [ "$(review_calls)/$(claude_calls)/$(posted '**Agent round 1**')/$(posted 'Ready for review by the user.')" = "1/1/1/0" ]
expect "done: no tracked file changed in the clone" [ -z "$(git -C "$clone" status --porcelain --untracked-files=no)" ]
expect "done: nothing pushed" [ "$(branch_head)" = "$H" ]
later 60
reset_calls
run_runner
expect "done: a second run asks Qodo, and calls neither" [ "$(posted /agentic_review)/$(review_calls)/$(claude_calls)" = "1/0/0" ]
later 60
reset_calls
run_runner
expect "done: a third run does nothing" quiet
# CI stays red: a failed job, and the agent changing nothing: needs-help, and no Ready.
review_setup
run_of "$H" CI failure 600 >/dev/null
run_of "$H" "PR title" success 600 >/dev/null
run_runner
expect "CI stays red: needs-help with the reason, no Ready" bash -c "grep -q '^labeled 9 needs-help' '$T/calls/seq' && jq -r '.[-1].body' '$T/gh/comments.json' | grep -q 'CI still fails, and round 1 changed nothing.' && ! grep -q 'Ready for review' '$T/calls/seq'"
# A title change in a round: set, the report, no push, no Ready. The next run, with the title
# check's new run green, posts Ready, with no claude call. A title commitlint rejects fails the
# try, and isn't set.
review_setup
ci_green "$H"
round_agent default 'printf "fix(server): a better title\n" >.agent/pr.md'
run_runner
expect "a title change: set, the report, no push, no Ready" [ "$(seq_count '^title 9 fix(server): a better title')/$(posted '**Agent round 1**')/$(branch_head)/$(posted 'Ready for review by the user.')" = "1/1/$H/0" ]
later 60
ci_green "$H" 30
round_agent default
reset_calls
run_runner
expect "a title change: the next run asks Qodo, no claude call" [ "$(posted /agentic_review)/$(claude_calls)" = "1/0" ]
review_setup
ci_green "$H"
round_agent 1 'printf "Bad title\n" >.agent/pr.md'
run_runner
expect "a bad title: the try fails, and it isn't set" bash -c "[ \"\$(cat '$T/calls/claude.count')\" = 2 ] && ! grep -q '^title' '$T/calls/seq' && grep -q 'fails commitlint' '$T/calls/claude-2.prompt'"

# Main moved on: after Ready (a request already answered), main one commit ahead and nothing else
# new: no claude call. With a new owner comment too: a round, whose review run sees the merge of
# main, and whose push holds the merge.
review_setup
ci_green "$H"
r=$(comment JD-cookie "/agentic_review" 3000)
qodo_rec "$r" 3000 "$H" none null 2900 >/dev/null
run_runner
later 60
run_runner
w=$T/mainside
git clone -q "$T/origin.git" "$w"
echo "on main" >"$w/src/main.txt"
git -C "$w" add -A && git -C "$w" -c user.name=x -c user.email=x@example.invalid commit -q -m "feat(server): main moves"
git -C "$w" push -q origin main
later 60
reset_calls
run_runner
expect "main moved on, nothing else: no claude call" [ "$(claude_calls)" -eq 0 ]
comment JD-cookie "OWNER-AFTER-MAIN" 0 >/dev/null
later 60
reset_calls
run_runner
merge=$(cat "$T/calls/review-1.head" 2>/dev/null)
expect "main moved on and a comment: a round whose review run sees the merge" bash -c "[ \"\$(cat '$T/calls/claude.count')\" = 1 ] && git -C '$T/origin.git' merge-base --is-ancestor main '$merge'"
expect "main moved on and a comment: the push holds the merge" [ "$(branch_head)" = "$merge" ]

# Qodo's review of the owner's request: the owner's request, then Qodo's review comment naming the head,
# settled, with one finding: a round with the comment, without a review run. The agent fixing it:
# the round pushes, and the run after that, on the new head, runs a round with a review run.
review_setup
ci_green "$H"
run_runner
comment JD-cookie "/agentic_review" 0 >/dev/null
later 30
qodo_review "$H" 0 "1. QODO-FINDING-AFTER-READY." >/dev/null
later 660
round_agent default "$FIX"
reset_calls
run_runner
expect "Qodo after Ready: a round with its comment, no review run" bash -c "[ \"\$(cat '$T/calls/claude.count')\" = 1 ] && [ ! -e '$T/calls/review.count' ] && grep -q QODO-FINDING-AFTER-READY '$T/calls/claude-1.prompt'"
H2=$(branch_head)
expect "Qodo after Ready: the fix is pushed" [ "$H2" != "$H" ]
pushed_at "$H2" 0
later 60
ci_green "$H2" 30
round_agent default
reset_calls
run_runner
expect "Qodo after Ready: the next run, on the new head, has a review run" [ "$(review_calls)/$(claude_calls)" = "1/1" ]

# A draft PR is paused: needs-help removed from a draft, or a PR the owner turned into a draft:
# no claude call, nothing posted, not marked ready, no other ticket claimed. Marked ready again:
# the next run waits for CI, then runs a round.
for kind in removed drafted; do
  review_setup
  ci_green "$H"
  gh_add pulls 'map(.draft = true)'
  [ "$kind" = drafted ] || { gh_add pulls 'map(.labels += [{name: "needs-help"}])'; unlabel 60; }
  before=$(git -C "$T/origin.git" for-each-ref)
  run_runner
  expect "[$kind] a draft: nothing happens" bash -c "[ ! -e '$T/calls/claude.count' ] && ! grep -q '^comment\|^labeled\|^title' '$T/calls/seq' && grep -q 'PR #9 is a draft' '$T/out'"
  expect "[$kind] a draft: no other ticket claimed" [ "$(git -C "$T/origin.git" for-each-ref)" = "$before" ]
done
gh_add pulls 'map(.draft = false)'
event ready_for_review 0
echo '[]' >"$T/gh/runs.json"   # no runs on the head yet: CI not done
pushed_at "$H" 0
later 60
reset_calls
run_runner
expect "marked ready again: it waits for CI" quiet
ci_green "$H" 30
reset_calls
run_runner
expect "marked ready again, CI green: a round" [ "$(claude_calls)" -eq 1 ]
# A stop's draft whose labels call failed: part 1's repair adds both labels, and the review step
# doesn't run.
setup
claim_branch "$AGENT"
printf '[{"number":9,"state":"open","draft":true,"labels":[],"body":"**The runner stopped for help.**\\n\\nThe checks still fail.","head":{"ref":"0042-thing"}}]\n' >"$T/gh/pulls.json"
run_runner
expect "a stop's draft without labels: both added, no review step" bash -c "[ \"\$(tr '\n' ' ' <'$T/calls/pr-9.labels')\" = 'agent-run needs-help ' ] && ! grep -q 'the review step' '$T/out'"

# A conflict with main: needs-help, and neither the review stub nor claude.
review_setup
ci_green "$H"
w=$T/mainside
git clone -q "$T/origin.git" "$w"
echo "main's line" >"$w/src/file.txt"
git -C "$w" -c user.name=x -c user.email=x@example.invalid commit -q -am "feat(server): conflicting"
git -C "$w" push -q origin main
run_runner
expect "a conflict with main: needs-help, no review run, no claude call" bash -c "grep -q '^labeled 9 needs-help' '$T/calls/seq' && [ ! -e '$T/calls/review.count' ] && [ ! -e '$T/calls/claude.count' ] && jq -r '.[-1].body' '$T/gh/comments.json' | grep -q 'Merging main has a conflict.'"

# A workflow change in a round: the push refused: needs-help, and the run folder has the round's
# merge of main in commits.bundle. With needs-help removed, the next run doesn't try that push
# again.
review_setup
ci_green "$H"
w=$T/mainside
git clone -q "$T/origin.git" "$w"
echo "on main" >"$w/src/main.txt"
git -C "$w" add -A && git -C "$w" -c user.name=x -c user.email=x@example.invalid commit -q -m "feat(server): main moves"
git -C "$w" push -q origin main
mainsha=$(git -C "$w" rev-parse HEAD)
round_agent default "$FIX"
echo workflow >"$T/push.mode"
run_runner
rm -f "$T/push.mode"
r=$(run_dir)
expect "a refused push: needs-help" helped
expect "a refused push: the bundle has the merge of main" bash -c "git -C '$T/claimer' fetch -q '$r/commits.bundle' HEAD && git -C '$T/claimer' merge-base --is-ancestor $mainsha FETCH_HEAD"
later 120
unlabel 60
reset_calls
echo workflow >"$T/push.mode"
run_runner
rm -f "$T/push.mode"
expect "a refused push, needs-help removed: not tried again (only the new round pushes)" awk '/^claude/ { c = 1 } /^push/ && !c { bad = 1 } END { exit bad }' "$T/calls/seq"
expect "a refused push, needs-help removed: abandoned" [ "$(abandoned_count)" -eq 1 ]

# The setup check: fails with no jq on PATH, with a jq that is 1.5, and with no opencode on
# PATH; passes with them all and the review files beside the runner.
setup
run_runner check
expect "the setup check passes with everything" [ "$rc" -eq 0 ]
expect "the setup check: the review files" grep -q 'ok: .*/scripts/agent-review/opencode.md exists' "$T/out"
expect "the setup check: the activity call" grep -q "ok: the App can read the repo's activity" "$T/out"
# shellcheck disable=SC2016 # the stub's own $1 and $@
printf '#!/bin/sh\nif [ "$1" = --version ]; then echo jq-1.5; else exec %s "$@"; fi\n' "$(command -v jq)" >"$T/bin/jq"
chmod +x "$T/bin/jq"
run_runner check
expect "jq 1.5: the setup check fails" bash -c "[ '$rc' = 1 ] && grep -q 'FAIL: jq 1.6 or later is needed, found jq-1.5' '$T/out'"
rm -f "$T/bin/jq"
# check_without <command>: the setup check with a PATH that has every command but that one:
# the stubs, and links to the rest of PATH in one folder.
check_without() {
  local d f n dirs
  rm -rf "$T/without"; mkdir -p "$T/without"
  IFS=: read -ra dirs <<<"$ORIG_PATH"
  for d in "${dirs[@]}"; do
    for f in "$d"/*; do
      n=$(basename "$f")
      [ "$n" = "$1" ] || [ -e "$T/without/$n" ] || [ ! -x "$f" ] || ln -s "$f" "$T/without/$n"
    done
  done
  mv "$T/bin/$1" "$T/$1.stub" 2>/dev/null
  rc=0
  (cd "$repo" && PATH="$T/bin:$T/without" timeout 300 "$runner" check) >"$T/out" 2>&1 || rc=$?
  [ ! -e "$T/$1.stub" ] || mv "$T/$1.stub" "$T/bin/$1"
}
check_without opencode
expect "no opencode: the setup check fails" bash -c "[ '$rc' = 1 ] && grep -q \"FAIL: opencode isn't on PATH\" '$T/out'"
check_without jq
expect "no jq: the setup check fails" bash -c "[ '$rc' = 1 ] && grep -q \"FAIL: jq isn't on PATH\" '$T/out'"
echo 500 >"$T/gh/activity.code"
run_runner check
expect "the activity call refused: the setup check fails" bash -c "[ '$rc' = 1 ] && grep -q 'FAIL: the App.s token couldn.t read' '$T/out'"

# The stop comment on an open PR: the stop mark first, the open PR's last line, and neither
# part 1's "mark this PR ready for review" nor an agent's PR description.
review_setup
ci_green "$H"
echo "The design is wrong about X. STOP-MD-TEXT" >"$T/stop.md"
round_agent default "cp '$T/stop.md' .agent/stop.md"
run_runner
b=$(last_body)
expect "stop.md in a round: needs-help with stop.md as the comment" bash -c "grep -q '^labeled 9 needs-help' '$T/calls/seq' && grep -q STOP-MD-TEXT <<<\"\$(jq -r '.[-1].body' '$T/gh/comments.json')\""
expect "stop.md in a round: no new PR" [ "$(prs)" -eq 0 ]
expect "the stop comment starts with the stop mark" [ "$(head -n 1 <<<"$b")" = '**The runner stopped for help.**' ]
expect "the stop comment has the open PR's last line" grep -qxF 'Fix what is needed by hand, then remove the needs-help label to let the runner go on. Removing it resets the round count.' <<<"$b"
expect "the stop comment has no 'mark this PR ready'" bash -c "! grep -q 'mark this PR ready for review' <<<'$(tr "'" ' ' <<<"$b")'"
expect "the stop comment has no PR description" bash -c "! grep -q \"## The agent.s PR description\" <<<'$(tr "'" ' ' <<<"$b")'"

# No reports posted: with the stub's reports holding REPORT-ONLY-TEXT, no comment the run posts
# has it, or the run folder's path; round.md's text is there.
review_setup
ci_green "$H"
inline "$QODO" "QODO-INLINE" 300 >/dev/null
run_runner
posted_text=$(jq -r '.[] | select(.user.login == "jd-cookie-agent[bot]") | .body' "$T/gh/comments.json" "$T/gh/review-comments.json")
expect "no reports posted: no REPORT-ONLY-TEXT" bash -c "! grep -q REPORT-ONLY-TEXT <<<'$(tr "'" ' ' <<<"$posted_text")'"
expect "no reports posted: no run folder path" bash -c "! grep -q '$XDG_STATE_HOME' <<<'$(tr "'" ' ' <<<"$posted_text")'"
expect "no reports posted: round.md's text is there" grep -q ROUND-NOTES <<<"$posted_text"
result 14 "done, red CI, titles, main, Qodo after ready, drafts, conflicts, refused pushes, the setup check, and what's posted"

# ---- The Qodo step: helpers ----------------------------------------------------------------
#
# Checks 16 to 20 are the Qodo step's (ticket 0014's checks 1 to 5).

# reviewed_round: CI green on the head, and a round on it that changes nothing; then the next
# run's calls are fresh, a minute later. The head is then agent-reviewed, with nothing new.
reviewed_round() {
  run_runner
  later 60
  reset_calls
}
# The request link and the line of the runner's comments that start with $1.
link() { printf 'https://github.com/JD-cookie/Test01/pull/9#issuecomment-%s' "$1"; }
starts() { jq -r --arg t "$1" '[.[] | select(.user.login == "jd-cookie-agent[bot]" and (.body | startswith($t)))] | length' "$T/gh/comments.json"; }
# The App's requests on the PR.
app_requests() { jq '[.[] | select(.user.login == "jd-cookie-agent[bot]" and .body == "/agentic_review")] | length' "$T/gh/comments.json"; }
last_request() { jq -r '[.[] | select(.user.login == "jd-cookie-agent[bot]" and .body == "/agentic_review")] | last | .id' "$T/gh/comments.json"; }
# The decoded marker of the runner's comment whose body starts with $1.
marker_starting() {
  jq -r --arg t "$1" '[.[] | select(.user.login == "jd-cookie-agent[bot]" and (.body | startswith($t)))] | last | .body' "$T/gh/comments.json" |
    sed -n 's/.*<!-- jd-cookie-agent v1 \([A-Za-z0-9+/=]*\) -->.*/\1/p' | tail -n 1 | base64 -d
}
# rename_marker <comment id> <sha> <age>: Qodo rewrites its review comment's marker to name <sha>.
rename_marker() {
  local b
  b=$(jq -r --argjson id "$1" '.[] | select(.id == $id) | .body' "$T/gh/comments.json" |
    sed -E "s#(<!-- https://github.com/JD-cookie/Test01/commit/)[0-9a-f]{40}( -->)#\1$2\2#")
  edit_comment "$1" "$b" "$3"
}
# main_commit <path> <line>: a commit on main at origin that adds the line to the file.
main_commit() {
  local w=$T/mainside
  [ -d "$w" ] || git clone -q "$T/origin.git" "$w"
  git -C "$w" fetch -q origin && git -C "$w" reset -q --hard origin/main
  mkdir -p "$w/$(dirname "$1")"
  echo "$2" >>"$w/$1"
  git -C "$w" add -A && git -C "$w" -c user.name=x -c user.email=x@example.invalid commit -q -m "feat(server): main moves"
  git -C "$w" push -q origin HEAD:main
}
# push_file <path> <line>: someone's commit on the PR's branch that adds the line to the file;
# prints the sha.
push_file() {
  git -C "$T/claimer" fetch -q origin && git -C "$T/claimer" reset -q --hard origin/0042-thing
  mkdir -p "$T/claimer/$(dirname "$1")"
  echo "$2" >>"$T/claimer/$1"
  git -C "$T/claimer" add -A && git -C "$T/claimer" -c user.name=x -c user.email=x@example.invalid commit -q -m "feat(server): $2"
  git -C "$T/claimer" push -q origin 0042-thing
  branch_head
}

# ---- 16. Asking ----------------------------------------------------------------------------

# A round that changes nothing posts no request and no Ready, and says the next run decides. The
# next run asks: one comment, as the App, exactly /agentic_review. A run 5 minutes later waits.
review_setup
ci_green "$H"
run_runner
expect "a round that changes nothing: no request, no Ready" \
  [ "$(posted 'Agent round 1 started')/$(posted '**Agent round 1**')/$(posted /agentic_review)/$(posted 'Ready for review by the user.')" = "1/1/0/0" ]
expect "a round that changes nothing: the next run decides" grep -q 'round 1 changed nothing: the next run decides' "$T/out"
later 60
reset_calls
run_runner
expect "the next run asks: one request, as the App, exactly /agentic_review" \
  [ "$(posted /agentic_review)/$(app_requests)/$(seq_count '^comment')/$(claude_calls)/$(review_calls)" = "1/1/1/0/0" ]
expect "the next run asks: it logs the request" grep -q "asked Qodo to review $H: request $(last_request)" "$T/out"
expect "the next run asks: no Ready" [ "$(posted 'Ready for review by the user.')" -eq 0 ]
later 300
reset_calls
run_runner
expect "the request 5 minutes old, no answer: nothing posted or pushed, no round" bash -c "[ '$(branch_head)' = '$H' ] && [ \"\$(grep -c '^comment\|^labeled' '$T/calls/seq')\" = 0 ] && [ ! -e '$T/calls/claude.count' ]"
# The branch behind main when Qodo is asked next: a round instead, which merges main, reviews the
# merged head, and pushes the merge. The next run, with CI green on it, asks.
review_setup
ci_green "$H"
reviewed_round
main_commit src/main.txt "on main"
run_runner
H2=$(branch_head)
expect "behind main: no request, a round for it" bash -c "[ \"\$(grep -c '^comment [0-9]* /agentic_review\$' '$T/calls/seq')\" = 0 ] && grep -q 'a round is needed: the branch is behind main' '$T/out'"
expect "behind main: the review run on the merged head, and the merge pushed" \
  bash -c "[ '$H2' != '$H' ] && [ \"\$(cat '$T/calls/review-1.head')\" = '$H2' ] && git -C '$T/origin.git' merge-base --is-ancestor main '$H2'"
pushed_at "$H2" 0
later 60
ci_green "$H2" 30
reset_calls
run_runner
expect "behind main: the next run asks" [ "$(posted /agentic_review)/$(claude_calls)" = "1/0" ]
# Qodo's review comment edited during the round that changed nothing (a second pass with a new
# finding): the next run runs a round with it, and posts no request and no Ready.
review_setup
ci_green "$H"
comment JD-cookie "/agentic_review" 1500 >/dev/null
q=$(qodo_review "$H" 900 "1. QODO-FIRST.")
round_agent default "jq --argjson id $q --arg t \"\$AGENT_RUN_NOW\" 'map(if .id == \$id then .body += \" QODO-SECOND-PASS\" | .updated_at = \$t else . end)' \"\$STUB_T/gh/comments.json\" >\"\$STUB_T/gh/c.tmp\" && mv \"\$STUB_T/gh/c.tmp\" \"\$STUB_T/gh/comments.json\""
run_runner
round_agent default
later 60
reset_calls
run_runner
expect "a second pass during the round: a round with it, no request, no Ready" \
  bash -c "[ \"\$(cat '$T/calls/claude.count')\" = 1 ] && grep -q QODO-SECOND-PASS '$T/calls/claude-1.prompt' && ! grep -q '/agentic_review\$\|Ready for review' '$T/calls/seq'"
# Only a stranger's request, 5 minutes old: logged, not waited for, and the runner asks.
review_setup
ci_green "$H"
reviewed_round
s=$(comment stranger "/agentic_review" 300)
run_runner
expect "a stranger's request: logged, and the runner asks" \
  bash -c "grep -q 'request $s by stranger' '$T/out' && [ \"\$(grep -c '^comment [0-9]* /agentic_review\$' '$T/calls/seq')\" = 1 ]"
# The request's POST fails: exit 1. With the request then on the PR (only the answer was lost),
# the next run posts nothing more.
review_setup
ci_green "$H"
reviewed_round
: >"$T/gh/fail-comment"
run_runner
rm -f "$T/gh/fail-comment"
expect "the request's post fails: exit 1, no request" [ "$rc/$(app_requests)" = "1/0" ]
comment "jd-cookie-agent[bot]" "/agentic_review" 30 >/dev/null
reset_calls
run_runner
expect "the request there after all: nothing more posted" [ "$rc/$(app_requests)/$(seq_count '^comment')" = "0/1/0" ]
# An owner's request posted between the count and the count again (the gh stub adds it after the
# PR's second read, the one right before the re-count): nothing posted, exit 0.
review_setup
ci_green "$H"
reviewed_round
cat >"$T/gh/after" <<'EOF'
if [ "$method $path" = "GET $R/pulls/9" ]; then
  n=$(( $(cat "$G/pr-reads" 2>/dev/null || echo 0) + 1 )); echo "$n" >"$G/pr-reads"
  [ "$n" -ne 2 ] || upd --arg t "$NOW" '. + [{id: 8100, user: {login: "JD-cookie"}, body: "/agentic_review", created_at: $t, updated_at: $t}]' "$G/comments.json"
fi
EOF
run_runner
rm -f "$T/gh/after"
expect "a request between the counts: nothing posted, exit 0" [ "$rc/$(app_requests)/$(seq_count '^comment')" = "0/0/0" ]
expect "a request between the counts: it says so" grep -q 'someone asked Qodo meanwhile' "$T/out"
# main moving between step 4's fetch and the ask's (the gh stub moves it at the ask's read of the
# PR): nothing posted, exit 0; the next run merges main in a round.
review_setup
ci_green "$H"
reviewed_round
cat >"$T/main-move.sh" <<MOVE
w=\$(mktemp -d)
git clone -q "$T/origin.git" "\$w/m" && cd "\$w/m" && echo late >>src/late.txt && git add -A &&
  git -c user.name=x -c user.email=x@example.invalid commit -q -m "feat(server): main moves late" && git push -q origin HEAD:main
MOVE
cat >"$T/gh/after" <<'HOOK'
if [ "$method $path" = "GET $R/pulls/9" ]; then
  n=$(( $(cat "$G/pr-reads" 2>/dev/null || echo 0) + 1 )); echo "$n" >"$G/pr-reads"
  [ "$n" -ne 2 ] || bash "$STUB_T/main-move.sh" >/dev/null 2>&1
fi
HOOK
run_runner
rm -f "$T/gh/after"
expect "main moved before the ask: nothing posted, exit 0" [ "$rc/$(app_requests)/$(seq_count '^comment')" = "0/0/0" ]
expect "main moved before the ask: it says so" grep -q 'main moved on: not asking Qodo' "$T/out"
later 60
reset_calls
run_runner
expect "main moved before the ask: the next run merges it in a round" grep -q 'a round is needed: the branch is behind main' "$T/out"
# 5 rounds done, nothing new, and main ahead: the stop says why, not "still has findings".
review_setup
ci_green "$H"
for n in 1 2 3 4; do started_of "$n" "$H" $((5000 - n)) >/dev/null; done
reviewed_round
main_commit src/main.txt "on main"
run_runner
expect "5 rounds and behind main: needs-help, saying so" \
  bash -c "grep -q '^labeled 9 needs-help' '$T/calls/seq' && jq -r '.[-1].body' '$T/gh/comments.json' | grep -q '5 rounds are done, and the branch is behind main'"
result 16 "the Qodo step asks"

# ---- 17. Records ---------------------------------------------------------------------------

# The App's request, settled: the next run records it (result review, the head at the request,
# the answer), and runs a round with Qodo's comment. A later run posts no second record. With
# nothing new after it, the run after that posts Ready with the Qodo reviewed line.
review_setup
ci_green "$H"
reviewed_round
run_runner
req=$(last_request)
q=$(qodo_review "$H" 0 "1. QODO-RECORDED.")
later 660
reset_calls
run_runner
expect "settled: the record's text" [ "$(posted "Qodo reviewed $H for the request $(link "$req"): $(link "$q").")" -eq 1 ]
m=$(marker_starting "Qodo reviewed")
expect "settled: the record's fields" [ "$(jq -c '[.qodo, .head, .result, .answer]' <<<"$m")" = "[$req,\"$H\",\"review\",$q]" ]
expect "settled: at is the request's time" [ "$(jq -r .at <<<"$m")" = "$(jq -r --argjson id "$req" '.[] | select(.id == $id) | .created_at' "$T/gh/comments.json")" ]
expect "settled: a round with Qodo's comment" bash -c "[ \"\$(cat '$T/calls/claude.count')\" = 1 ] && grep -q QODO-RECORDED '$T/calls/claude-1.prompt'"
later 60
reset_calls
run_runner
expect "a later run: no second record" [ "$(starts 'Qodo reviewed')" -eq 1 ]
expect "a later run: Ready, with the Qodo reviewed line" \
  bash -c "[ \"\$(grep -c '^comment [0-9]* Ready for review by the user.\$' '$T/calls/seq')\" = 1 ] && jq -r '.[-1].body' '$T/gh/comments.json' | grep -qxF 'Qodo reviewed $H ($(link "$q")), and the rounds since have handled its findings.'"
# A skip after the request: the record says skip, no round, and Ready with the skip line in the
# same run. No second request, even after a code change and a round.
review_setup
ci_green "$H"
reviewed_round
run_runner
req=$(last_request)
k=$(comment "$QODO" "Qodo did not complete this review — the change was judged trivial. SKIP-TEXT" 0)
later 60
reset_calls
run_runner
expect "a skip: the record" [ "$(posted "Qodo didn't review $H for the request $(link "$req"): it skipped or posted a notice, $(link "$k").")/$(marker_starting "Qodo didn't review" | jq -r .result)" = "1/skip" ]
expect "a skip: no round, Ready with the skip line" \
  bash -c "[ ! -e '$T/calls/claude.count' ] && jq -r '.[-1].body' '$T/gh/comments.json' | grep -qxF \"Qodo didn't review: it skipped or posted a notice for the request $(link "$req") ($(link "$k")). Merging without Qodo's review is your call.\""
H2=$(push_commit "feat(server): more")
pushed_at "$H2" 0
ci_green "$H2" 0
later 60
reset_calls
run_runner
later 60
reset_calls
run_runner
expect "a skip: after a code change and a round, no second request, Ready on the new head" \
  [ "$(app_requests)/$(posted 'Ready for review by the user.')" = "1/1" ]
# Qodo's review of the head, and a skip after it (another login's request, say): the record says
# review.
review_setup
ci_green "$H"
reviewed_round
run_runner
req=$(last_request)
q=$(qodo_review "$H" 0)
comment "$QODO" "Qodo did not complete this review — the change was judged trivial. SKIP-TEXT" 0 >/dev/null
later 660
reset_calls
run_runner
expect "a review, then a skip: the record says review" [ "$(marker_starting "Qodo reviewed" | jq -r '"\(.result) \(.answer)"')" = "review $q" ]
# The owner's request, then a stranger's, and a skip after the stranger's: the skip answers the
# stranger's request, so the owner's is still pending (no record, nothing posted).
review_setup
ci_green "$H"
reviewed_round
comment JD-cookie "/agentic_review" 50 >/dev/null
comment stranger "/agentic_review" 40 >/dev/null
comment "$QODO" "Qodo did not complete this review — the change was judged trivial. SKIP-TEXT" 30 >/dev/null
run_runner
expect "a skip after a stranger's later request: the owner's request is still pending" bash -c "[ '$rc' = 0 ] && grep -q 'is pending' '$T/out' && ! grep -q '^comment' '$T/calls/seq'"
# The owner's request, Qodo's skip, and a stranger's request, all in the same second, in that
# order: the skip came before the stranger's request, so it answers the owner's.
review_setup
ci_green "$H"
reviewed_round
comment JD-cookie "/agentic_review" 50 >/dev/null
comment "$QODO" "Qodo did not complete this review — the change was judged trivial. SKIP-TEXT" 50 >/dev/null
comment stranger "/agentic_review" 50 >/dev/null
run_runner
expect "a skip in the same second as a later request, before it: the owner's request is recorded skip" [ "$(marker_starting "Qodo didn't review" | jq -r .result)" = skip ]
# No answer, the request 61 minutes old: the record says none, and Ready with its line.
review_setup
ci_green "$H"
reviewed_round
run_runner
req=$(last_request)
later 3660
reset_calls
run_runner
expect "no answer: the none record" [ "$(posted "Qodo didn't answer the request $(link "$req") within 60 minutes.")/$(marker_starting "Qodo didn't answer" | jq -r '"\(.result) \(.answer)"')" = "1/none null" ]
expect "no answer: Ready with its line, no second request" \
  bash -c "[ \"\$(grep -c '^comment [0-9]* /agentic_review\$' '$T/calls/seq')\" = 0 ] && jq -r '.[-1].body' '$T/gh/comments.json' | grep -qxF \"Qodo didn't answer the request $(link "$req") within 60 minutes. Merging without Qodo's review is your call.\""
# After a review record of A, Qodo's comment rewritten to name a later head B (its self-edit on a
# push): the record still names A, and the second-request test runs with A (B changes code, so
# it asks).
review_setup
ci_green "$H"
comment JD-cookie "/agentic_review" 1500 >/dev/null
q=$(qodo_review "$H" 900)
run_runner
expect "the self-edit case: recorded with A" [ "$(marker_starting "Qodo reviewed" | jq -r .head)" = "$H" ]
H2=$(push_commit "feat(server): B")
pushed_at "$H2" 0
ci_green "$H2" 0
rename_marker "$q" "$H2" 0
later 60
reset_calls
run_runner
later 60
reset_calls
run_runner
expect "the self-edit case: still one record, of A" [ "$(starts 'Qodo reviewed')/$(marker_starting "Qodo reviewed" | jq -r .head)" = "1/$H" ]
expect "the self-edit case: the test runs with A, and asks" [ "$(posted /agentic_review)" -eq 1 ]
# A held push (step 1): the request settled, the run records it before it pushes. The next run,
# with Qodo's comment rewritten to name the pushed head, isn't held, and runs a round.
review_setup
ci_green "$H"
round_agent default "$FIX
jq --arg t \"\$AGENT_RUN_NOW\" '. + [{id: 8000, user: {login: \"JD-cookie\"}, body: \"/agentic_review\", created_at: \$t, updated_at: \$t}]' \"\$STUB_T/gh/comments.json\" >\"\$STUB_T/gh/c.tmp\" && mv \"\$STUB_T/gh/c.tmp\" \"\$STUB_T/gh/comments.json\""
run_runner
round_agent default
expect "held: no push yet" [ "$(branch_head)" = "$H" ]
q=$(qodo_review "$H" 0 "1. QODO-HELD.")
later 660
echo log >"$T/push.mode"
reset_calls
run_runner
rm -f "$T/push.mode"
H2=$(branch_head)
expect "held: the record, then the push" \
  bash -c "[ '$H2' != '$H' ] && grep -n '^comment [0-9]* Qodo reviewed $H \|^push log' '$T/calls/seq' | head -n 1 | grep -q 'Qodo reviewed'"
pushed_at "$H2" 0
ci_green "$H2" 0
rename_marker "$q" "$H2" 0
later 60
reset_calls
run_runner
expect "held: the next run isn't held, and runs a round" bash -c "! grep -q 'is pending' '$T/out' && [ \"\$(cat '$T/calls/claude.count')\" = 1 ]"
# Within one run: no request at step 2's read, then an owner's request posted and settled while the
# agent runs (dated before the run): the run records it before the round's push.
review_setup
ci_green "$H"
round_agent default "$FIX
jq --arg c \"$(ago 1500)\" --arg u \"$(ago 900)\" --rawfile q '$T/qodo-body' '. + [{id: 8200, user: {login: \"JD-cookie\"}, body: \"/agentic_review\", created_at: \$c, updated_at: \$c}, {id: 8201, user: {login: \"$QODO\"}, body: \$q, created_at: \$u, updated_at: \$u}]' \"\$STUB_T/gh/comments.json\" >\"\$STUB_T/gh/c.tmp\" && mv \"\$STUB_T/gh/c.tmp\" \"\$STUB_T/gh/comments.json\""
sed -E "s#(<!-- https://github.com/JD-cookie/Test01/commit/)[0-9a-f]{40}( -->)#\1$H\2#" "$qodo_fixtures/qodo-review-pr32.md" >"$T/qodo-body"
echo log >"$T/push.mode"
run_runner
rm -f "$T/push.mode"
expect "within one run: the record, then the round's push" \
  bash -c "[ '$(branch_head)' != '$H' ] && grep -n '^comment [0-9]* Qodo reviewed $H \|^push log' '$T/calls/seq' | head -n 1 | grep -q 'Qodo reviewed'"
# The App's request deleted after its record: still counted. With one more counted request, no
# third is posted, and the run posts Ready.
review_setup
ci_green "$H"
reviewed_round
r1=$(comment "jd-cookie-agent[bot]" "/agentic_review" 50)
qodo_rec "$r1" 50 "$H" none null 40 >/dev/null
delete_comment "$r1"
r2=$(comment JD-cookie "/agentic_review" 30)
qodo_rec "$r2" 30 "$H" none null 20 >/dev/null
run_runner
expect "a deleted, recorded request: still counted, no third, Ready" \
  [ "$(posted /agentic_review)/$(posted 'Ready for review by the user.')" = "0/1" ]
result 17 "the Qodo records"

# ---- 18. The second request ----------------------------------------------------------------

# second_case <kind>: one review record of A (the build's head), and an agent-reviewed head B, up
# to date with main, with CI green: B per kind. Then the deciding run.
second_case() {
  review_setup
  A=$H
  ci_green "$A"
  local req q
  req=$(comment JD-cookie "/agentic_review" 1500)
  q=$(qodo_review "$A" 900)
  QA=$q
  local r=$A
  [ "$1" != missing ] || r=0123456789abcdef0123456789abcdef01234567
  qodo_rec "$req" 1500 "$r" review "$q" 800 >/dev/null
  case $1 in
    code) B=$(push_file scripts/x.sh "echo code") ;;
    docs) B=$(push_file docs/x.md "more docs") ;;
    merge)
      main_commit server/x.ts "export const x = 1;"
      git -C "$T/claimer" fetch -q origin && git -C "$T/claimer" reset -q --hard origin/0042-thing
      git -C "$T/claimer" -c user.name=x -c user.email=x@example.invalid merge -q --no-edit origin/main
      git -C "$T/claimer" push -q origin 0042-thing
      B=$(branch_head) ;;
    conflict)
      main_commit src/file.txt "main's line"
      git -C "$T/claimer" fetch -q origin && git -C "$T/claimer" reset -q --hard origin/0042-thing
      git -C "$T/claimer" -c user.name=x -c user.email=x@example.invalid merge -q --no-edit origin/main >/dev/null 2>&1 || true
      printf 'one\nfeat(server): the build\nmain'"'"'s line\n' >"$T/claimer/src/file.txt"
      git -C "$T/claimer" add -A && git -C "$T/claimer" -c user.name=x -c user.email=x@example.invalid commit -q --no-edit
      git -C "$T/claimer" push -q origin 0042-thing
      B=$(branch_head) ;;
    missing) B=$A ;;
  esac
  if [ "$B" != "$A" ]; then pushed_at "$B" 600; ci_green "$B" 500; fi
  reviewed_round
  run_runner
}
# Code changed after the review: a second request. After its answer, its record, and a round that
# changes nothing, Ready, and never a third request, even after another code change.
second_case code
expect "code changed: a second request" [ "$(posted /agentic_review)" -eq 1 ]
rename_marker "$QA" "$B" 0
later 660
reset_calls
run_runner
expect "the second answer: recorded, a round with it" [ "$(posted "Qodo reviewed $B for the request $(link "$(last_request)"): $(link "$QA").")/$(claude_calls)" = "1/1" ]
later 60
reset_calls
run_runner
expect "two requests: Ready with the Qodo reviewed line" \
  bash -c "jq -r '.[-1].body' '$T/gh/comments.json' | grep -qxF 'Qodo reviewed $B ($(link "$QA")), and the rounds since have handled its findings.'"
C=$(push_file scripts/x.sh "echo more")
pushed_at "$C" 0
ci_green "$C" 0
later 60
reset_calls
run_runner
later 60
reset_calls
run_runner
expect "two requests and more code: no third, Ready with the changed line" \
  bash -c "[ '$(app_requests)' = 1 ] && jq -r '.[-1].body' '$T/gh/comments.json' | grep -qxF \"Qodo's last review was of $B ($(link "$QA")). Code outside docs/ changed after it, and Qodo isn't asked a third time.\""
# Only docs changed: no request, Ready with the Qodo reviewed line, of A.
second_case docs
expect "docs only: no request, Ready of A" \
  bash -c "[ \"\$(grep -c '^comment [0-9]* /agentic_review\$' '$T/calls/seq')\" = 0 ] && jq -r '.[-1].body' '$T/gh/comments.json' | grep -qxF 'Qodo reviewed $A ($(link "$QA")), and the rounds since have handled its findings.'"
# A merge of main that changes server/x.ts: no request.
second_case merge
expect "a merge of main: no request, Ready" [ "$(posted /agentic_review)/$(posted 'Ready for review by the user.')" = "0/1" ]
# A and the main that B contains conflict (B resolved it): a second request.
second_case conflict
expect "a conflict with main: a second request" [ "$(posted /agentic_review)" -eq 1 ]
# The record's head isn't in the clone: needs-help, with the reason.
second_case missing
expect "the reviewed commit missing: needs-help with the reason" \
  bash -c "grep -q '^labeled 9 needs-help' '$T/calls/seq' && jq -r '.[-1].body' '$T/gh/comments.json' | grep -qF \"Couldn't tell whether code changed after Qodo's review of 0123456789abcdef0123456789abcdef01234567.\""
result 18 "the second request"

# ---- 19. The round count -------------------------------------------------------------------

# 5 rounds started before the owner's request, the request settled with a finding: round 1, no
# needs-help. 5 rounds after the request: needs-help. 5 before a stranger's request: needs-help.
# 5 before the App's request, deleted after its record: round 1, counted from the record's at.
for kind in owner after stranger deleted; do
  review_setup
  ci_green "$H"
  if [ "$kind" = after ]; then
    r=$(comment JD-cookie "/agentic_review" 3000)
    qodo_rec "$r" 3000 "$H" none null 2900 >/dev/null
    for n in 1 2 3 4 5; do started_of "$n" "$H" $((2500 - n)) >/dev/null; done
  else
    for n in 1 2 3 4 5; do started_of "$n" "$H" $((5000 - n)) >/dev/null; done
    case $kind in
      owner) comment JD-cookie "/agentic_review" 1500 >/dev/null; qodo_review "$H" 900 "1. QODO-COUNT." >/dev/null ;;
      stranger) comment stranger "/agentic_review" 1500 >/dev/null ;;
      deleted)
        r=$(comment "jd-cookie-agent[bot]" "/agentic_review" 1500)
        qodo_rec "$r" 1500 "$H" none null 1400 >/dev/null
        delete_comment "$r" ;;
    esac
  fi
  run_runner
  case $kind in
    owner | deleted) expect "[$kind] 5 rounds before the request: round 1, no needs-help" bash -c "[ \"\$(grep -c '^comment [0-9]* Agent round 1 started\$' '$T/calls/seq')\" = 1 ] && ! grep -q '^labeled' '$T/calls/seq'" ;;
    *) expect "[$kind] 5 rounds counted: needs-help" bash -c "grep -q '^labeled 9 needs-help' '$T/calls/seq' && jq -r '.[-1].body' '$T/gh/comments.json' | grep -q 'The review still has findings after 5 rounds.'" ;;
  esac
done
result 19 "the round count starts again at each counted request"

# ---- 20. Ready -----------------------------------------------------------------------------

# One review record and nothing new: Ready once per head, with the Qodo reviewed line; a later run
# on the same head posts nothing.
review_setup
ci_green "$H"
r=$(comment JD-cookie "/agentic_review" 1500)
q=$(qodo_review "$H" 900)
qodo_rec "$r" 1500 "$H" review "$q" 800 >/dev/null
reviewed_round
run_runner
expect "Ready: once, with the Qodo reviewed line" \
  bash -c "[ \"\$(grep -c '^comment [0-9]* Ready for review by the user.\$' '$T/calls/seq')\" = 1 ] && jq -r '.[-1].body' '$T/gh/comments.json' | grep -qxF 'Qodo reviewed $H ($(link "$q")), and the rounds since have handled its findings.'"
expect "Ready: its marker names the head" [ "$(marker_of 'Ready for review by the user.' | jq -r .ready)" = "$H" ]
later 60
reset_calls
run_runner
expect "Ready: a later run on the same head posts nothing" quiet
expect "Ready: a later run doesn't run the second-request test again" [ ! -e "$(run_dir)/qodo-test.out" ]
result 20 "Ready, with a line on Qodo's review"

# ---- The timer: helpers --------------------------------------------------------------------

# Checks 21 to 23 are the timer's (ticket 0015's checks 1 to 3). A case runs
# scripts/agent-timer.sh from a scratch checkout, "the user's" ($T/user), whose origin
# ($T/torigin.git) has the working tree's scripts/ and .agents/ on main, so the copy and the
# unit templates are the code under test. HOME is $T/home for it, so the units folder is
# $T/home/.config/systemd/user. The systemctl stub keeps what systemd would know in $T/sd: the
# units it loaded at the last daemon-reload (loaded/), which are enabled and active, a verb to
# fail ($T/sd/fail), the manager's XDG_RUNTIME_DIR ($T/sd/runtime), its UnitPath
# ($T/sd/unitpath), and each unit's drop-ins ($T/sd/dropins-<unit>). The loginctl stub prints
# Linger=yes, or $T/sd/linger.
timer_stubs() {
  mkdir -p "$T/sd/loaded" "$T/home"
  cat >"$T/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
SD=$STUB_T/sd
printf '%s\n' "$*" >>"$STUB_T/calls/systemctl"
[ "${1:-}" = --user ] || { echo "systemctl stub: only --user" >&2; exit 1; }
shift
verb=$1; shift
echo "systemctl $verb" >>"$STUB_T/calls/seq"
if [ "$verb" = "$(cat "$SD/fail" 2>/dev/null)" ]; then echo "systemctl stub: $verb failed" >&2; exit 1; fi
units=$STUB_T/home/.config/systemd/user
prop() { # prop <unit> <key>
  local f=$units/$1 l=$SD/loaded/$1
  case $2 in
    LoadState) if [ -f "$l" ]; then echo loaded; else echo not-found; fi ;;
    NeedDaemonReload) if [ -f "$f" ] || [ -f "$l" ]; then if cmp -s "$f" "$l"; then echo no; else echo yes; fi; else echo no; fi ;;
    UnitFileState) if [ ! -f "$l" ]; then echo; elif [ -e "$SD/enabled-$1" ]; then echo enabled; else echo disabled; fi ;;
    ActiveState) if [ -e "$SD/active-$1" ]; then echo active; else echo inactive; fi ;;
    Result) echo success ;;
    ExecMainStatus) echo 0 ;;
    DropInPaths) cat "$SD/dropins-$1" 2>/dev/null || echo ;;
    FragmentPath) if [ -f "$SD/fragment-$1" ]; then cat "$SD/fragment-$1"; elif [ -f "$l" ]; then echo "$f"; else echo; fi ;;
    UnitPath) cat "$SD/unitpath" 2>/dev/null || echo "$units /etc/systemd/user /usr/lib/systemd/user" ;;
  esac
}
case $verb in
  show-environment)
    echo "HOME=$STUB_T/home"
    echo "XDG_RUNTIME_DIR=$(cat "$SD/runtime" 2>/dev/null || echo "$XDG_RUNTIME_DIR")" ;;
  daemon-reload)
    rm -f "$SD/loaded/"*
    for f in "$units"/jd-cookie-agent.*; do [ ! -f "$f" ] || cp "$f" "$SD/loaded/"; done ;;
  enable)
    u=${*: -1}
    # The first run starts at once, so the runner's lock must be free here.
    if flock -n "$XDG_RUNTIME_DIR/jd-cookie-agent.lock" true; then echo free; else echo held; fi >"$SD/enable-lock"
    [ -f "$SD/loaded/$u" ] || { echo "Failed to enable unit: Unit $u does not exist" >&2; exit 1; }
    touch "$SD/enabled-$u" "$SD/active-$u" ;;
  disable)
    u=${*: -1}
    [ -f "$SD/loaded/$u" ] || { echo "Failed to disable unit: Unit $u does not exist" >&2; exit 1; }
    rm -f "$SD/enabled-$u" "$SD/active-$u" ;;
  stop)
    # As systemd's: exits 0 for a unit that isn't loaded.
    rm -f "$SD/active-${*: -1}" ;;
  show)
    value=no keys=() unit=
    while [ $# -gt 0 ]; do
      case $1 in -p) keys+=("$2"); shift ;; --value) value=yes ;; *) unit=$1 ;; esac
      shift
    done
    for k in "${keys[@]}"; do
      v=$(prop "$unit" "$k")
      if [ "$value" = yes ]; then echo "$v"; else echo "$k=$v"; fi
    done ;;
  list-timers) echo "NEXT LEFT LAST PASSED UNIT ACTIVATES"; echo "- - - - jd-cookie-agent.timer jd-cookie-agent.service" ;;
  *) echo "systemctl stub: $verb isn't expected" >&2; exit 1 ;;
esac
EOF
  cat >"$T/bin/loginctl" <<'EOF'
#!/usr/bin/env bash
echo "Linger=$(cat "$STUB_T/sd/linger" 2>/dev/null || echo yes)"
EOF
  chmod +x "$T/bin/systemctl" "$T/bin/loginctl"
}

# timer_setup [backlog status]: setup, the stubs, and the user's checkout on main.
timer_setup() {
  setup "${1:-ready}"
  timer_stubs
  local s=$T/tseed
  git init -q -b main "$s"
  cp -R "$repo/scripts" "$repo/.agents" "$s/"
  git -C "$s" add -A
  git -C "$s" -c user.name=t -c user.email=t@example.invalid commit -q -m "chore: main"
  git clone -q --bare "$s" "$T/torigin.git"
  git clone -q "$T/torigin.git" "$T/user"
  TIMER=$T/user/scripts/agent-timer.sh
  UNITS=$T/home/.config/systemd/user
  BIN=$XDG_DATA_HOME/jd-cookie-agent/bin
  MAIN=$(git -C "$T/torigin.git" rev-parse main)
}
# run_timer <subcommand>: leaves its exit code in $rc and its output in $T/out.
run_timer() {
  rc=0
  (cd "$T/user" && HOME=$T/home timeout 300 "$TIMER" "$@") >"$T/out" 2>&1 || rc=$?
}
# A commit on the user's origin's main, from a fresh clone: commit_main <file> <text>.
commit_main() {
  local w=$T/mainwork
  rm -rf "$w"
  git clone -q "$T/torigin.git" "$w"
  printf '%s\n' "$2" >>"$w/$1"
  git -C "$w" add -A
  git -C "$w" -c user.name=t -c user.email=t@example.invalid commit -q -m "chore: $1"
  git -C "$w" push -q origin HEAD:main
}
# snap: the copy and the units, so a case can check that a stop changed nothing.
snap() {
  {
    [ ! -d "$BIN" ] || (cd "$BIN" && find . -printf '%P %y %m\n' | sort && find . -type f -exec md5sum {} + | sort)
    [ ! -d "$UNITS" ] || (cd "$UNITS" && find . -type f -exec md5sum {} + | sort)
    [ ! -e "$XDG_DATA_HOME/jd-cookie-agent/bin.new" ] || echo "bin.new"
  } | md5sum
}
# hold <lock file>: another process holds the lock until release.
hold() {
  flock "$1" sleep 120 &
  holder=$!
  while flock -n "$1" true; do sleep 0.1; done
}
release() { pkill -P "$holder" 2>/dev/null; kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null; }
# stopped <what>: the last run exited 1, and changed nothing since $before.
stopped() {
  expect "$1: exit 1 (got $rc)" [ "$rc" -eq 1 ]
  expect "$1: nothing changed" [ "$(snap)" = "$before" ]
}

# ---- 21. Install and uninstall -------------------------------------------------------------

timer_setup
mkdir -p "$T/pct%dir"
PATH="$T/bin:$T/pct%dir:$ORIG_PATH" run_timer install
expect "install: exit 0 (got $rc)" [ "$rc" -eq 0 ]
expect "install: the service unit" [ -f "$UNITS/jd-cookie-agent.service" ]
expect "install: the timer unit" [ -f "$UNITS/jd-cookie-agent.timer" ]
expect "install: the copy's runner, executable with the archive's mode" [ "$(stat -c %a "$BIN/scripts/agent-run.sh")" = 775 ]
expect "install: the copy's settings" [ -f "$BIN/scripts/agent-run/settings.json" ]
expect "install: the copy's reviewers.md" [ -f "$BIN/.agents/skills/refine-ticket/reviewers.md" ]
expect "install: commit.txt is main's" [ "$(cat "$BIN/commit.txt" 2>/dev/null)" = "$MAIN" ]
expect "install: no bin.new" [ ! -e "$XDG_DATA_HOME/jd-cookie-agent/bin.new" ]
expect "install: daemon-reload, then enable --now" bash -c "grep -x -- '--user daemon-reload' '$T/calls/systemctl' && [ \"\$(grep -n -- '--user daemon-reload\\|--user enable --now jd-cookie-agent.timer' '$T/calls/systemctl' | cut -d: -f2 | tr '\n' ' ')\" = '--user daemon-reload --user enable --now jd-cookie-agent.timer ' ]"
expect "install: the runner's lock is free at enable" [ "$(cat "$T/sd/enable-lock" 2>/dev/null)" = free ]
expect "the service: Type=oneshot" grep -qx 'Type=oneshot' "$UNITS/jd-cookie-agent.service"
expect "the service: TimeoutStartSec=5h" grep -qx 'TimeoutStartSec=5h' "$UNITS/jd-cookie-agent.service"
expect "the service: ExecStart is the copy's runner" grep -qxF "ExecStart=$BIN/scripts/agent-run.sh" "$UNITS/jd-cookie-agent.service"
for v in XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME; do
  expect "the service: $v" grep -qxF "Environment=\"$v=${!v}\"" "$UNITS/jd-cookie-agent.service"
done
expect "the service: GH_CONFIG_DIR, the shell's" grep -qxF "Environment=\"GH_CONFIG_DIR=$GH_CONFIG_DIR\"" "$UNITS/jd-cookie-agent.service"
expect "the service: PATH, with % written %%" grep -qxF "Environment=\"PATH=$T/bin:$T/pct%%dir:$ORIG_PATH\"" "$UNITS/jd-cookie-agent.service"
expect "the service: no placeholder left" bash -c "! grep -q '{{' '$UNITS/jd-cookie-agent.service' '$UNITS/jd-cookie-agent.timer'"
for l in OnBootSec=5min OnUnitInactiveSec=15min WantedBy=timers.target; do
  expect "the timer: $l" grep -qx "$l" "$UNITS/jd-cookie-agent.timer"
done
sa=$(PATH=$ORIG_PATH command -v systemd-analyze || true)
if [ -z "$sa" ] || [ "${AGENT_RUN_IN_SANDBOX:-}" = 1 ]; then
  skip 21 "systemd-analyze verify of the units: no systemd-analyze here, or inside the runner's sandbox"
else
  vout=$("$sa" verify "$UNITS/jd-cookie-agent.service" "$UNITS/jd-cookie-agent.timer" 2>&1); vrc=$?
  expect "systemd-analyze verify: exit 0 (got $vrc: $vout)" [ "$vrc" -eq 0 ]
  expect "systemd-analyze verify: nothing about the units ($vout)" bash -c "! grep -q 'jd-cookie-agent\\.' <<<'$(tr "'" ' ' <<<"$vout")'"
fi
mkdir -p "$XDG_STATE_HOME/jd-cookie-agent/logs"
: >"$T/calls/systemctl"
run_timer uninstall
expect "uninstall: exit 0 (got $rc)" [ "$rc" -eq 0 ]
expect "uninstall: disable --now" grep -qx -- '--user disable --now jd-cookie-agent.timer' "$T/calls/systemctl"
expect "uninstall: the service unit is gone" [ ! -e "$UNITS/jd-cookie-agent.service" ]
expect "uninstall: the timer unit is gone" [ ! -e "$UNITS/jd-cookie-agent.timer" ]
expect "uninstall: the copy is gone" [ ! -e "$BIN" ]
expect "uninstall: the state folder stays" [ -d "$XDG_STATE_HOME/jd-cookie-agent/logs" ]
: >"$T/calls/systemctl"
run_timer uninstall
expect "a second uninstall: exit 0, no disable" bash -c "[ '$rc' = 0 ] && ! grep -q disable '$T/calls/systemctl'"
mkdir -p "$BIN/scripts"
run_timer uninstall
expect "uninstall with only bin/ left: exit 0, bin/ removed" bash -c "[ '$rc' = 0 ] && [ ! -e '$BIN' ]"
# The timer's file removed by hand while enabled and active: uninstall skips disable, stops the
# timer instead, and still removes the link enable made.
run_timer install
mkdir -p "$UNITS/timers.target.wants"
ln -s "$UNITS/jd-cookie-agent.timer" "$UNITS/timers.target.wants/jd-cookie-agent.timer"
rm "$UNITS/jd-cookie-agent.timer"
: >"$T/calls/systemctl"
run_timer uninstall
expect "the timer's file gone: uninstall removes the enable link" bash -c "[ '$rc' = 0 ] && [ ! -L '$UNITS/timers.target.wants/jd-cookie-agent.timer' ]"
expect "the timer's file gone: uninstall stops the timer, without disable" bash -c "grep -qx -- '--user stop jd-cookie-agent.timer' '$T/calls/systemctl' && ! grep -q disable '$T/calls/systemctl' && [ ! -e '$T/sd/active-jd-cookie-agent.timer' ]"
# The folders the service gets, not the lines' text: the same folders in unquoted lines pass, and
# install writes its own lines again; with no lines, the service gets the defaults under HOME,
# which aren't this shell's.
run_timer install
sed -i 's/^Environment="\(XDG_[A-Z_]*=[^"]*\)"$/Environment=\1/' "$UNITS/jd-cookie-agent.service"
expect "unquoted lines: the edit made them" grep -qx "Environment=XDG_DATA_HOME=$XDG_DATA_HOME" "$UNITS/jd-cookie-agent.service"
run_timer status
expect "the same folders in unquoted lines: status goes on" bash -c "[ '$rc' = 0 ] && ! grep -q 'other folders' '$T/out'"
run_timer install
expect "the same folders in unquoted lines: install goes on, and writes its own lines" bash -c "[ '$rc' = 0 ] && grep -qxF 'Environment=\"XDG_DATA_HOME=$XDG_DATA_HOME\"' '$UNITS/jd-cookie-agent.service'"
sed -i '/^Environment="XDG_/d' "$UNITS/jd-cookie-agent.service"
before=$(snap)
run_timer install
stopped "no XDG lines: the service gets the defaults: install"
expect "no XDG lines: install names the default" grep -qF "XDG_CONFIG_HOME=$T/home/.config for the service" "$T/out"
# An EnvironmentFile= could set them: the folders can't be told.
rm -rf "$UNITS" "$BIN"
mkdir -p "$UNITS"
run_timer install
echo "EnvironmentFile=$T/env" >>"$UNITS/jd-cookie-agent.service"
before=$(snap)
for c in install uninstall status; do
  run_timer "$c"
  stopped "an EnvironmentFile= line: $c"
  expect "an EnvironmentFile= line: $c says so" grep -q "can't tell which folders the installed service uses" "$T/out"
done
rm -rf "$UNITS" "$BIN"

# Nothing installed: uninstall exits 0 without disable.
timer_setup
run_timer uninstall
expect "uninstall with nothing installed: exit 0, no disable" bash -c "[ '$rc' = 0 ] && ! grep -q disable '$T/calls/systemctl'"

# Stops: each exits 1 and changes nothing.
timer_setup
chmod 644 "$T/config/jd-cookie-agent/app.pem"
before=$(snap)
run_timer check
stopped "app.pem 644: check"
expect "app.pem 644: check says why" grep -q 'app.pem has mode 644' "$T/out"
run_timer install
stopped "app.pem 644: install"
expect "app.pem 644: install says why" grep -q 'app.pem has mode 644' "$T/out"

timer_setup
mv "$T/torigin.git" "$T/torigin.moved"
before=$(snap)
run_timer install
stopped "the fetch fails: install"
expect "the fetch fails: install says so" grep -q "couldn't fetch origin" "$T/out"

timer_setup
export XDG_DATA_HOME="$T/data dir"
BIN=$XDG_DATA_HOME/jd-cookie-agent/bin
before=$(snap)
for c in check install; do
  run_timer "$c"
  stopped "a space in XDG_DATA_HOME: $c"
  expect "a space in XDG_DATA_HOME: $c names the path" grep -qF "the data folder's path has characters the unit can't hold: $BIN" "$T/out"
done

timer_setup
export XDG_STATE_HOME=relative/state
before=$(snap)
for c in check install; do
  run_timer "$c"
  stopped "a relative XDG_STATE_HOME: $c"
  expect "a relative XDG_STATE_HOME: $c names it" grep -q 'XDG_STATE_HOME must be an absolute path: relative/state' "$T/out"
done

timer_setup
run_timer install
echo /run/user/elsewhere >"$T/sd/runtime"
before=$(snap)
for c in check install uninstall status; do
  run_timer "$c"
  stopped "another XDG_RUNTIME_DIR for the manager: $c"
  expect "another XDG_RUNTIME_DIR for the manager: $c says why" grep -q "for the user manager" "$T/out"
done
rm -f "$T/sd/runtime"

# The installed service was written with another XDG_DATA_HOME.
sed -i "s#^Environment=\"XDG_DATA_HOME=.*#Environment=\"XDG_DATA_HOME=$T/other\"#" "$UNITS/jd-cookie-agent.service"
before=$(snap)
for c in install uninstall status; do
  run_timer "$c"
  stopped "installed with other folders: $c"
  expect "installed with other folders: $c says so" grep -q 'the timer was installed with other folders' "$T/out"
done

# The same, with the other folder set by an unquoted line, which systemd reads too.
sed -i '/^Environment="XDG_/d' "$UNITS/jd-cookie-agent.service"
echo "Environment=XDG_DATA_HOME=$T/other" >>"$UNITS/jd-cookie-agent.service"
before=$(snap)
for c in uninstall status; do
  run_timer "$c"
  stopped "installed with other folders, unquoted: $c"
  expect "installed with other folders, unquoted: $c says so" grep -q 'the timer was installed with other folders' "$T/out"
done

# main's template has a placeholder this script doesn't know: check fails too, not only install.
timer_setup
commit_main scripts/agent-timer/jd-cookie-agent.timer 'Description={{NOPE}}'
before=$(snap)
run_timer check
stopped "a template with an unknown placeholder: check"
expect "a template with an unknown placeholder: check says so" bash -c "grep -q 'unknown placeholder {{NOPE}}' '$T/out' && grep -q \"FAIL: couldn't render origin/main's unit templates\" '$T/out'"
run_timer install
stopped "a template with an unknown placeholder: install"

# The runner's lock held: install and uninstall stop before anything else, install before its
# fetch.
timer_setup
run_timer install
commit_main scripts/later.txt later
fetched=$(git -C "$T/user" rev-parse origin/main)
hold "$XDG_RUNTIME_DIR/jd-cookie-agent.lock"
before=$(snap)
run_timer install
stopped "a run holds the lock: install"
expect "a run holds the lock: install says so" grep -q 'A run is going: run install again when it ends' "$T/out"
expect "a run holds the lock: install didn't fetch" [ "$(git -C "$T/user" rev-parse origin/main)" = "$fetched" ]
run_timer uninstall
stopped "a run holds the lock: uninstall"
expect "a run holds the lock: uninstall says so" grep -q 'A run is going: the timer is stopped, but its units and the copy are left: run uninstall again when the run ends' "$T/out"
release

# The timer's own lock held: install and uninstall stop.
hold "$XDG_RUNTIME_DIR/jd-cookie-agent-timer.lock"
before=$(snap)
for c in install uninstall; do
  run_timer "$c"
  stopped "another install or uninstall: $c"
  expect "another install or uninstall: $c says so" grep -q 'Another install or uninstall is going' "$T/out"
done
release

# daemon-reload fails on a first install: the message; status says the units match, and that
# the timer isn't on (systemd hasn't loaded them: NeedDaemonReload=yes). A second install works.
timer_setup
echo daemon-reload >"$T/sd/fail"
run_timer install
expect "daemon-reload fails: exit 1, with the message" bash -c "[ '$rc' = 1 ] && grep -q 'The copy is updated, but the units may not be' '$T/out'"
rm -f "$T/sd/fail"
run_timer status
expect "daemon-reload failed: status says the units match" grep -qx 'the units match' "$T/out"
expect "daemon-reload failed: status says the timer isn't on" grep -qx "the timer isn't loaded, enabled, and active: run install" "$T/out"
run_timer install
run_timer status
expect "install again: the timer is on" bash -c "[ '$rc' = 0 ] && grep -qx 'the timer is on' '$T/out'"
# Only the service is changed, and its reload fails: NeedDaemonReload=yes on the service only.
mkdir -p "$T/extra"
echo daemon-reload >"$T/sd/fail"
PATH="$T/bin:$T/extra:$ORIG_PATH" run_timer install
expect "the service's reload fails: exit 1, with the message" bash -c "[ '$rc' = 1 ] && grep -q 'The copy is updated, but the units may not be' '$T/out'"
rm -f "$T/sd/fail"
PATH="$T/bin:$T/extra:$ORIG_PATH" run_timer status
expect "the service's reload failed: the timer's own NeedDaemonReload is no" grep -q '^timer: .*NeedDaemonReload=no' "$T/out"
expect "the service's reload failed: the units match, the timer isn't on" bash -c "grep -qx 'the units match' '$T/out' && grep -qx \"the timer isn't loaded, enabled, and active: run install\" '$T/out'"
# enable fails: the same message.
timer_setup
echo enable >"$T/sd/fail"
run_timer install
expect "enable fails: exit 1, with the message" bash -c "[ '$rc' = 1 ] && grep -q 'The copy is updated, but the units may not be' '$T/out'"

# Linger off: a warning, exit 0. A UnitPath without the units folder: exit 1.
timer_setup
echo no >"$T/sd/linger"
run_timer check
expect "linger off: check exits 0 (got $rc)" [ "$rc" -eq 0 ]
expect "linger off: check says what to run" grep -q 'sudo loginctl enable-linger' "$T/out"
echo "/etc/systemd/user /usr/lib/systemd/user" >"$T/sd/unitpath"
run_timer check
expect "a UnitPath without the units folder: check exits 1" bash -c "[ '$rc' = 1 ] && grep -q \"isn't in the user manager's UnitPath\" '$T/out'"
result 21 "the timer: install, uninstall, their stops, and recovering"

# ---- 22. The copy is origin/main's ---------------------------------------------------------

# The user's checkout is on a branch whose settings and timer template differ from main's, with
# an uncommitted change to the runner: the copy and the units are still main's.
timer_setup
git -C "$T/user" switch -q -c mine
jq '. + {"BRANCH-ONLY": true}' "$T/user/scripts/agent-run/settings.json" >"$T/s.json" && mv "$T/s.json" "$T/user/scripts/agent-run/settings.json"
sed -i 's/^OnUnitInactiveSec=15min$/OnUnitInactiveSec=99min/' "$T/user/scripts/agent-timer/jd-cookie-agent.timer"
git -C "$T/user" -c user.name=t -c user.email=t@example.invalid commit -q -am "chore: the branch's own"
echo "# BRANCH-EDIT" >>"$T/user/scripts/agent-run.sh"
run_timer install
expect "a branch: install exits 0 (got $rc)" [ "$rc" -eq 0 ]
expect "a branch: the copy's settings are main's" bash -c "git -C '$T/torigin.git' show main:scripts/agent-run/settings.json | cmp -s - '$BIN/scripts/agent-run/settings.json'"
expect "a branch: the copy's runner is main's" bash -c "git -C '$T/torigin.git' show main:scripts/agent-run.sh | cmp -s - '$BIN/scripts/agent-run.sh'"
expect "a branch: the timer unit is from main's template" grep -qx 'OnUnitInactiveSec=15min' "$UNITS/jd-cookie-agent.timer"

# The service's command, with the unit's Environment= values, gives claude main's settings.
envs=()
while IFS= read -r l; do
  l=${l#Environment=\"}; l=${l%\"}
  envs+=("$(sed -e 's/%%/%/g' -e 's/\\"/"/g' -e 's/\\\\/\\/g' <<<"$l")")
done < <(grep '^Environment=' "$UNITS/jd-cookie-agent.service")
cmd=$(sed -n 's/^ExecStart=//p' "$UNITS/jd-cookie-agent.service")
rc=0
(cd / && HOME=$T/home timeout 300 env "${envs[@]}" "$cmd") >"$T/out" 2>&1 || rc=$?
expect "the service's command: claude got --settings" [ -f "$T/calls/claude-1.settings" ]
expect "the service's command: main's settings, not the branch's" bash -c "jq -e '.permissions.allow | index(\"WebSearch\")' '$T/calls/claude-1.settings' && ! grep -q BRANCH-ONLY '$T/calls/claude-1.settings'"

# status: what's installed, and that it all matches.
run_timer status
for l in "installed from $MAIN" "the copy matches $MAIN" "the units match" "the timer is on" "no run is going" "up to date with origin/main (as last fetched)"; do
  expect "status: $l" grep -qxF "$l" "$T/out"
done
hold "$XDG_RUNTIME_DIR/jd-cookie-agent.lock"
run_timer status
expect "status: a run is going" grep -q '^a run is going' "$T/out"
release
# A new commit on main that changes scripts/, once fetched.
commit_main scripts/newer.txt newer
git -C "$T/user" fetch -q origin
run_timer status
expect "status: names main's newer commit" grep -q "^$(git -C "$T/torigin.git" rev-parse --short main) chore: scripts/newer.txt" "$T/out"
expect "status: says to run install" grep -qx 'run install to update' "$T/out"
# umasks: install under one, status under the other.
for m in "077 022" "022 077"; do
  read -r mi ms <<<"$m"
  ( umask "$mi"; run_timer install )
  ( umask "$ms"; run_timer status; cp "$T/out" "$T/out.umask" )
  expect "install under umask $mi, status under $ms: the copy matches" grep -q '^the copy matches' "$T/out.umask"
done
run_timer install
echo "# changed" >>"$BIN/scripts/agent-run/build.md"
run_timer status
expect "a changed file in the copy: the copy differs" grep -q '^the copy differs from .*: run install' "$T/out"
run_timer install
chmod -x "$BIN/scripts/agent-run.sh"
run_timer status
expect "chmod -x on the copy's runner: the copy differs" grep -q '^the copy differs from .*: run install' "$T/out"
run_timer install
sed -i 's/^TimeoutStartSec=5h$/TimeoutStartSec=50h/' "$UNITS/jd-cookie-agent.service"
run_timer status
expect "a changed service file: the units differ" grep -qx 'the units differ: run install' "$T/out"
run_timer install
rm "$UNITS/jd-cookie-agent.timer"
run_timer status
expect "no timer file: the units differ" grep -qx 'the units differ: run install' "$T/out"
run_timer install
sed -i 's/^TimeoutStartSec=5h$/TimeoutStartSec=50h/' "$UNITS/jd-cookie-agent.service" "$BIN/units/jd-cookie-agent.service"
run_timer status
expect "the same change to the service file and bin/units/: the units differ" grep -qx 'the units differ: run install' "$T/out"
run_timer install
echo "$UNITS/jd-cookie-agent.service.d/override.conf" >"$T/sd/dropins-jd-cookie-agent.service"
run_timer status
expect "a drop-in for the service: the units differ" grep -q '^the units differ: drop-ins change them: .*jd-cookie-agent.service.d/override.conf' "$T/out"
echo "/usr/lib/systemd/user/service.d/10-timeout-abort.conf" >"$T/sd/dropins-jd-cookie-agent.service"
run_timer status
expect "a drop-in for every service: the units match" grep -qx 'the units match' "$T/out"
expect "a drop-in for every service: printed" grep -q 'not counted.*10-timeout-abort.conf' "$T/out"
echo "$UNITS/jd-cookie-.service.d/x.conf" >"$T/sd/dropins-jd-cookie-agent.service"
run_timer status
expect "a drop-in for a prefix of the name (jd-cookie-.service.d/): the units differ" grep -q '^the units differ: drop-ins change them: .*jd-cookie-.service.d/x.conf' "$T/out"
rm -f "$T/sd/dropins-jd-cookie-agent.service"
# A unit of the same name in a folder systemd reads first hides the installed one.
echo "$T/home/.config/systemd/user.control/jd-cookie-agent.service" >"$T/sd/fragment-jd-cookie-agent.service"
run_timer status
expect "a unit that hides the installed one: the units differ" grep -q '^the units differ: systemd loads .*user.control/jd-cookie-agent.service instead of the installed files' "$T/out"
rm -f "$T/sd/fragment-jd-cookie-agent.service"
# commit.txt is the agent's to write: one that isn't a commit id never reaches git (an option
# would make git archive write the file it names).
echo keep >"$T/victim"
printf -- '--output=%s\n' "$T/victim" >"$BIN/commit.txt"
run_timer status
expect "commit.txt holding an option: status says it can't check" grep -qx "bin/commit.txt doesn't hold a commit id: the copy and the units can't be checked: run install" "$T/out"
expect "commit.txt holding an option: the file it names is untouched" [ "$(cat "$T/victim")" = keep ]
run_timer install
# The last run's log is the newest that did something, not one of a run that exited on the lock.
mkdir -p "$XDG_STATE_HOME/jd-cookie-agent/logs"
echo "12:00:00 REAL-RUN-LOG" >"$XDG_STATE_HOME/jd-cookie-agent/logs/2099-01-01T12-00-00Z-1.log"
echo "12:05:00 another run holds the lock: exiting" >"$XDG_STATE_HOME/jd-cookie-agent/logs/2099-01-01T12-05-00Z-2.log"
run_timer status
expect "status: the last run's log skips a run that exited on the lock" bash -c "grep -q 'REAL-RUN-LOG' '$T/out' && grep -q 'last run.s log: .*2099-01-01T12-00-00Z-1.log' '$T/out'"
result 22 "the timer: the copy and the units are origin/main's, and status says when they aren't"

# ---- 23. Old run folders and logs ----------------------------------------------------------

# aged <age in days> <suffix>: a run folder's and a log's name, that many days before $ref, which
# old_files sets once, so a name is the same when a case checks it.
aged() { printf '%s-%s' "$(date -u -d "@$((ref - $1 * 86400))" +%Y-%m-%dT%H-%M-%SZ)" "$2"; }
old_files() {
  ref=$(date -u +%s)
  local s=$XDG_STATE_HOME/jd-cookie-agent
  mkdir -p "$s/logs" "$s/runs"
  for n in 1 2; do
    mkdir -p "$s/runs/$(aged 31 "$n")" "$s/runs/$(aged 29 "$n")"
    touch "$s/runs/$(aged 31 "$n")/run.md" "$s/logs/$(aged 31 "$n").log" "$s/logs/$(aged 29 "$n").log"
  done
  mkdir -p "$s/runs/$(aged 31 3)" "$s/runs/$(aged 31 4)/abandoned-r1" "$s/runs/$(aged 31 1)/agent-files/ro"
  touch "$s/runs/$(aged 31 1)/agent-files/ro/f"
  chmod 555 "$s/runs/$(aged 31 1)/agent-files/ro"
  echo none >"$s/runs/$(aged 31 3)/base.txt"
  echo none >"$s/runs/$(aged 31 4)/abandoned-r1/base.txt"
}
setup idea
old_files
run_runner
s=$XDG_STATE_HOME/jd-cookie-agent
expect "old files: the run exits 0 (got $rc)" [ "$rc" -eq 0 ]
for n in 1 2; do
  expect "a 31-day-old run folder ($n) is removed" [ ! -e "$s/runs/$(aged 31 "$n")" ]
  expect "a 31-day-old log ($n) is removed" [ ! -e "$s/logs/$(aged 31 "$n").log" ]
  expect "a 29-day-old run folder ($n) stays" [ -d "$s/runs/$(aged 29 "$n")" ]
  expect "a 29-day-old log ($n) stays" [ -e "$s/logs/$(aged 29 "$n").log" ]
done
expect "a 31-day-old run folder with base.txt stays" [ -f "$s/runs/$(aged 31 3)/base.txt" ]
expect "a 31-day-old run folder with abandoned-<id>/base.txt stays" [ -f "$s/runs/$(aged 31 4)/abandoned-r1/base.txt" ]
expect "the run says what it removed" grep -q 'removed 4 logs and run folders older than 30 days' "$T/out"
setup idea
old_files
hold "$XDG_RUNTIME_DIR/jd-cookie-agent.lock"
run_runner
release
s=$XDG_STATE_HOME/jd-cookie-agent
expect "a run that exits on the lock: exit 0, says so" bash -c "[ '$rc' = 0 ] && grep -q 'another run holds the lock' '$T/out'"
expect "a run that exits on the lock keeps the old run folders" [ -d "$s/runs/$(aged 31 1)" ]
chmod -R u+w "$s/runs"
expect "a run that exits on the lock keeps the old logs" [ -e "$s/logs/$(aged 31 1).log" ]
result 23 "old run folders and logs: kept 30 days, and saved work always"

[ "$failures" -eq 0 ] || exit 1
