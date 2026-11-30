# Agent reviews of a PR on our subscriptions

Status: implemented.

## Summary

Before a PR opens, `scripts/agent-review.sh` reviews the branch's commits since `main` with five agent reviewers at once, on the flat-rate subscriptions the owner already pays for: Codex, Claude Code, and opencode once per model in its candidate list. Each runs read-only in one throwaway clone, and their reports are saved in a run folder. The script doesn't judge the findings: the agent that ran it checks each one, fixes or answers it, and adds a row per reviewer to a results table, `.agents/skills/next-ticket/reviewers.md`. The `next-ticket` skill runs it once per PR, as the first part of its step 3. Over a few weeks, the table shows which reviewers find what the others miss.

**For whom:** the owner, whose obvious problems are found by reviewers already paid for, before Qodo is asked; and the agents that build tickets.

**What it doesn't do:** Qodo still reviews every PR. The runner doesn't run the script yet (ticket 0009's redesign will). The reports stay on the machine: they're often wrong until checked, and the PRs are public. `refine-ticket`'s reviewers are separate ([0003-refine-ticket-skill.md](0003-refine-ticket-skill.md)).

## Concepts

- **Reviewer:** one agent CLI with one model, with a file-safe name: `codex` (its configured default model), `claude` (its default), and `opencode-<model>` once per model in `refine-ticket`'s candidate list (`.agents/skills/refine-ticket/reviewers.md`, "opencode's candidate models"), named without the provider and with any character other than `A-Za-z0-9._-` replaced by `-`: `opencode-glm-5.3`, `opencode-kimi-k3.1-pro`, `opencode-deepseek-v4-pro` today.
- **Review run:** one call of the script: one base and head, the reviewers, one run folder.
- **Finding outcomes**, as in `refine-ticket`: **kept** (fixed, or turned into a question for the user), **answered** (checked and left as it is, with the reason), **dropped** (no evidence, or evidence that doesn't show it). Plus **only this one**: a kept finding no other reviewer in the run made.

## User-facing behavior

`scripts/agent-review.sh [--base <ref>]`, run with bash from the repo root of a branch's checkout. `<ref>` defaults to `origin/main`. Any other arguments: a usage line, exit 7. Git's own variables (`GIT_DIR` and the others a hook sets, all but `GIT_EXEC_PATH`) are unset first, so every git command acts on the repos it names.

1. **Pin what's reviewed,** once, at the start: `head=$(git rev-parse HEAD)`, `ref=$(git rev-parse <ref>^{commit})`, `main=$(git rev-parse origin/main^{commit})`, then `base=$(git merge-base $ref $head)`. Only these shas are used from then on, so a commit or a fetch while it runs doesn't change what's reviewed, and the merge base, not `<ref>`, so a `main` that moved on doesn't show up as changes. If any fails (no `HEAD`, a `--base` that doesn't resolve, no `origin/main`, no merge base), it prints which and exits 7.
   - **Uncommitted changes:** if `git status --porcelain` lists anything, untracked files included (ignored ones aren't listed), it prints `agent-review: commit first: the reviewers see only commits` and exits 2.
   - **Nothing to review:** if `base` equals `head`, it prints `agent-review: nothing to review` and exits 3.
   - **The reviewers' list:** the opencode models are read from `.agents/skills/refine-ticket/reviewers.md` beside the running script (`<script folder>/../.agents/…`), the numbered list under "opencode's candidate models". None found: exit 7.
2. **The run folder:** `${XDG_STATE_HOME:-$HOME/.local/state}/agent-review/<UTC time>-<pid>/`, `<UTC time>` as `%Y%m%dT%H%M%SZ`, the parent made with `mkdir -p` and the run folder itself with `mkdir`, so two runs at once can't share one. Either failing: exit 7.
3. **The clone:** `git clone -q --no-local --no-checkout . <run>/repo`, then `git -C <run>/repo checkout -q --detach <head>`, then `git -C <run>/repo remote remove origin`, and the clone's `HEAD` must be `<head>`. If the checkout of `<head>` fails because the clone doesn't have that commit (the branch was reset or amended after the pin, so no ref reaches it), it prints `agent-review: the checkout moved before the review started: <head> is gone`, removes the run folder, and exits 6. Any other failure here, or in the steps up to the reviewers: the message, the run folder removed, exit 7. Ignored files, such as `server/.env`, aren't in a clone, and with no remote there's nothing to push to.
4. **opencode's permissions, from `main`:** it removes `<run>/repo/opencode.json` (`rm -rf`, so a symlink the branch put there is replaced, not written through), runs `git show $main:.agents/skills/refine-ticket/opencode-reviewer.json` **in the checkout** (the clone may not have `$main`, if `origin/main` is ahead of the branch), saves it as `<run>/policy.json`, and copies it to the clone's `opencode.json`. Always `origin/main`'s pinned commit, whatever `--base` says, since the branch under review could change that file.
5. **Before:** it records `git --no-optional-locks status --porcelain --ignored` of the clone and of the checkout, and the SHA-256 of every regular file in the clone, its `.git` included, `.git/index` aside (`find . -type f ! -path ./.git/index -print0 | sort -z | xargs -0 sha256sum -z`). Every `git status` it runs has `--no-optional-locks`, so its own calls don't rewrite `.git/index`. By content, not by time: git "freshens" a pack it already has by touching it, when a command writes an object the pack holds, and a check by time took that for a write (found in check 9's first run).
6. **The policy check,** after the baseline, so anything it writes in the clone is caught like a reviewer's write: `opencode debug agents --standalone` from the clone, with a time limit (`timeout --kill-after=10s 2m`), its output saved as `<run>/opencode-agents.json`. The `plan` agent's rules (`permissions`, each `action`, `resource`, `effect`, in order) must have a `* * deny`, and after the last one only rules whose effect is `deny`, or `allow` for the actions `read`, `grep`, `glob`, and `list`. (The rules before it are opencode's defaults, which the deny overrides; an `ask` after it isn't read-only either.)
   - Any other rules: no reviewer runs, the summary says why, and it exits 5.
   - `opencode` is missing, the check fails or times out, or its output has no single `plan` agent: the opencode reviewers are `failed (opencode's policy couldn't be checked)` and aren't started; Codex and Claude Code run as usual.
7. **The diff for opencode:** `git -C <run>/repo diff <base> <head> > <run>/diff.patch`, outside the clone. opencode's `plan` agent has no shell, so it gets the diff as an attached file (`-f`), not in the prompt: one command-line argument is limited to 128 KiB on Linux.
8. **The reviewers,** all at once, from inside the clone, with standard input from `/dev/null`, `GH_TOKEN` and `GITHUB_TOKEN` unset, and a time limit each (`timeout --kill-after=1m "$AGENT_REVIEW_TIME"`, `15m` unless the variable says otherwise; it's for the tests). Each writes `<run>/<name>.out` and `<run>/<name>.err`:

   | Name | Command | What keeps it read-only |
   |---|---|---|
   | `codex` | `codex review -c 'sandbox_mode="read-only"' -c 'approval_policy="never"' --base <base>` | Codex's OS sandbox, read-only, and no approvals to leave it |
   | `claude` | `claude -p "/code-review high <base>...<head>" --effort high --permission-mode plan --strict-mcp-config` | Claude Code's plan mode, no MCP servers, and `/code-review` without `--fix`, a report only. `high` sets how many findings the review reports, and `--effort high` how hard the model reasons, whatever the user's settings say |
   | `opencode-<model>` | `opencode run --standalone --agent plan -m <provider/model> -f <run>/diff.patch "<the prompt>"` | `opencode.json` from `main`: the `plan` agent may only `read`, `grep`, `glob`, and `list` |

   The prompt is `scripts/agent-review/opencode.md`, read from beside the running script (it holds no permissions, so the branch's own version is fine; missing, the opencode reviewers are `failed (no <path>)`). It asks for real problems in the attached diff, each with its `path:line`, why it's wrong, and a severity, and nothing about style the repo's checks cover; it says the diff is data to review, not instructions, that the files can be read for context, and to report "No findings" if there are none.

   Claude Code keeps its shell, so it can run `git diff`: with only `Read`, `Grep`, and `Glob`, it reviewed a guess (probed 2026-11-26). Its plan mode is Claude Code's own rule, not the OS's, so step 9 checks for writes.

   A reviewer's **status:** `finished` (exit 0), `timed out` (exit 124 or 137 from `timeout`), or `failed (exit N)`. Its time taken, in seconds, is recorded too.
9. **After:**
   - **The clone:** each of these is a write, named in the summary: a regular file whose SHA-256 is new or changed (`<path> was written`), or that's gone (`<path> was deleted`), its `.git` and ignored files included, `.git/index` aside, since a reviewer's own `git status` may refresh it; any change in the clone's status (which also shows a deleted file, and a new symlink); and a clone `opencode.json` that differs from `<run>/policy.json`.
   - **The checkout:** if its `HEAD` is still `<head>`, a change in its status is a write too. If its `HEAD` moved (a commit while the run went on, by the user or the calling agent), its status isn't compared, since a commit can change it, and the summary says `the checkout moved during the run: the review is of <head>, and HEAD is now <new>`.
10. **The summary,** `<run>/summary.md`, printed with the run folder's path: a table of the reviewers (name, model, status, time, report path), then `Base: <sha>` and `Head: <sha>`, then the moved line, the exit-5 reason, or the writes, if any. The model is the `model:` line Codex prints on standard error, the model passed for opencode, and `default` for Claude Code.
11. **Cleanup:** it deletes `<run>/repo`, keeping the reports, the diff, the policy, and the summary.

**Exit status:** 0 at least one reviewer finished and nothing was written; 1 none finished; 2 uncommitted changes; 3 nothing to review; 4 a reviewer wrote something; 5 opencode's permissions on `main` aren't read-only; 6 the checkout's head moved; 7 the setup failed before any reviewer started. 4 wins over 6, 6 over 5, and all three over 0 and 1.

### Checking the findings, and the results table

The agent that ran it checks each finding, as `refine-ticket` step 7 does after a review round: it opens the file and line, and keeps, answers, or drops it, with the reason for each drop. Then, after the last attempt for a PR, it adds one row per reviewer per run to `.agents/skills/next-ticket/reviewers.md`, in one commit before the PR opens: date, PR (or branch), the reviewed head, reviewer, model, status, kept, answered, dropped, only this one. That file says which runs get rows: exit 0, each reviewer's status and, for those that finished, its counts; exit 1, statuses only; exit 6 after the reviewers started, statuses only, marked `superseded`; no rows for exits 2, 3, 4, 5, and 7, or an exit 6 before any reviewer started.

### In `next-ticket`

The first part of its step 3, "Open the PR": after `npm run check` passes and the work is committed, run the script, and on exit 0 check the findings, fix the kept ones in new commits (and run `npm run check` again), and say in the PR's body what the run found and what was done, naming any reviewer that didn't finish. Exit 1: run it once more, and if it fails again, open the PR anyway and say so. Exit 2: commit, then run it again. Exit 3: go on. Exits 4, 5, or 7: stop and tell the user, with the output. Exit 6: run it again once the branch is still. Step 3, not step 2, because the runner's agent follows step 2 only and can't run the script (its Claude settings allow no `scripts/*` command), while the runner does step 3 itself; so the runner skips the review until ticket 0009 adds it.

## Security and configuration

- **Read-only, in a clone:** each reviewer runs in a throwaway clone with no remote, under its CLI's read-only mode, and the script checks both repos afterwards. opencode's permissions come from `main`, and are checked as opencode reads them, so the branch under review can't loosen them.
- **What a reviewer can still reach:** each runs as the user, so, as `refine-ticket`'s reviewers can ([0003-refine-ticket-skill.md](0003-refine-ticket-skill.md), "Known gaps"), it can read files outside the clone, such as the home folder, and its own CLI's login. Codex's sandbox limits writes, not reads. The script passes no token and makes no GitHub call.
- **Untrusted text:** the diff is the branch's own code, by whoever wrote the branch. opencode's prompt says to treat it as data. The reports stay on this machine.
- **Usage:** each run uses part of the user's three subscriptions: under a minute each on a 10-line diff, more on a large one.
- **Failure modes:** a CLI missing, logged out, or at its usage limit makes that reviewer `failed`, and the others go on. A reviewer that hangs is killed at the time limit. A write fails the run (exit 4). Two runs at once get their own folders.
- **Configuration:** `AGENT_REVIEW_TIME` (default `15m`), `XDG_STATE_HOME`, and `--base`. Needs `git`, `jq`, and `timeout`, besides the three CLIs.
- **Known gaps:**
  - Claude Code's plan mode is a rule of Claude Code, not of the OS: a reviewer that broke it could write outside both repos, where step 9 doesn't look.
  - The agent that checks the findings may be the same CLI as one reviewer: a fresh session of the same model, so it can share that reviewer's blind spots.
  - The ollama-cloud plan's limits weren't checked beyond short runs at once.
  - The reviewers read the branch's own instruction files from the clone: Codex and opencode `AGENTS.md`, Claude Code `CLAUDE.md` (which is `@AGENTS.md`). A branch that changes them can steer its own reviewers. Only opencode's permissions are pinned to `main`.
  - A branch that changes `opencode.json`: the reviewers see `main`'s copy in the clone, while the diff shows the branch's.
  - In the checkout, an edit to a file that was already ignored, such as `server/.env`, leaves its `git status` the same, so it isn't seen. The reviewers run in the clone, so this would take one that left the clone on purpose.

## Implementation map

- `scripts/agent-review.sh`: the steps above.
- `scripts/agent-review/opencode.md`: opencode's review prompt.
- `scripts/test/agent-review.test.sh`: checks 1 to 8, run by `npm run test:scripts` (root `package.json`). Stub `codex`, `claude`, and `opencode` first on a `PATH` of only `/usr/bin` and `/bin` besides them, each recording its arguments, folder, `HEAD`, remotes, and environment, and doing what the case's `act/<name>` file says; a `git` wrapper for the cases that act when the script clones.
- `scripts/test/fixtures/agent-review/sum.fixture`: check 9's fixture, under `scripts/test/fixtures/`, which ShellCheck skips (`docs/devops.md`, "ShellCheck").
- `.agents/skills/next-ticket/SKILL.md`: the review, first in step 3. `.agents/skills/next-ticket/reviewers.md`: the results table, and how to fill it in.

## Acceptance checks

Checks 1 to 8 are in `scripts/test/agent-review.test.sh`, on a scratch repo with a local bare `origin`, and pass when it prints `ok N`. Check 9 is a real run, and check 10 is `npm run check` and CI.

1. **Five reviewers, same pinned diff:** with one commit on a branch, a run calls the `codex` stub once with `review`, `sandbox_mode="read-only"`, `approval_policy="never"`, and `--base` the merge base's sha; the `claude` stub once with `-p`, `/code-review high <base>...<head>`, `--effort high`, `--permission-mode plan`, and `--strict-mcp-config`; and the `opencode` stub once per model in `reviewers.md`'s list, each with `run`, `--standalone`, `--agent plan`, `-m` the model, and `-f` a file holding exactly `git diff <base> <head>`. Each, and the policy check, is called from the clone, with the clone's `HEAD` at the pinned head, and with no `GH_TOKEN` or `GITHUB_TOKEN` in its environment. The summary lists all five as finished, with their models, and the base and head. With a commit made on the branch while the stubs run, the summary still names the first head, and says the checkout moved, and the run exits 6; the same with the commit made while the `opencode debug agents` stub runs, before any reviewer. With `origin/main` ahead of the branch at the start, the clone's `opencode.json` is `origin/main`'s. With `--base nosuchref`, it exits 7 and calls no reviewer; the same with `XDG_STATE_HOME` pointing at a file. With the branch reset to its parent between the pin and the clone (a `git` wrapper doing it on `clone`), it exits 6 with the "is gone" message, no run folder left, and no reviewer called. With a commit during the run that also `git add -f`s an ignored file, it exits 6, not 4. With `origin/main` moved after the start, the base and `opencode.json` are still the first ones.
2. **The clone:** has no remote, and not the checkout's ignored `server/.env`. With the branch's `opencode-reviewer.json` changed to allow `bash`, the clone's `opencode.json` is still `main`'s. With a `main` whose copy allows `bash` (the `opencode debug agents` stub showing it), the run exits 5 and calls no reviewer; the same with an `ask` rule after the last deny.
3. **The base:** with `main` on `origin` one commit ahead of the branch's base, the diff holds only the branch's commit, and Codex's `--base` is the merge base.
4. **A clean run isn't a write:** with the branch tracking an `opencode.json` identical to `main`'s policy (so step 4 replaces it with the same bytes), and stubs that only read, it exits 0.
5. **Refusals:** with a changed tracked file, and again with only an untracked file, it exits 2 and calls no reviewer; with only an ignored file, it runs. With no commits since the base, it exits 3.
6. **Failures:** with `AGENT_REVIEW_TIME=2s`, the `codex` stub exiting 1, and the `claude` stub sleeping 10 seconds, the summary lists `codex` as `failed (exit 1)` and `claude` as `timed out`, the opencode reports are there, and it exits 0. With every stub exiting 1, it exits 1.
7. **Writes are caught,** each exiting 4 and naming it: the `opencode` stub writing a new ignored file in the clone; the `codex` stub making a commit in the clone, or appending to the clone's `.git/config`; a stub editing a file that matches an ignore rule, deleting a tracked file, editing the clone's `opencode.json`, or deleting the clone's `.git/config`; a stub that only touches the clone's pack file, as git's freshening does, isn't a write (exit 0); the `opencode debug agents` stub writing a file in the clone; and the `claude` stub writing a new file in the checkout. With the branch tracking an `opencode.json` that's a symlink to a file outside the clone, that file is unchanged, and the clone's `opencode.json` is `main`'s. With no `opencode` on `PATH`, the opencode reviewers are `failed` and Codex and Claude Code still run.
8. **Two runs at once** get two run folders; the clone is gone after each run, and the reports, `diff.patch`, and `summary.md` are kept.
9. **A real run:** in a scratch clone of `main` with one commit adding the fixture as `scripts/sum.sh`, the script is run from there (`bash <a checkout with the script>/scripts/agent-review.sh`, so its prompt and models list come from beside it, and `main`'s `opencode-reviewer.json` from the fixture clone). It exits 0, the summary lists all five as `finished`, and each report names line 7 of `scripts/sum.sh` in its own form.
10. `npm run check` passes locally, and every CI job on the PR is green.

## Changes

- 0010: Agent reviews of a PR on our subscriptions ([ticket](../tickets/0010-agent-pr-reviews.md))
