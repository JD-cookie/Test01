# Check the shell scripts with ShellCheck

Status: **designed**. When the user marks it `ready`, it gets a number and this doc is renamed `NNNN-shellcheck.md`. In the PR that builds it, it moves to `docs/tickets/` (ticket 0006's layout).

Part 1 of the split of "Free static checks in CI and pre-commit" (see [the research](review-tools-research.md)), proposed 2026-11-26 and waiting for the user's OK (see "Readiness review"). The other parts, each its own row: zizmor on the workflows, gitleaks on commits, and lychee on the docs' links. None blocks another.

## Summary

The repo's tooling is shell: `scripts/ticket.sh`, `scripts/agent-run.sh`, `scripts/agent-token.sh`, their two test scripts, and the two git hooks, about 2,900 lines in all. Nothing checks them except their tests and the reviews: no linter runs on them. Several findings in the review rounds of PR #22 were shell mistakes of the kind a linter flags, such as an exit code that was lost.

[ShellCheck](https://www.shellcheck.net/) is a static analyser for shell scripts: it reads a script without running it and reports likely bugs, each with a code (`SC2086`, "Double quote to prevent globbing and word splitting") and a wiki page that explains it. It's free and runs offline.

This ticket runs it on every shell file in the repo: in the pre-commit hook when one changes, in `npm run check`, and in CI. Today's findings are fixed, or disabled one line at a time with the reason, as `scripts/agent-run.sh` already does twice (`# shellcheck disable=SC2016 # expanded inside the sandbox`, lines 96 and 366).

It's for the user and the agents: the obvious shell mistakes are caught before a commit, for free, instead of by a reviewer.

What doesn't change: what the scripts do, and their tests. A fix that changes behavior is a bug in the fix.

### Out of scope

- The other free checks: zizmor, gitleaks, and lychee are their own backlog rows.
- Shell code inside other files: `run:` steps in workflows (actionlint already runs ShellCheck on those when it's installed, see "Known gaps"), Markdown code blocks, and the runner's prompts.
- Formatting (`shfmt`) and rewriting scripts beyond what a finding needs.
- `.husky/_/`: husky's own generated files, ignored by git.

## Concepts

- **Finding:** one ShellCheck report: file, line, column, severity (`error`, `warning`, `info`, or `style`), code, and message.
- **Disable comment:** `# shellcheck disable=SC2016 # <reason>` on the line before the one it covers. ShellCheck reads the code, and the rest is a comment for people. This repo's rule: every disable names one code and gives its reason, and none covers a whole file.
- **Shell directive:** `# shellcheck shell=sh` near a file's top tells ShellCheck which shell runs a file that has no `#!` line, as the husky hooks don't.

## Processing

### The files checked

`scripts/lint-shell.sh` (new, `#!/bin/sh`) checks a fixed list, found the same way in a checkout and in the pre-commit hook's snapshot, which has no `.git` folder:
- every file under `scripts/` whose name ends in `.sh` (`find scripts -name '*.sh' -type f`), and
- every regular file directly in `.husky/` (today `pre-commit` and `commit-msg`), not `.husky/_/`.

It runs `shellcheck --external-sources --format=gcc` on them in one call, from the repo root (or the snapshot's root), with the default severity, so `style` findings count too. `--format=gcc` prints one finding per line (`file:line:col: severity: message [SCnnnn]`). It exits with ShellCheck's status: 0 for no findings, 1 for findings. `--external-sources` lets ShellCheck follow a `source` it can resolve.

The husky hooks have no `#!` line (husky runs them with `sh -e`), so each gets `# shellcheck shell=sh` as its first line.

### The version

ShellCheck's checks change between versions, so a different version locally and in CI would report different findings. Ubuntu 26.04, on the dev machine, packages 0.11.0 (`apt-cache policy shellcheck`, 2026-11-26), and Ubuntu 24.04, in CI, packages 0.9.0 ([packages.ubuntu.com](https://packages.ubuntu.com/noble/shellcheck)). So the version is pinned to **0.11.0**:
- `scripts/lint-shell.sh` first reads `shellcheck --version`. If it isn't on `PATH`, or the version line isn't `version: 0.11.0`, it prints `lint-shell: ShellCheck 0.11.0 is required, found <version or "none">. On Ubuntu 26.04: sudo apt install shellcheck` and exits 2.
- CI downloads the release from ShellCheck's GitHub releases, `shellcheck-v0.11.0.linux.x86_64.tar.xz`, and checks its SHA-256 against a value written in the workflow, before it unpacks it. The builder records that value from the release (the release page lists no checksums, so the builder downloads the file and computes it once, and says so in the PR).

### Where it runs

- **Root `npm run check`** runs `npm run lint:shell` first (`"lint:shell": "sh scripts/lint-shell.sh"` in the root `package.json`). It's fast: a few seconds for about 2,900 lines.
- **The pre-commit hook** (`.husky/pre-commit`) runs it on the staged snapshot when anything under `scripts/` or `.husky/` is staged. Today it looks only at `server/`, `app/`, and `scripts/` (for `test:scripts`). `lint:shell` runs before `test:scripts`, since it's much faster.
- **CI:** the `scripts` job in `.github/workflows/ci.yml` gets two steps before `npm run test:scripts`: download and check ShellCheck 0.11.0 into `$RUNNER_TEMP`, add it to `PATH`, then `npm run lint:shell`. No new permissions, no new action.
- **The runner:** its checks run the root `npm run check` in the sandbox, so they run `lint:shell` too. The sandbox has no network, but ShellCheck is a binary on the host, readable inside it. `scripts/agent-run.sh check` adds `shellcheck` to the tools it requires, so a missing one fails at setup with the install line above, not as three failed tries.

### Today's findings

The builder installs 0.11.0, runs `npm run lint:shell` on `main`, and handles every finding before anything else:
- fix it, if the fix keeps the behavior (the scripts' tests, `npm run test:scripts`, still pass), or
- disable it on that line, with the reason, if the code is right as it is (for example `SC2016` on a `$` meant for another shell).

The PR's description lists the findings by code, with the count fixed and disabled for each. The number isn't known yet: ShellCheck isn't installed here, and installing it is the user's call (see "Tasks for the user"). If it's large enough to make the PR hard to review (more than about 100), the builder stops and asks the user whether to split the fixes out.

## Security and configuration

- **The download is pinned:** CI fetches one file over HTTPS from GitHub and checks its SHA-256 before using it, the same idea as pinning actions to a commit SHA (`AGENTS.md` rule 5). A changed file fails the step.
- **No secrets, no new permissions:** the step runs in the existing `scripts` job, with `contents: read`.
- **Failure modes:** GitHub's releases unreachable in CI: the step fails, and a rerun fixes it. ShellCheck missing or another version locally: `lint:shell` exits 2 with the install line, and the hook refuses the commit. A finding: `lint:shell` exits 1 with the findings, and the hook refuses the commit, as for a failing test.
- **The project's rules:** rule 3, `docs/devops.md`'s CI and "Run the tests" sections, and the runner's spec (`docs/features/0007-agent-runner.md`, its setup check's tool list), in the same PR. Rule 5, as above. Rules 1, 2, and 4 don't apply.
- **Known gaps:**
  - actionlint runs ShellCheck on workflows' `run:` steps when it finds it on `PATH`. The repo's documented actionlint command runs in a container without ShellCheck, so those steps stay unchecked. Out of scope here.
  - Shell inside Markdown and the runner's prompts isn't checked.

## Tasks for the user

1. **Install ShellCheck** on the dev machine, before the PR merges (the hook and the runner need it): `sudo apt install shellcheck`. The builder checks with `shellcheck --version`, which must say `version: 0.11.0`.

## Implementation map

- `scripts/lint-shell.sh` (new): the file list, the version check, and the ShellCheck call.
- `scripts/test/lint-shell.test.sh` (new): checks 2 to 5 below, run by `npm run test:scripts`.
- `package.json`: `lint:shell`, `check` runs it first, and `test:scripts` runs the new test.
- `.husky/pre-commit`: runs `lint:shell` when `scripts/` or `.husky/` has staged changes. `.husky/pre-commit` and `.husky/commit-msg`: `# shellcheck shell=sh`.
- `.github/workflows/ci.yml`: the two steps in the `scripts` job.
- `scripts/agent-run.sh`: `shellcheck` in `check`'s tools.
- The shell files themselves: the fixes and disable comments for today's findings.
- `docs/devops.md`: the CI table, "Run the tests", and the hook's list of parts. `README.md`: the hook's description ("The checks run automatically") and the setup line for ShellCheck. `docs/features/0007-agent-runner.md`: the setup check's tools, with a Changes line.

## Acceptance checks

1. **Today's code is clean:** on the PR's branch, `npm run lint:shell` exits 0, locally and in CI: the `scripts` job's log shows the ShellCheck 0.11.0 download checked, and `lint:shell` with no findings.
2. **A finding fails:** in `scripts/test/lint-shell.test.sh`, a scratch tree with `scripts/x.sh` containing `cp $1 /tmp` makes `lint-shell.sh` exit 1 and print a line with `[SC2086]`. The same with that line in a scratch `.husky/pre-commit` (no `#!`, with the directive). A scratch tree with only clean files exits 0. These cases use the real ShellCheck, and print `skip N` if it isn't 0.11.0, so the test passes on a machine without it, as the `bwrap` cases do.
3. **A disable needs its code:** `# shellcheck disable=SC2086 # reason` before that line makes it exit 0.
4. **The version:** with a `shellcheck` stub first on `PATH` that prints `version: 0.9.0`, it exits 2 with the install line; with no `shellcheck` on `PATH`, the same with "found none". The real ShellCheck is never called then.
5. **`.husky/_` is skipped:** a scratch `.husky/_/h` with a finding doesn't fail it.
6. **The hook:** with a finding staged in a script, `git commit` in a scratch clone fails and prints the finding; with only `server/` staged, `lint:shell` doesn't run (its line isn't in the hook's output). Checked by hand once on the branch, with the output in the PR, since the hook isn't under test today.
7. **The runner's setup:** `scripts/agent-run.sh check` with `PATH` lacking `shellcheck` reports it missing and exits 1 (a case added to `scripts/test/agent-run.test.sh`, as for the other tools).
8. `npm run check` passes locally, and every CI job on the PR is green.

## Readiness review

Refined 2026-11-26 by Claude Code (claude-opus-5-5), while the user was away: the split and the decisions below wait for the user.

- **Goal, restated:** catch shell mistakes in the repo's scripts and hooks with a free linter, before a commit and in CI, instead of by a reviewer; the scripts' behavior stays the same.
- **Is it needed:** not built: no `shellcheck` call in the repo, CI, or hooks (`grep -rn shellcheck`: only the two disable comments in `scripts/agent-run.sh`). No overlap with another row. Not dropped before (the backlog's history).
- **Split:** "Free static checks in CI and pre-commit" fails "Fits one PR" (item 4): four tools, each with its own install, version, findings on today's code, and places to run, whose checks could each ship alone. Proposed: one row per tool, none blocking another, ShellCheck first. Waiting for the user's OK.
- **Questions for the user** (recommended answers; "yes" accepts):
  - Q1, the split above → yes.
  - Q2, how ShellCheck is installed → apt on the dev machine (0.11.0 on Ubuntu 26.04), and the 0.11.0 release, checked by SHA-256, in CI; `lint-shell.sh` refuses another version.
  - Q3, which findings count → all severities, `style` included, since the code is small and the disables carry reasons.
  - Q4, today's findings → fixed, or disabled per line with the reason; never a file-wide or repo-wide disable.

## Decisions made for this ticket

None yet: Q1 to Q4 wait for the user.
