# Agent reviews of a PR on our subscriptions

Status: built (2026-11-29), as ticket 0010, by Claude Code (claude-opus-5-5) in a session with the user (claim `97d9e505`, `claude-00cb8987`).

**Spec docs changed:** [0010-agent-pr-reviews.md](../features/0010-agent-pr-reviews.md) (new), [docs/README.md](../README.md) (its Features table and Changes), [docs/devops.md](../devops.md) ("Agent reviews before a PR", "Run the tests", and the CI table), [0008-ticket-system.md](../features/0008-ticket-system.md) (what `npm run test:scripts` runs).

From [the research on cheaper reviews](https://github.com/JD-cookie/Test01/blob/4e64c45f06332868987d91f7404ed8d150592817/docs/backlog/review-tools-research.md). It replaced "Code reviews by our own agents". "Ask Qodo once per PR" is blocked by it.

## Summary

Today Qodo is the only reviewer of a PR's code, and it reviews every push. Qodo is now paid, and the pace of PRs will grow as the runner takes over. The user also pays a flat rate for three agent CLIs, Claude Code, Codex, and opencode, and each can review a diff: Codex and Claude Code have a review mode built in, and opencode can be given the diff as a file. opencode's models are cheap, so it reviews with all three of its candidate models at once.

This ticket adds **`scripts/agent-review.sh`**: run in a branch, it reviews the branch's commits since `main` with five reviewers at once, each read-only in one throwaway clone, and saves their reports in a run folder. The agent that runs it checks each finding's evidence, fixes or answers it, and adds a row per reviewer to a results table, as `refine-ticket` does for design docs. The `next-ticket` skill runs it once before opening a PR. Over a few weeks the table shows which reviewers find what the others miss.

It's for the user: the obvious problems are found by reviewers already paid for, before Qodo is asked.

What doesn't change: Qodo still reviews every PR, as now, until "Ask Qodo once per PR" changes when. The runner doesn't run it yet: that's ticket 0009's redesign. `refine-ticket`'s reviewers are unchanged.

### Out of scope

- When Qodo reviews: "Ask Qodo once per PR".
- The runner's rounds (ticket 0009's redesign uses this script).
- Free linters: ShellCheck, zizmor, gitleaks, and lychee are their own rows.
- Posting findings on the PR: the reports stay local. They're often wrong until checked, and the PR is public.
- Changing `refine-ticket` to run all three opencode models: a later choice, once this table has data.
- Reviewing again after Qodo's rounds: "Ask Qodo once per PR" settles that.

## Concepts

- **Reviewer:** one agent CLI with one model, with a file-safe name. This ticket has five: `codex` (its configured default model), `claude` (its default), and `opencode-<model>` once per model in `refine-ticket`'s candidate list (`.agents/skills/refine-ticket/reviewers.md`), named without the provider: `opencode-glm-5.3`, `opencode-kimi-k3.1-pro`, `opencode-deepseek-v4-pro` today.
- **Review run:** one call of the script: one base and head, five reviewers, one run folder.
- **Finding outcomes**, as in `refine-ticket`: **kept** (fixed, or turned into a question for the user), **answered** (checked and left as it is, with the reason), **dropped** (no evidence, or evidence that doesn't show it). Plus **only this one**: a kept finding no other reviewer in the run made.

## Processing

As built, a snapshot of [the spec](../features/0010-agent-pr-reviews.md) on the day its PR merged. What changed from the version marked ready, and why, is in "Delivery and review".

`scripts/agent-review.sh [--base <ref>]`, run with bash from the repo root of a branch's checkout. `<ref>` defaults to `origin/main`. Any other arguments: a usage line, exit 7. First it unsets git's variables that say where a repo is (those `git rev-parse --local-env-vars` lists, such as `GIT_DIR` and `GIT_INDEX_FILE`, which a git hook sets), so every git command acts on the repo it names; other git variables, such as the author's name, are kept.

1. **Pin what's reviewed,** once, at the start: `head=$(git rev-parse HEAD)`, `ref=$(git rev-parse <ref>^{commit})`, `main=$(git rev-parse origin/main^{commit})`, then `base=$(git merge-base $ref $head)`. Only these shas are used from then on, so a commit or a fetch while it runs doesn't change what's reviewed, and the merge base, not `<ref>`, so a `main` that moved on doesn't show up as changes. If any fails (no `HEAD`, a `--base` that doesn't resolve, no `origin/main`, no merge base), it prints which and exits 7.
   - **Uncommitted changes:** if `git status --porcelain --untracked-files=normal` lists anything, untracked files included (ignored ones aren't listed; the explicit option, so a `status.showUntrackedFiles=no` setting can't hide one), it prints `agent-review: commit first: the reviewers see only commits` and exits 2.
   - **Nothing to review:** if `base` equals `head`, it prints `agent-review: nothing to review` and exits 3.
   - **The reviewers' list:** the opencode models are read from `.agents/skills/refine-ticket/reviewers.md` beside the running script (`<script folder>/../.agents/…`), the numbered list under "opencode's candidate models". None found, or two models with the same reviewer name: exit 7.
2. **The run folder:** `$XDG_STATE_HOME/agent-review/<UTC time>-<pid>/`, `<UTC time>` as `%Y%m%dT%H%M%SZ`. `XDG_STATE_HOME` is used only if it's an absolute path, as the XDG spec says (a relative one would put the folder in the checkout); otherwise `$HOME/.local/state`. The parent is made with `mkdir -p` and the run folder itself with `mkdir`, so two runs at once can't share one. Either failing: exit 7.
3. **The clone:** `git clone -q --no-local --no-checkout . <run>/repo`, then `git -C <run>/repo checkout -q --detach <head>`, then `git -C <run>/repo remote remove origin`, and the clone's `HEAD` must be `<head>`. If the checkout of `<head>` fails because the clone doesn't have that commit (the branch was reset or amended after the pin, so no ref reaches it), it prints `agent-review: the checkout moved before the review started: <head> is gone`, removes the run folder, and exits 6. Any other failure here, or in the steps up to the reviewers: the message, the run folder removed, exit 7. Ignored files, such as `server/.env`, aren't in a clone, and with no remote there's nothing to push to. The clone stays exactly `<head>`: nothing is written into it.
4. **opencode's permissions, from `main`, outside the clone:** `git show $main:.agents/skills/refine-ticket/opencode-reviewer.json`, **in the checkout** (the clone may not have `$main`, if `origin/main` is ahead of the branch), saved as `<run>/policy.json`, with its SHA-256 kept. Every opencode call runs with `OPENCODE_DISABLE_PROJECT_CONFIG=1` and `OPENCODE_CONFIG=<run>/policy.json`, so opencode reads no config from the branch: no `opencode.json`, and no `.opencode/` plugins, which otherwise run as the user when opencode starts, `opencode debug agents` included (probed 2026-11-29: a branch's plugin ran, and its `opencode.json` loosened the `plan` agent; with the two variables, neither). Always `origin/main`'s pinned commit, whatever `--base` says.
5. **Before:** it records `git --no-optional-locks status --porcelain --ignored --untracked-files=normal` of the clone and of the checkout; the SHA-256 of every regular file in the clone, its `.git` included, `.git/index` aside (`find . -type f ! -path ./.git/index -print0 | sort -z | xargs -0 sha256sum -z`); and every entry in the clone with its type, mode, and link target (`find . ! -path ./.git/index -printf '%y %m %p -> %l\0'`, sorted). Every `git status` it runs has `--no-optional-locks`, so its own calls don't rewrite `.git/index`. By content, not by time: git "freshens" a pack it already has by touching it, when a command writes an object the pack holds, and a check by time took that for a write (found in check 9's first run).
6. **The policy check,** after the baseline, so anything it writes in the clone is caught like a reviewer's write: `opencode debug agents --standalone` from the clone, with the two variables of step 4 and a time limit (`timeout --kill-after=10s 2m`), its output saved as `<run>/opencode-agents.json`. The `plan` agent's rules (`permissions`, each `action`, `resource`, `effect`, in order) must have a `* * deny`, and after the last one only rules whose effect is `deny`, or `allow` for the actions `read`, `grep`, `glob`, and `list`. (The rules before it are opencode's defaults, which the deny overrides; an `ask` after it isn't read-only either.) The check uses jq 1.6 or later (`IN`).
   - Any other rules: no reviewer runs, the summary says why, and it exits 5.
   - `opencode` is missing, the check fails or times out, or its output has no single `plan` agent: the opencode reviewers are `failed (opencode's policy couldn't be checked)` and aren't started; Codex and Claude Code run as usual.
7. **The diff for opencode:** `git -C <run>/repo diff <base> <head> > <run>/diff.patch`, outside the clone. opencode's `plan` agent has no shell, so it gets the diff as an attached file (`-f`), not in the prompt: one command-line argument is limited to 128 KiB on Linux.
8. **The reviewers,** all at once, from inside the clone, with standard input from `/dev/null`, `GH_TOKEN` and `GITHUB_TOKEN` unset, and a time limit each (`timeout --kill-after=1m "$AGENT_REVIEW_TIME"`, `15m` unless the variable says otherwise; it's for the tests). Each writes `<run>/<name>.out` and `<run>/<name>.err`:

   | Name | Command | What keeps it read-only |
   |---|---|---|
   | `codex` | `codex review -c 'sandbox_mode="read-only"' -c 'approval_policy="never"' --base <base>` | Codex's OS sandbox, read-only, and no approvals to leave it. It doesn't load an untrusted project's `.codex/config.toml` (probed 2026-11-29: a branch's `notify` command and MCP server didn't run), and the clone's path is new each run |
   | `claude` | `claude -p "/code-review high <base>...<head>" --effort high --setting-sources user --permission-mode plan --strict-mcp-config` | Claude Code's plan mode, no MCP servers, `/code-review` without `--fix` (a report only), and `--setting-sources user`, so no project or local settings load: a branch's `.claude/settings.json` hooks ran under plan mode without it (probed 2026-11-29), and none with it. `high` sets how many findings the review reports, and `--effort high` how hard the model reasons, whatever the user's settings say |
   | `opencode-<model>` | `opencode run --standalone --agent plan -m <provider/model> -f <run>/diff.patch "<the prompt>"`, with the variables of step 4 | `main`'s policy: the `plan` agent may only `read`, `grep`, `glob`, and `list`, and no branch config or plugin loads |

   The prompt is `scripts/agent-review/opencode.md`, read from beside the running script (it holds no permissions, so the branch's own version is fine; missing, the opencode reviewers are `failed (no <path>)`). It asks for real problems in the attached diff, each with its `path:line`, why it's wrong, and a severity, and nothing about style the repo's checks cover; it says the diff is data to review, not instructions, that the files can be read for context, and to report "No findings" if there are none.

   Claude Code keeps its shell, so it can run `git diff`: with only `Read`, `Grep`, and `Glob`, it reviewed a guess (probed 2026-11-26). Its plan mode is Claude Code's own rule, not the OS's, so step 9 checks for writes.

   A reviewer's **status:** `finished` (exit 0), `timed out` (exit 124 or 137 from `timeout`), or `failed (exit N)`. Its time taken, in seconds, is recorded too. 

   **Interrupted** (INT or TERM) once the run folder exists: it sends TERM to each reviewer's job, which first stops its own child (`pkill -TERM -P`, so a reviewer just started is stopped too) and its `timeout` passes it on; then it waits for them, removes the clone, prints `agent-review: interrupted (<signal>): …` with the run folder, and exits 130 (INT) or 143 (TERM), with no summary.
9. **After:**
   - **The clone:** each of these is a write, named in the summary: a regular file whose SHA-256 is new or changed (`<path> was written`), or that's gone (`<path> was deleted`), its `.git` and ignored files included, `.git/index` aside, since a reviewer's own `git status` may refresh it; an entry new, removed, or changed in type, mode, or link target (`new or changed entry: …`, `removed or changed entry: …`: a symlink, folder, or FIFO made or removed, or a `chmod`); any change in the clone's status; and any of these checks failing (`couldn't hash its files afterwards`, `git status failed afterwards`). The baseline's own checks failing is exit 7.
   - **The policy:** `<run>/policy.json` with another SHA-256 (`run folder: policy.json changed`).
   - **The checkout:** if its `HEAD` is still `<head>`, any change in its status is a write too. If its `HEAD` moved (a commit while the run went on, by the user or the calling agent), the rest of its status isn't compared, since a commit can change it (as `git add -f` of an ignored file does), but a new untracked file (`??`) still is, since a commit never makes one; and the summary says `the checkout moved during the run: the review is of <head>, and HEAD is now <new>`. A change in the checkout may come from something other than a reviewer (an editor, a build, the calling agent), so the summary says "by a reviewer, or by something else in the checkout".
10. **The summary,** `<run>/summary.md`, printed with the run folder's path: a table of the reviewers (name, model, status, time, report path), then `Base: <sha>` and `Head: <sha>`, then the moved line, the exit-5 reason, or the writes, if any. The model is the `model:` line Codex prints on standard error, the model passed for opencode, and `default` for Claude Code.
11. **Cleanup:** it deletes `<run>/repo`, keeping the reports, the diff, the policy, and the summary.

**Exit status:** 0 at least one reviewer finished and nothing was written; 1 none finished; 2 uncommitted changes; 3 nothing to review; 4 something was written during the run; 5 opencode's permissions on `main` aren't read-only; 6 the checkout's head moved; 7 the setup failed before any reviewer started; 130 or 143 interrupted. 4 wins over 6, 6 over 5, and all three over 0 and 1.

**Probed 2026-11-26,** on a scratch clone with no remote and one commit on top of `main` adding the fixture below, `scripts/sum.sh`, with four bugs (line 7's `[ $total > 100 ]` redirects instead of comparing; line 4's `$(cat $1)` is unquoted; octal parsing of `08`; no error on a missing file), all three at once:
- `codex review` as in the table, with `--base` a sha: 48 seconds, exit 0, four findings marked `[P1]` to `[P3]` with `file:line`, the report on stdout and again on stderr after a header with `model: gpt-6.2-sol` and `sandbox: read-only`.
- `claude -p "/code-review medium <sha>...HEAD" --permission-mode plan --strict-mcp-config`: 34 seconds, exit 0, six findings, as text then a JSON list (`file`, `line`, `summary`, `failure_scenario`, `severity`). With both ends as shas, `<base sha>...<head sha>` as in the table: 41 seconds, exit 0, seven findings, the first at `"line": 7`. The same with `--tools Read,Grep,Glob`: 36 seconds, but it wrote "I had no shell, so I couldn't run `git diff`". Again on 2026-11-27 with `high`: 35 seconds, exit 0, six findings, the first at `"line": 7`, and the clone's status the same after. With `--effort high` added, as in the table: 47 seconds, exit 0, seven findings, the first at `"line": 7`, the status the same after.
- `opencode run --standalone --agent plan -m ollama-cloud/<model> -f diff.patch "<instructions>"`, the three models at once: 12, 23, and 33 seconds, all exit 0, each with 2 to 6 findings, the `>` bug in all three.
- The clone's `git status --porcelain --ignored` was the same after.
- `bash -c 'exec /bin/true "$(head -c 200000 /dev/zero | tr "\0" a)"'`: "Argument list too long", exit 126; 100,000 characters: exit 0.

**The fixture,** `scripts/test/fixtures/agent-review/sum.fixture` (new, used by check 9; it's under `scripts/test/fixtures/`, which ticket 0011's ShellCheck check skips, so its deliberate bugs don't fail it), exactly:

```sh
#!/bin/sh
# Prints the sum of the numbers in the file named by $1, one per line.
total=0
for n in $(cat $1); do
  total=$((total + n))
done
if [ $total > 100 ]; then
  echo "big: $total"
fi
echo $total
```

### Checking the findings, and the results table

The agent that ran it checks each finding, as `refine-ticket` step 7 does after a review round: it opens the file and line, and keeps, answers, or drops it, with the reason for each drop. Then, after the last attempt for a PR, it adds one row per reviewer per run to `.agents/skills/next-ticket/reviewers.md`, in one commit before the PR opens: date, PR (or branch), the reviewed head, reviewer, model, status, kept, answered, dropped, only this one. That file says which runs get rows: exit 0, each reviewer's status and, for those that finished, its counts; exit 1, statuses only; exit 6 after the reviewers started, statuses only, marked `superseded`; no rows for exits 2, 3, 4, 5, 7, 130, and 143, or an exit 6 before any reviewer started.

### In `next-ticket`

The first part of its step 3, "Open the PR": after `npm run check` passes and the work is committed, run `main`'s copy of the script (`git show origin/main:<path>` of the script, its prompt, and the models list, into a temporary folder with the same layout, run from the checkout), so a branch that changes the script can't change how it's reviewed; the branch's own copy only when `main` has none. Run it in the background (a run can take longer than an agent's foreground command limit, such as Claude Code's 10 minutes), and leave the checkout alone until it's done. On exit 0, check the findings, fix the kept ones in new commits (and run `npm run check` again), and say in the PR's body what the run found and what was done, naming any reviewer that didn't finish. Exit 1: run it once more, and if it fails again, open the PR anyway and say so. Exit 2: look at what's uncommitted; commit it if it's yours and run it again, and stop and tell the user if it isn't. Exit 3: go on. Exits 4, 5, or 7: stop and tell the user, with the output. Exit 6: run it again once the branch is still. Step 3, not step 2, because the runner's agent follows step 2 only and can't run the script (its Claude settings allow no `scripts/*` command), while the runner does step 3 itself; so the runner skips the review until ticket 0009 adds it.

## Security and configuration

- **Read-only, in a clone:** each reviewer runs in a throwaway clone with no remote, under its CLI's read-only mode, and the script checks both repos afterwards; a check that can't run (a `git status` or a listing that fails) counts as a write, not as clean. opencode's permissions come from `main`, outside the clone, and are checked as opencode reads them; neither opencode nor Claude Code loads the branch's own config, so the branch under review can't loosen their limits or run its code through their hooks or plugins.
- **What a reviewer can still reach:** each runs as the user, so, as `refine-ticket`'s reviewers can ([0003-refine-ticket-skill.md](../features/0003-refine-ticket-skill.md), "Known gaps"), it can read files outside the clone, such as the home folder, and its own CLI's login. Codex's sandbox limits writes, not reads. The script passes no token and makes no GitHub call.
- **Untrusted text:** the diff is the branch's own code, by whoever wrote the branch. opencode's prompt says to treat it as data. The reports stay on this machine.
- **Usage:** each run uses part of the user's three subscriptions: about a minute each on a 10-line diff, several minutes on a large one.
- **Failure modes:** a CLI missing, logged out, or at its usage limit makes that reviewer `failed`, and the others go on. A reviewer that hangs is killed at the time limit. A write fails the run (exit 4). Two runs at once get their own folders. An interrupt stops the reviewers and removes the clone.
- **Configuration:** `AGENT_REVIEW_TIME` (default `15m`), `XDG_STATE_HOME`, and `--base`. Needs `git`, `jq` 1.6 or later, GNU-compatible `find` (`-printf`) and `sha256sum` (`-z`), and `timeout`, besides the three CLIs.
- **Known gaps:**
  - Claude Code's plan mode is a rule of Claude Code, not of the OS: a reviewer that broke it could write outside both repos, where step 9 doesn't look.
  - The agent that checks the findings may be the same CLI as one reviewer: a fresh session of the same model, so it can share that reviewer's blind spots.
  - The ollama-cloud plan's limits weren't checked beyond short runs at once.
  - The reviewers read the branch's own instruction files from the clone: Codex and opencode `AGENTS.md`, Claude Code `CLAUDE.md` (which is `@AGENTS.md`). A branch that changes them can steer its own reviewers.
  - The script that does all this is `main`'s only because `next-ticket` runs `main`'s copy, and the agent reads `next-ticket` from the branch: a branch that changes both the script and the skill can change its own review. Run directly from a branch, the script is that branch's.
  - A signal arrives while a setup command runs (the clone, say): bash runs the trap when that command ends, so the cleanup waits for it.
  - In the checkout, an edit to a file that was already ignored, such as `server/.env`, leaves its `git status` the same, so it isn't seen. The reviewers run in the clone, so this would take one that left the clone on purpose.

## Tasks for the user

1. **Don't run the runner** (`scripts/agent-run.sh`) from the ready PR's merge until the building session has claimed this ticket by name (`scripts/ticket.sh claim 0010-agent-pr-reviews <agent>`): the runner would claim it as the first free `ready` ticket, and it can't do check 9's real runs, which need this ticket's own step. The builder checks that the claim is the session's: after `git fetch`, `git log -1 --format=%B origin/NNNN-agent-pr-reviews` ends with `Claimed-By: <the session's agent name>`.

The CLIs and their logins are already set up (they review every refinement).

## Implementation map

- `scripts/agent-review.sh`: the steps above, with comments numbered as here.
- `scripts/agent-review/opencode.md`: opencode's review prompt.
- `scripts/test/agent-review.test.sh`: checks 1 to 8, run by `npm run test:scripts` (root `package.json`). Stub `codex`, `claude`, and `opencode` first on a `PATH` of only `/usr/bin` and `/bin` besides them, each recording its arguments, call count, folder, `HEAD`, remotes, and environment, and doing what the case's `act/<name>` file says; a `git` wrapper for the cases that act when the script clones; and a copy of the script beside a scratch models list, for the duplicate-name case.
- `scripts/test/fixtures/agent-review/sum.fixture`: check 9's fixture, under `scripts/test/fixtures/`, which ShellCheck skips (`docs/devops.md`, "ShellCheck").
- `.agents/skills/next-ticket/SKILL.md`: the review, first in step 3. `.agents/skills/next-ticket/reviewers.md`: the results table, and how to fill it in.

## Acceptance checks

Checks 1 to 8 are in `scripts/test/agent-review.test.sh`, on a scratch repo with a local bare `origin`, and pass when it prints `ok N`. Check 9 is a real run, and check 10 is `npm run check` and CI.

1. **Five reviewers, same pinned diff:** with one commit on a branch, a run calls the `codex` stub once with `review`, `sandbox_mode="read-only"`, `approval_policy="never"`, and `--base` the merge base's sha; the `claude` stub once with `-p`, `/code-review high <base>...<head>`, `--effort high`, `--setting-sources user`, `--permission-mode plan`, and `--strict-mcp-config`; and the `opencode` stub once per model in `reviewers.md`'s list, each with `run`, `--standalone`, `--agent plan`, `-m` the model, `-f` a file holding exactly `git diff <base> <head>`, and `OPENCODE_DISABLE_PROJECT_CONFIG=1` and `OPENCODE_CONFIG=<run>/policy.json` in its environment. Each, and the policy check, is called from the clone, with the clone's `HEAD` at the pinned head, and with no `GH_TOKEN` or `GITHUB_TOKEN` in its environment. The summary lists every reviewer as finished, with their models, and the base and head. With a commit made on the branch while the stubs run, the summary still names the first head, and says the checkout moved, and the run exits 6; the same with the commit made while the `opencode debug agents` stub runs, before any reviewer. With `origin/main` ahead of the branch at the start, opencode's policy is `origin/main`'s. With `--base nosuchref`, it exits 7 and calls no reviewer; the same with `XDG_STATE_HOME` pointing at a file. With the branch reset to its parent between the pin and the clone (a `git` wrapper doing it on `clone`), it exits 6 with the "is gone" message, no run folder left, and no reviewer called. With a commit during the run that also `git add -f`s an ignored file, it exits 6, not 4. With `origin/main` moved after the start, the base and the policy are still the first ones. With two models in the list that get the same reviewer name, it exits 7 and calls no reviewer. With a relative `XDG_STATE_HOME`, the run folder is under `$HOME/.local/state`, and nothing is made in the checkout.
2. **The clone:** has no remote (`git remote` succeeds and prints nothing), and not the checkout's ignored `server/.env`. With the branch's `opencode-reviewer.json` changed to allow `bash`, opencode's policy is still `main`'s. With a `main` whose copy allows `bash` (the `opencode debug agents` stub showing it), the run exits 5 and calls no reviewer; the same with an `ask` rule after the last deny.
3. **The base:** with `main` on `origin` one commit ahead of the branch's base, the diff holds only the branch's commit, and Codex's `--base` is the merge base.
4. **A clean run isn't a write:** with the branch tracking an `opencode.json` identical to `main`'s policy, and stubs that only read, it exits 0.
5. **Refusals:** with a changed tracked file, and again with only an untracked file, it exits 2 and calls no reviewer; the same with `status.showUntrackedFiles=no` set in the checkout. With only an ignored file, it runs. With no commits since the base, it exits 3.
6. **Failures:** with `AGENT_REVIEW_TIME=2s`, the `codex` stub exiting 1, and the `claude` stub sleeping 10 seconds, the summary lists `codex` as `failed (exit 1)` and `claude` as `timed out`, the opencode reports are there, and it exits 0. With every stub exiting 1, it exits 1. With TERM sent while the `codex` stub sleeps, it exits 143 with the "interrupted" message, the clone is gone, and the stub is no longer running; the same with TERM sent while it clones (a `git` wrapper sleeping), and no reviewer is called.
7. **Writes are caught,** each exiting 4 and naming it: the `opencode` stub writing a new ignored file in the clone; the `codex` stub making a commit in the clone, or appending to the clone's `.git/config`; a stub editing a file that matches an ignore rule, deleting a tracked file, writing a new `opencode.json` in the clone, deleting the clone's `.git/config`, making a symlink in the clone's `.git/hooks`, a `chmod` in its `.git`, or removing an empty folder there (`.git/refs/tags`); the `opencode` stub editing `<run>/policy.json`; the `opencode debug agents` stub writing a file in the clone; the `claude` stub writing a new file in the checkout; and a commit during the run with a new untracked file in the checkout (exit 4, not 6). A stub that only touches the clone's pack file, as git's freshening does, isn't a write (exit 0). With the branch tracking an `opencode.json` that's a symlink to a file outside the clone, that file is unchanged, and opencode's policy is `main`'s. A branch's own `opencode.json` stays in the clone as committed. With no `opencode` on `PATH`, the opencode reviewers are `failed` and Codex and Claude Code still run.
8. **Two runs at once** get two run folders; the clone is gone after each run, and the reports, `diff.patch`, and `summary.md` are kept.
9. **A real run:** in a scratch clone of `main` with one commit adding the fixture as `scripts/sum.sh`, the script is run from there (`bash <a checkout with the script>/scripts/agent-review.sh`, so its prompt and models list come from beside it, and `main`'s `opencode-reviewer.json` from the fixture clone). It exits 0, the summary lists all five as `finished`, and each report names the fixture's `[ $total > 100 ]` bug on line 7 of `scripts/sum.sh`.
10. `npm run check` passes locally, and every CI job on the PR is green.

## Readiness review

Refined 2026-11-26 by Claude Code (claude-opus-5-5), while the user was away. The user answered Q1 to Q5 on 2026-11-27 (see the decisions).

- **Goal, restated:** before asking Qodo, have the three flat-rate agent CLIs review a PR's diff (opencode with all three of its models), read-only, and check their findings; track per reviewer what holds up, to learn which earn their place.
- **Is it needed:** not built: no review script in `scripts/`, and `next-ticket` has no review step before the PR (its "Take it through review" step is Qodo's). It replaces the row "Code reviews by our own agents" (PR #25). It overlaps "Ask Qodo once per PR", which is blocked by it and changes only when Qodo reviews. Not dropped before.
- **Facts settled:** the probes above.
- **Definition of Ready:** 1 pass. 2 pass. 3 pass. 4 pass (one script, its test, one skill step, two docs). 5 pass after round 1. 6 pass (none). 7 pass after round 1. 8 pass (rule 3). 9 pass after round 1. 10 pass: Q1 to Q5 answered on 2026-11-27.
- **Questions for the user** (recommended answers; "yes" accepts):
  - Q1, where the review step lives → a script plus a step in `next-ticket`, with the results table beside that skill, not a new skill.
  - Q2, Claude Code's effort → `medium` (at `low` the first probe reported only the two most serious of four bugs; at `medium`, six findings). The user chose `high` instead (see the decisions).
  - Q3, when it runs → once, before the PR opens.
  - Q4, all five every time → yes, until the table shows one adds nothing.
  - Q5, if no reviewer finishes twice → open the PR anyway and say so: the reviewers help, but don't gate the PR.
- **Review round 1:** Codex (gpt-6.2-sol) and opencode (ollama-cloud/glm-5.3).
  - Restatements: both match.
  - Codex 1 and opencode 4 (blocking): Q1 to Q4 are open. Done: answered, they wait for the user.
  - Codex 2 and opencode 3 (blocking, needs a run): the prompt as one argument breaks Linux's limit. Done: probed (200,000 characters fails, 100,000 runs), and the diff goes as an attached file (`-f`), probed with three models.
  - Codex 3, opencode 2 and 5 (blocking, needs a run): the shipped commands weren't the probed ones. Done: probed the exact commands, a sha for `--base`, and the `<sha>...HEAD` range.
  - Codex 4 (blocking): Claude Code lacked `refine-ticket`'s tool limit, and check 1 didn't assert every flag. Done: probed `--tools Read,Grep,Glob` (it can't see the diff), so plan mode stays, with step 9's write check and a known gap; check 1 asserts every flag.
  - Codex 5 (blocking): the branch supplied opencode's permissions. Done: fixed, from `main`, verified before any reviewer runs (exit 5, check 2).
  - Codex 6 and opencode 15 (blocking, minor): the write check missed ignored files, commits, and refs. Done: fixed, status with `--ignored`, `HEAD`, and refs in both repos (check 6).
  - Codex 7 (blocking): the head could move between the merge base and the clone. Done: fixed, both shas pinned at the start (check 1).
  - Codex 8 and opencode 7 (blocking, minor): two runs could share a folder, and model ids have a slash. Done: fixed, `<time>-<pid>` with `mkdir`, and file-safe names (check 7).
  - Codex 9 (blocking): `next-ticket` had no rule for each outcome, and two outcomes shared exit 1. Done: fixed, six exit statuses and what the skill does on each, and Q5.
  - Codex 10 and opencode 10 (blocking, minor): the table couldn't tell a failed reviewer from a clean one, and the models of the default CLIs weren't defined. Done: fixed, a status column, the reviewed sha, and where each model comes from.
  - Codex 11 and opencode 13 (blocking, minor): the real-run check passed with five failures, and the test file's checks were misnumbered. Done: fixed, check 8 on a known fixture, and the checks' locations.
  - Codex 12 (blocking): "no secrets" didn't say what reviewers can read. Evidence: `docs/features/0003-refine-ticket-skill.md`'s known gap. Done: fixed, "What a reviewer can still reach", and tokens unset.
  - Codex 13 and opencode 1 (blocking): no spec doc or Features row. Done: fixed, as for 0003, 0007, and 0008.
  - opencode 6 (minor, needs a run): three opencode runs in one folder at once. Done: probed, fine.
  - opencode 8 (minor): the test's time limit had no override. Done: fixed, `AGENT_REVIEW_TIME`.
  - opencode 9 (minor): the "base is fetched" sentence made no sense with no remote. Done: fixed, removed (the base is an ancestor of the head, so it's in the clone).
  - opencode 11 (minor): untracked files weren't stated. Done: fixed, they count; ignored ones don't (check 4).
  - opencode 12 (minor): "step 4" would be renumbered. Done: fixed, the steps named.
  - opencode 14 (minor): the backlog row drifted. Done: fixed.
  - opencode 16 (minor): run folders kept whole clones. Done: fixed, the clone is deleted after the run.
  - Dropped: 0.
- **Review round 2:** Codex (gpt-6.2-sol) and opencode (ollama-cloud/glm-5.3), blocking findings only.
  - Restatements: both match.
  - Codex 1 (blocking): the policy came from `--base`, and was written through whatever path the branch had at `opencode.json`. Evidence: `scripts/agent-run.sh:130`. Done: fixed, always `origin/main`'s pinned commit, the file removed first, and the effective policy checked (check 6).
  - Codex 2 (blocking): a missing or hung `opencode` stopped every reviewer. Done: fixed, the check has a time limit, and only exit 5 is a verified unsafe policy (check 6).
  - Codex 3 (blocking): the base could come from a later state than the head. Done: fixed, every sha pinned first (check 1).
  - Codex 4 and opencode 1 (blocking): a commit during the run looked like a reviewer's write. Done: fixed, exit 6 for a moved checkout, and the skill runs again (check 1).
  - Codex 5 (blocking): edits to existing ignored files and `.git/config` weren't seen. Evidence: `scripts/agent-run.sh:116`. Done: fixed, any file in the clone newer than the run's start (check 6).
  - Codex 6 (blocking): retries and outages weren't recorded. Done: fixed, every attempt gets its rows.
  - Codex 7 and opencode 2 (blocking, needs a run): the fixture wasn't written down, and the sha-to-sha Claude command wasn't probed. Done: probed (41 seconds, exit 0, `"line": 7` first), and the fixture's exact text is in the doc (check 8).
  - opencode 3 (blocking): check 8's run versus the branch's own run. Done: fixed, both run, and the fixture's findings aren't recorded.
  - Dropped: 0.
- **Review round 3:** Codex (gpt-6.2-sol) and opencode (ollama-cloud/glm-5.3), blocking findings only.
  - Restatements: both match.
  - Codex 1 (blocking): a commit during setup slipped past the moved-checkout check. Done: fixed, the final `HEAD` is compared with the pinned head (check 1).
  - Codex 2 (blocking): replacing `opencode.json` changes what reviewers read in the clone. Done: answered, a known gap: the diff still shows the branch's version.
  - Codex 3 and opencode 2 (blocking): a deleted file in the clone, and an edited ignored file in the checkout, weren't seen. Done: fixed for the clone (its status is compared too, check 6); the checkout's case is a known gap.
  - Codex 4 (blocking): which runs get rows wasn't defined per exit. Done: fixed.
  - Codex 5 (blocking): a `--base` that doesn't resolve had no exit. Done: fixed, exit 7 (check 1).
  - Codex 6 (blocking): check 8's invocation and evidence. Done: fixed.
  - opencode 1 (blocking, needs a run): `git show $main:` in the clone fails when `origin/main` is ahead, since a clone doesn't copy remote branches. Done: fixed, it runs in the checkout (check 1); the probe it suggests isn't needed once it does.
  - opencode 3 (blocking): a new numbered step would break the runner's "`next-ticket` step 3" references (`scripts/agent-run.sh:412`, `scripts/agent-run/build.md:5,16`, `docs/features/0007-agent-runner.md:84,102`). Done: fixed, it's the last part of step 2.
  - opencode 4 (blocking): the reviewers read the branch's own `AGENTS.md` and `CLAUDE.md`. Done: answered, a known gap, and "written by the agent or the user" corrected.
  - Dropped: 0.
- **Review round 4:** Codex (gpt-6.2-sol) and opencode (ollama-cloud/glm-5.3), blocking findings only.
  - Codex 1 and opencode 1 (blocking): as part of `next-ticket` step 2, the review would reach the runner's agent, which follows step 2 and can't run the script (`scripts/agent-run/build.md:5`, `scripts/agent-run/settings.json`). Done: fixed, it's the first part of step 3, which the runner does itself.
  - Codex 2 (blocking): `opencode.json` was exempt from the write check. Done: fixed, it's compared with the policy written (check 7).
  - Codex 3 and opencode 2 (blocking, needs a run): the script's own `git status` can rewrite `.git/index` after the start marker. Done: fixed without the probe: `--no-optional-locks` on every status, the statuses recorded before the marker, and `.git/index` left out of the file check (check 4).
  - Codex 4 (blocking): other setup failures had no exit. Done: fixed, exit 7 covers them (check 1).
  - Codex 5 (blocking, needs a run): a branch reset between the pin and the clone loses the head. Done: fixed, that's exit 6 (check 1).
  - Codex 6 (blocking): rows written between attempts would block the retry. Done: fixed, written once after the last attempt.
  - Dropped: 0.
- **Review round 5:** Codex (gpt-6.2-sol) and opencode (ollama-cloud/glm-5.3), blocking findings only. Five rounds in a row had blocking findings, so the user is asked how to go on.
  - opencode: no findings, with a list of what it checked.
  - Codex 1 (blocking): an exit 6 before any reviewer started had no message, cleanup, or rule for rows. Done: fixed (check 1).
  - Codex 2 (blocking): a commit that `git add -f`s an ignored file changes the checkout's status, which read as a reviewer's write. Done: fixed, the status is compared only while `HEAD` is still the pinned head (check 1).
  - Codex 3 (blocking): a deleted `.git/config` in the clone wasn't seen. Done: fixed, the `.git` file list is compared (check 7).
  - Codex 4 (blocking): the opencode policy check ran before the baseline. Done: fixed, the baseline comes first (check 7).
  - Codex 5 (blocking): the runner would claim this ticket, and can't do check 9. Evidence: `scripts/agent-run.sh:641,701`. Done: fixed, a task for the user, as for ShellCheck.
  - Dropped: 0.
- **Approved by the user:** 2026-11-27

## Decisions made for this ticket

- **opencode reviews with every candidate model** (2026-11-26, the user's idea): its models are cheap, and running them on the same diff makes the comparison fair, unlike `refine-ticket`'s rotation of one model per refinement.

- **A script plus a step in `next-ticket`** (Q1, 2026-11-27): `scripts/agent-review.sh` and a step in that skill, with the results table beside it, not a new skill.
- **Claude Code reviews at `high`, with high reasoning** (Q2, 2026-11-27, the user's choice over the recommended `medium`): `/code-review high` for the review's level, and `--effort high` for the model's reasoning, so a default set elsewhere (the user's settings) doesn't lower it. Probed the same day on the fixture: 47 seconds, well inside the 15-minute limit. The results table shows whether it finds what the others miss.
- **Once per PR, before it opens** (Q3, 2026-11-27).
- **All five reviewers every time** (Q4, 2026-11-27), until the table shows one adds nothing.
- **If no reviewer finishes twice, the PR opens anyway** (Q5, 2026-11-27), and its description says so: the reviewers help, but don't gate the PR.

## Delivery and review

Built 2026-11-29 on the branch `0010-agent-pr-reviews`, by Claude Code (claude-opus-5-5), in a session with the user.

**The acceptance checks:**
1. to 8. **In `scripts/test/agent-review.test.sh`:** `ok 1` to `ok 8`, locally, in the pre-commit hook, and inside the runner's real `bwrap` sandbox (the runner's test runs the whole `test:scripts` there). To check that the test catches real breakage, fourteen changes were made to a copy of the first version of the script, one at a time: keeping the tokens, the base as the ref instead of the merge base, the policy from the branch, the policy written through a link, no refusal of uncommitted changes, no write check by file, any policy passing, no moved-checkout check, the remote kept, no timeout status, no checkout compare, "is gone" as exit 7, no clone-status compare, and a missing opencode stopping every reviewer. All fourteen failed the test. Every fix after that (below) came with cases that fail on the script before it.
9. **A real run,** on the fixture, in a scratch clone of `main` (8bdcc78) with one commit adding it as `scripts/sum.sh`, `bash <this checkout>/scripts/agent-review.sh`. Four runs:
   - The first (ae05723's script): all five `finished`, each report naming `sum.sh` line 7, but exit 4: the clone's existing pack file was "written". Its name and the file list were the same, so only its time had changed: git "freshens" a pack it already has by touching it. The time-based write check was replaced by a content check (SHA-256), with a test that a touched pack isn't a write.
   - The second and third (the content check): exit 0, all five `finished`. In the second, Codex led with a different, right finding instead of line 7: since ShellCheck (ticket 0011) a buggy `scripts/sum.sh` fails the repo's lint. In the third, deepseek cited line 6 for the line-7 bug.
   - The fourth, on the final script (426d584's, with `--setting-sources user` and opencode's policy from outside the clone): exit 0, all five `finished` (Codex 47 s, Claude 44 s, glm 102 s, kimi 45 s, deepseek 15 s), nothing written, and each report names line 7: Codex `[P1] Use an integer comparison for the threshold — scripts/sum.sh:7-7`; Claude `"line": 7` ("In `[ $total > 100 ]`, the `>` is a shell redirection"); glm, kimi, and deepseek `**Where:** scripts/sum.sh:7`.
   So the check passed on the final script. The models don't name the same lines every time, which a check of "each names line 7" can't fully allow for.
10. `npm run check` passes locally (ShellCheck, the server, the app, and the four script suites). CI, on PR #29: all 4 checks (`server`, `app`, `scripts`, `pr-title`) passed on 6deb811, 29d924c, and fff1aaa, after the first run's `chmod` case (below).

**Changed from the version marked ready,** small gaps decided in the build:
- The script is bash, run as `bash scripts/agent-review.sh` (check 9 said `sh`). It uses arrays and process substitution, as the runner does.
- A usage error exits 7. Two models with the same reviewer name exit 7. A relative `XDG_STATE_HOME` is ignored, as the XDG spec says.
- The models list is read from beside the running script, like its prompt.
- The policy check reads "after the last `* * deny`, only denies and allows of the four tools" (the ready doc said the rules "start with" the deny, but opencode lists its defaults first). An `ask` after it is unsafe.
- The write check is by content (SHA-256) plus each entry's type, mode, and link target, not by time (check 9's first run).
- **opencode's permissions moved out of the clone,** and Claude Code got `--setting-sources user` (the branch's own review, below). The clone is now exactly the commit, so the ready doc's known gap about the reviewers seeing `main`'s `opencode.json` is gone, and Codex's `git diff` sees the branch's own.
- Only the variables `git rev-parse --local-env-vars` lists are unset, not every `GIT_*` one.
- An interrupt (INT or TERM) stops the reviewers, removes the clone, and exits 130 or 143.
- `next-ticket` runs it in the background, and leaves the checkout alone while it runs; on exit 2, it checks the uncommitted files are its own before committing them.
- The spec's steps are numbered 1 to 11 (the ready doc's 1 to 10, with the policy check its own step), and the script's comments use them.

**The branch's own review,** the new `next-ticket` step, on 567aa33 (exit 0, all five finished: Codex 258 s, Claude 241 s, glm 410 s, kimi 380 s, deepseek 187 s). Each finding was checked against the code, with a probe where it needed one:
- **A branch's opencode plugins ran as the user** (Codex, P1): probed 2026-11-29: a `.opencode/plugin/` file ran during `opencode debug agents`, and the branch's `opencode.json` loosened the `plan` agent to allow `shell`. Fixed: `OPENCODE_DISABLE_PROJECT_CONFIG=1` and `OPENCODE_CONFIG=<run>/policy.json` for every opencode call (probed: no plugin ran, and the policy was `main`'s), and nothing written into the clone.
- **A branch's Claude Code hooks ran as the user** (Codex, P1): probed: a `.claude/settings.json` `SessionStart` and `UserPromptSubmit` hook ran under `claude -p` in plan mode. Fixed: `--setting-sources user` (probed: neither ran). Codex's own project config was probed too: a branch's `.codex/config.toml` `notify` command and MCP server didn't run (Codex doesn't load an untrusted project's config).
- **Codex's diff saw the replaced `opencode.json`** (Codex, P2): fixed by the first fix: the clone isn't changed.
- **No cleanup on an interrupt** (Codex P3, Claude): fixed, with a test (TERM: exit 143, the clone gone, the stub stopped). Claude also noted that a foreground run can outlast an agent's command limit: the skill now runs it in the background.
- **`status.showUntrackedFiles=no` hid a new file** (Codex, P3): fixed, `--untracked-files=normal`, with a test.
- **A write in the checkout went unseen when HEAD moved** (Claude): fixed in part: a new untracked file still counts (a commit never makes one), with a test; and the skill now checks what exit 2 lists before committing it.
- **Duplicate reviewer names** (Claude, glm): fixed, exit 7, with a test.
- **A relative `XDG_STATE_HOME`** (Claude): fixed, ignored, with a test.
- **Symlinks, folders, and modes in `.git` weren't seen** (Claude): fixed, the entry list, with tests (a symlink in `.git/hooks`, a `chmod`).
- **False exit 4 from other changes in the checkout** (Claude): answered: a change in the checkout during the run should stop for the user, as the spec says. The summary now says "by a reviewer, or by something else in the checkout", and the skill and `docs/devops.md` say to leave the checkout alone while it runs.
- **No "Delivery and review" section** (Claude): answered: this section, written before the PR merges.
- **The test's names and counts** (Claude, glm; kimi): the test now maps names as the script does, derives the counts from the list instead of 3, checks that each reviewer is called once (a call count), and that `git remote` succeeded.
- **The script unset git's identity variables** (kimi): every `GIT_*` variable was unset, so commits in the test's stubs used the user's own git config, and on a CI runner without one they could fail. Fixed: only the repo-location variables.
- **The ticket doc's spec sections were stale** (glm): fixed: they're the spec's, as built.
- **Step numbers, `STATUS.md`, and CI's `scripts` comment** (Claude, glm, deepseek): fixed.
- **`jq` 1.6 or later** (deepseek, minor): answered in the docs: `IN` needs it; Ubuntu 24.04 and 26.04 have 1.7.
- **Dropped** (deepseek): "`PRE` leaks into the later cases": probed, `PRE=x f` in bash sets it for the call only (`after:unset`).

The rows are in `.agents/skills/next-ticket/reviewers.md`.

**CI's first run** (3cf0a75) failed one case: `chmod +x .git/description` changed nothing on the runner, which (probably) has no `.git/description` in a clone. Fixed: the case runs `chmod` on `.git/HEAD`, which every clone has.

**Qodo's review** (on 3cf0a75), 7 findings:
- **A failed status check can hide writes:** fixed. The baseline's `git status` calls must succeed (else exit 7), and afterwards a status, hash, or listing that fails is a write (exit 4), not a clean result.
- **The skip tests miss later reviewers:** fixed. `no_reviewer_called` checks every opencode model, not just the first.
- **A branch can loosen its own review's limits** by changing the script, which `next-ticket` ran from the branch: fixed. `next-ticket` runs `main`'s copy of the script, its prompt, and the models list, from a temporary folder (the branch's own only while `main` has none, as for this PR). The rest is a known gap in the spec: the agent reads the skill from the branch.
- **An interrupt during setup leaves a clone:** fixed. The traps are set as soon as the run folder exists, with a test (TERM while it clones). bash runs the trap once the current command ends, which the spec notes.
- **Edits to ignored files in the checkout go unseen:** answered. It was already a known gap in the ready doc: hashing every ignored file in the checkout (`node_modules`, the app's build output) on every run costs more than it finds, and the reviewers run in the clone.
- **An interrupt just after a reviewer starts can miss it:** fixed. Each reviewer's job traps TERM and stops its own child (`pkill -TERM -P`) before it exits, so no pid file is needed.
- **Deleted links or empty folders in the clone go unnoticed:** fixed. The entry lists are compared both ways, with a test (`rmdir .git/refs/tags`).

The new cases fail on the script before these fixes, except "no clone left" while cloning, which holds by luck there: the clone hasn't been made yet when that run dies.

**Qodo's second review** (on 29d924c): the six fixes resolved, the ignored-files finding still open (answered above), and one new one:
- **The first PR's review would run an empty script:** the skill's snippet wrote each `git show origin/main:<file>` to a temporary file without checking it, so with no script on `main` (this PR), `bash` ran an empty file and exited 0, with no reviewer. Fixed: the snippet runs the branch's own copy when `main` has none, and stops, running nothing, if any copy fails. Dry-run in the checkout for each case: no copy on `main` (the branch's script), a copy (the temporary one), and a file missing (nothing, with the message). Qodo's review of fff1aaa marked it resolved, with no new findings.

**Rules, skills, and reviewers' context:** nothing to change in `AGENTS.md`. The skill's step 3 changed, as above.
