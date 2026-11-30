# Check the shell scripts with ShellCheck

Status: built (2026-11-29), as ticket 0011, by Claude Code (claude-opus-5-5) in a session with the user (claim `298a6e51`, `claude-00cb8987`).

**Spec docs changed:** [docs/devops.md](../devops.md) (its new "ShellCheck" section, the CI table, "Run the tests", and the runner's setup line), [0007-agent-runner.md](../features/0007-agent-runner.md), [0008-ticket-system.md](../features/0008-ticket-system.md).

Part 1 of the split of "Free static checks in CI and pre-commit" (see [the research](https://github.com/JD-cookie/Test01/blob/4e64c45f06332868987d91f7404ed8d150592817/docs/backlog/review-tools-research.md)), proposed 2026-11-26 and approved by the user 2026-11-27. The other parts, each its own row: zizmor on the workflows, gitleaks on commits, and lychee on the docs' links. None blocks another.

## Summary

The repo's tooling is shell: `scripts/ticket.sh`, `scripts/agent-run.sh`, `scripts/agent-token.sh`, their two test scripts, and the two git hooks, about 2,900 lines in all. Nothing checks them except their tests and the reviews: no linter runs on them. Several findings in the review rounds of PR #22 were shell mistakes of the kind a linter flags, such as an exit code that was lost.

[ShellCheck](https://www.shellcheck.net/) is a static analyser for shell scripts: it reads a script without running it and reports likely bugs, each with a code (`SC2086`, "Double quote to prevent globbing and word splitting") and a wiki page that explains it. It's free and runs offline.

This ticket runs it on every shell script in the repo, found by its name or its `#!` line wherever it is, and on the git hooks in `.husky/`: in the pre-commit hook, in `npm run check`, and in CI. A script added later, in any folder, is checked without changing the list. Today's findings are fixed, or disabled one line at a time with the reason, as `scripts/agent-run.sh` already does twice (line 96, `# shellcheck disable=SC2016 # expanded by the shell git starts for the helper, not here`, and line 366, `… # expanded inside the sandbox`).

It's for the user and the agents: the obvious shell mistakes are caught before a commit, for free, instead of by a reviewer.

What doesn't change: what the scripts do, and their tests. A fix that changes behavior is a bug in the fix.

**Who builds it:** a session with the user, not the runner. It changes `.github/workflows/ci.yml`, and the runner's App can't push a workflow change (`docs/features/0007-agent-runner.md`, "The App's permissions"). The runner would still claim it as the first free `ready` ticket, so the user doesn't run the runner between the ready PR's merge and the session's claim ("Tasks for the user"). The runner isn't on a timer yet (part 3), so it only runs when the user starts it.

### Out of scope

- The other free checks: zizmor, gitleaks, and lychee are their own backlog rows.
- Shell code inside other files: `run:` steps in workflows (see "Known gaps"), Markdown code blocks, and the runner's prompts.
- Formatting (`shfmt`) and rewriting scripts beyond what a finding needs.
- `.husky/_/`: husky's own generated files, ignored by git.
- Test fixtures under `scripts/test/fixtures/`: inputs that are wrong on purpose (see "The files checked").

## Concepts

- **Finding:** one ShellCheck report: file, line, column, severity (`error`, `warning`, `info`, or `style`), code, and message.
- **Disable comment:** `# shellcheck disable=SC2016 # <reason>` on the line before the command it covers. Placed right after the `#!` line, before the first command, ShellCheck applies it to the whole file, so a disable never goes there. ShellCheck reads the code, and the rest is a comment for people. This repo's rule: every disable names one code and gives its reason, and none covers a whole file.
- **Shell directive:** `# shellcheck shell=sh` near a file's top tells ShellCheck which shell runs a file that has no `#!` line, as the husky hooks don't.

## Processing

### The files checked

`scripts/lint-shell.sh` (new, a bash script, `#!/usr/bin/env bash`, run as `bash scripts/lint-shell.sh`) finds the files itself, in two steps.

**The candidates,** from the folder it runs in, which is the root of a checkout or of the pre-commit hook's snapshot:
- **In a checkout** (a `.git` folder or file at the root, as in a clone, a worktree, CI's checkout, and the runner's clone): `git ls-files -z --cached --others --exclude-standard`, the tracked files and the untracked ones that aren't ignored, skipping any that isn't a regular file (a tracked file deleted in the working tree) and any reached through a symlink, its own name or a folder on its path: the file is kept only if `realpath -e` of it is exactly the root's `pwd -P` plus its path. So nothing outside the repo is read through a link, a tracked `tools/` replaced by a link included; the file a link points to inside the repo is a candidate itself. So `node_modules/`, `.husky/_/` (its own `.gitignore` is `*`), and other ignored files are never read, and a new script is checked before it's added.
- **In the hook's snapshot** (no `.git`): `find . -name node_modules \( -type d -o -type l \) -prune -o -type f -print0` (`-type f` leaves out symlinks, as above). The hook makes the snapshot from the tree being committed, not straight from the index (new in this ticket):

  ```sh
  tree=$(git write-tree)
  GIT_INDEX_FILE="$tmp_index" git read-tree "$tree"
  GIT_INDEX_FILE="$tmp_index" git checkout-index --all --prefix="$snapshot/"
  ```

  `git write-tree` reads the index git is committing (`GIT_INDEX_FILE`, which `git commit -- <paths>` points at a temporary one), and `$tmp_index` is a new file in the hook's temporary folder, removed with it. Today's `git checkout-index --all` on the real index differs from the commit in two ways, both probed 2026-11-29: it leaves out a file marked skip-worktree (as in a sparse checkout), which is in the commit, and it writes an empty file for an intent-to-add entry (`git add -N`), which isn't, so ShellCheck would fail an unrelated commit with `SC2148` on it. From the tree, neither happens, and `git commit -- a` gave the hook exactly the committed `a` and `b`. So the snapshot holds exactly the commit's files, plus the symlinks to `node_modules` the hook adds, which are pruned.

In both modes, a path inside a `node_modules` folder (or a link named `node_modules`, as the hook adds) is skipped, even if it's tracked (force-added), so the two modes agree. A file that is itself named `node_modules` isn't skipped. Other tracked files are candidates in both, even if they match an ignore rule: they're in the index.

Names are read NUL-separated into a bash array and passed to ShellCheck as arguments, each as `./<path>` (as `find` prints them) and after `--`, so a name with a space or a new line works, and one starting with `-` isn't read as an option or as standard input (probed 2026-11-29: `shellcheck --norc --format=gcc --x.sh` exits 3, "unrecognized option"; `-- -`, for a file named `-`, reads standard input; `-- ./-` reports the file). Findings print as `./scripts/x.sh:…`.

**If listing fails:** `git ls-files`, `find`, or the `sort -zu` that orders and de-duplicates the names (git lists a path in a merge conflict once per stage) exiting non-zero, `realpath -e` failing on a regular file (which always resolves, so a failure would skip it unchecked), a candidate that can't be opened for its first line (`read` also returns 1 at the end of a file with no new line, so only a failed open counts), a missing candidate with a folder on its path that exists but can't be searched (which `-f` can't tell from a deleted file), or `mktemp` failing, makes it print `lint-shell: couldn't list the files to check: <the command's message, or the file>` and exit 11, without running ShellCheck, even if some names came out first: a partial list would pass files it never checked. That's why the script is bash, not `sh`: the repo's other big scripts are bash already, and bash is on the dev machine, in CI, and in the runner's sandbox.

**The shell files,** among the candidates: a file is checked if any of these holds:
1. its name ends in `.sh` or `.bash`;
2. it's directly in `.husky/`: husky runs every file there as a hook with `sh -e`, whatever its first line (`.husky/_/h`: `sh -e "$s" "$@"`), so each one is shell, and is always checked, as `sh` (`--shell=sh`, in a second ShellCheck call), whatever its `#!` line or `shell=` directive says;
3. its first line is a `#!` line that runs `sh`, `bash`, `dash`, `ksh`, or `busybox sh`, directly or through `env`: `#!/bin/sh`, `#!/usr/bin/env bash`, `#!/bin/bash -e`. The program is the last part of the `#!` line's first word's path; if that's `env`, it's the first word after it that isn't an option (`-S`, `-i`, `--`, `-iS`), an option's argument, or an assignment (`NAME=value`). Short options are read left to right: `-u`, `-C`, and `-a` take the rest of the word as their argument if there is any (`-uLC`), or else the next word (`-u LC`), and the long forms `--unset`, `--chdir`, and `--argv0` take the next word; `-S` with more in its word (`-Sbash`) starts its string there. Words are split on spaces and tabs, with the quotes `env -S` reads: `'…'` keeps what's inside, and in `"…"` and outside quotes a backslash keeps the next character, except that `\_` outside quotes ends a word, as a space does. Nothing in the line is evaluated. So `#!/usr/bin/env -S -- bash`, `#!/usr/bin/env -S -u X LC_ALL=C bash`, `#!/usr/bin/env -S FOO='a b' bash`, `#!/usr/bin/env -S bash\_-e`, and `#!/usr/bin/env -S -uLC sh` are shell. (Without `-S`, Linux passes everything after `env` to it as one argument, so only `#!/usr/bin/env bash`, with one word, works that way.) The first line's trailing carriage return, if any, is dropped first.

A `#!` line wins over the name, but not over the place: a file outside `.husky/` whose first line is a `#!` line for anything else (`#!/bin/zsh`, `#!/usr/bin/env node`) isn't checked, even if it's named `.sh`. A hook with such a line, or with a `bash` one, is checked as `sh`, which is right: husky runs it with `sh`. A file checked by its name or place with no `#!` line needs a `# shellcheck shell=<sh, bash, dash, or ksh>` line, as the hooks get (below); without one, ShellCheck reports `SC2148`, which fails the check like any finding.

Except:
- anything under `scripts/test/fixtures/`, inputs for the scripts' tests that are wrong on purpose. Ticket 0010's `scripts/test/fixtures/agent-review/sum.fixture` starts with `#!/bin/sh` and has four planted bugs, which its reviewers must find. A new folder of such fixtures goes there too.
- anything under `.husky/_/`, by name as well, in case the ignore file is missing.

Today that's the 5 `.sh` files under `scripts/` and the 2 hooks: checked 2026-11-29, `git ls-files` lists 94 files, and no other one has a shell `#!` line. Reading the first line of each of the 94 takes milliseconds.

Not shell for this check: `zsh` and `fish` scripts (ShellCheck doesn't support them), and scripts for other interpreters (`#!/usr/bin/env node`).

It runs, from the root of the checkout or the snapshot:

```sh
env -u SHELLCHECK_OPTS shellcheck --norc --format=gcc -- <files>
```

- `--norc` and the unset `SHELLCHECK_OPTS` make the result the same for everyone: ShellCheck otherwise reads options from that variable and from `.shellcheckrc` files, in the tree and in the home folder ([ShellCheck's manual](https://github.com/koalaman/shellcheck/blob/master/shellcheck.1.md)), so a local setting could hide a finding CI reports.
- The default severity, so `style` findings count too (Q3).
- `--format=gcc` prints one finding per line, `file:line:col: severity: message [SCnnnn]`.
- No `--external-sources`: ShellCheck then reads only the files it's given, so a sourced file outside the hook's snapshot can't change the result. The repo's scripts source nothing: the one `.` is in `scripts/test/agent-run.test.sh:218`, inside a heredoc that writes a stub, so ShellCheck reads it as text (no `SC1090` in today's run).

It exits with ShellCheck's own status (0 no findings, 1 findings, 2 to 4 ShellCheck's errors), except for the version check below, which exits 10, and a failed listing (above), which exits 11, and an unknown option or more than one argument, which exits 12 (decided in the build): statuses ShellCheck doesn't use. With no shell files found, it exits 0 without running ShellCheck.

The husky hooks have no `#!` line (husky runs them with `sh -e`), so each gets `# shellcheck shell=sh` as its first line.

### The version

ShellCheck's checks change between versions, so a different version locally and in CI would report different findings. Ubuntu 26.04, on the dev machine, packages 0.11.0 (`apt-cache policy shellcheck`, 2026-11-26), and Ubuntu 24.04, in CI, packages 0.9.0 ([packages.ubuntu.com](https://packages.ubuntu.com/noble/shellcheck)). So the version is pinned to **0.11.0**, in one constant at the top of `scripts/lint-shell.sh`:
- `scripts/lint-shell.sh --version-only` checks only the version. Both modes check it first: if `shellcheck` isn't on `PATH`, or `env -u SHELLCHECK_OPTS shellcheck --version` (the variable unset here too, so a stale option in it can't make the probe fail) has no line `version: 0.11.0`, it prints `lint-shell: ShellCheck 0.11.0 is required, found <version, or "none">. On Ubuntu 26.04: sudo apt install shellcheck && sudo apt-mark hold shellcheck` and exits 10.
- CI downloads the release from ShellCheck's GitHub releases, `https://github.com/koalaman/shellcheck/releases/download/v0.11.0/shellcheck-v0.11.0.linux.x86_64.tar.xz`, and checks its SHA-256 against a value written in the workflow, before it unpacks it. The builder records that value from the release (the release page lists no checksums, so the builder downloads the file, computes it, and says so in the PR).
- Moving to a newer version later means changing the constant, CI's URL and checksum, and the dev machine's ShellCheck in the same PR, with any new findings handled.

### Where it runs

- **Root `npm run check`** runs `npm run lint:shell` first (`"lint:shell": "bash scripts/lint-shell.sh"` in the root `package.json`). It's fast: 1.6 seconds for today's 2,933 lines (measured 2026-11-29).
- **The pre-commit hook** (`.husky/pre-commit`): today it runs checks for `server/`, `app/`, and `scripts/`, and makes its snapshot only when one of those has staged changes. It gets a fourth step that runs on **every commit**: it makes the snapshot (from the commit's tree, above, which the other parts' checks get too), prints `pre-commit: running ShellCheck on the staged content`, and runs `bash "$snapshot/scripts/lint-shell.sh"` from the snapshot's root, before the other checks, since it's the fastest. Every commit, because a shell file can now be anywhere and named anything, so only `lint-shell.sh` knows which files are shell; it costs 1.6 seconds, and needs no `node_modules`. A change under `scripts/` still runs `test:scripts` after it, as now. A commit made in a checkout without ShellCheck 0.11.0 is refused with the install message, docs-only commits included: the user's task below installs it, and clones made only to run reviewers don't install the hooks (they never run `npm install`).
- **CI:** the `scripts` job in `.github/workflows/ci.yml` gets two steps before `npm run test:scripts`: download and check ShellCheck 0.11.0 into `$RUNNER_TEMP`, add it to `PATH` (`$GITHUB_PATH`), then `npm run lint:shell`. No new permissions, no new action. So the test cases that need the real ShellCheck run in CI.
- **The runner:** its checks run the root `npm run check` in the sandbox, so they run `lint:shell` too. The sandbox has no network, but ShellCheck is a binary on the host, readable inside it. `scripts/agent-run.sh check` adds a line for it: it runs `bash scripts/lint-shell.sh --version-only` from the script's own folder, and prints `ok: shellcheck 0.11.0` or `FAIL:` and that script's message. So a missing or wrong ShellCheck fails at setup, not as three failed tries. Setup reads the pin of the checkout the runner runs from, and the clone uses `origin/main`'s, which can be newer just after a pin change. The clone has the hooks installed (`hooksPath = .husky/_`, `scripts/agent-run.sh:139`, populated by its `npm ci`), and `scripts/ticket.sh claim` commits the claim with a plain `git commit` (`scripts/ticket.sh:335`), so the hook's ShellCheck step runs on the claim commit. With a mismatch, it fails with `lint-shell`'s version message; the claim exits 2 with nothing pushed ("the claim commit failed (see above), so nothing was pushed"), and the runner prints that output and exits with "the claim failed (exit 2)" (`scripts/agent-run.sh:641-647`). No ticket is claimed and no PR opened, and the output says what to install. A pin change's PR updates the dev machine too ("The version").

### Today's findings

The builder's first steps, after the user's task below is done: write `scripts/lint-shell.sh`, run it on the branch (which is still `main`'s code), and handle every finding before anything else:
- fix it, if the fix keeps the behavior (the scripts' tests, `npm run test:scripts`, still pass), or
- disable it on that line, with the reason, if the code is right as it is (for example `SC2016` on a `$` meant for another shell).

The PR's description lists the findings by code, with the count fixed and disabled for each. If the builder's count is more than about 100, it stops and asks the user whether to split the fixes out.

**Counted 2026-11-29,** with ShellCheck 0.11.0 from apt, on `main` at a2ee1cf, as `lint-shell.sh` will run it (`env -u SHELLCHECK_OPTS shellcheck --norc --format=gcc` on the 7 files): 22 findings, in 2,933 lines. With `--format=gcc`, `info` and `style` both print as `note`.
- `.husky/commit-msg:1`, `.husky/pre-commit:1`: `SC2148` (error), no shell known. The `# shellcheck shell=sh` lines fix both; checked as `sh` (`--shell=sh`), the two hooks have no findings.
- `scripts/agent-run.sh` (5): `SC2100` at 40 (`LABEL_RUN=agent-run` read as arithmetic: a false alarm, quoting the value fixes it); `SC2016` at 370 and 505; `SC1112` at 521 (a `’` in the JavaScript inside a quoted heredoc, part of the PR description's heading); `SC2012` at 717.
- `scripts/agent-token.sh:58`: `SC3043` (warning), `local` in a `#!/bin/sh` script. Ubuntu's `dash` has `local`, but POSIX doesn't.
- `scripts/test/agent-run.test.sh` (9): `SC2100` at 67 (the same false alarm, `AGENT=runner-…`); `SC2010` at 302 and 457; `SC2012` at 304 and 307; `SC2016` at 800; `SC2028` at 917; `SC2030` at 1047 and `SC2031` at 1049 (a `PATH` change in a subshell, likely meant).
- `scripts/test/ticket.test.sh` (5): `SC2129` at 228, 257, 348, 368, and 411 (style: several `>>` to one file).

So 20 to fix or disable after the shell directives, well under 100: they fit this PR.

**As built** (the same 22, re-run on the branch): 13 fixed, 9 disabled on their line with the reason.

| Code | Where | Count | What was done |
|---|---|---|---|
| `SC2148` | the two hooks | 2 | fixed: `# shellcheck shell=sh` as the first line |
| `SC2100` | `LABEL_RUN` in `agent-run.sh`, `AGENT` in its test | 2 | fixed: the values quoted, with a comment |
| `SC1112` | `agent-run.sh`, the `’` in the JavaScript | 1 | fixed: written `\u2019` in the JavaScript string, the same character |
| `SC3043` | `agent-token.sh:58` | 1 | fixed: `local out` dropped; `out` is used only in that function, and no other variable has the name |
| `SC2030`, `SC2031` | `agent-run.test.sh:1047`, `:1049` | 2 | fixed: `PATH=… "$runner" check` as a prefix in the subshell, instead of `export` |
| `SC2129` | `ticket.test.sh`, five cases | 5 | fixed: each case's rows written in one `{ …; } >>"$T/rows"` |
| `SC2016` | `agent-run.sh:370`, `:505`, `agent-run.test.sh:800` | 3 | disabled: the `$` is for the sandbox's `sh`, for `node` (JavaScript), and for a stub's `sh`. The first already had a disable, on the line before `sandbox_cmd`, so it covered that command, not the `timeout` it was meant for: moved |
| `SC2012` | `agent-run.sh:717`, `agent-run.test.sh:304`, `:307` | 3 | disabled: `ls` of the runner's and the stubs' own file names |
| `SC2010` | `agent-run.test.sh:302`, `:457` | 2 | disabled: the same |
| `SC2028` | `agent-run.test.sh:917` | 1 | disabled: the `\n` is for the `printf` in the line the test writes |

The new `scripts/lint-shell.test.sh` has two more `SC2016` disables, for the `$1` in its scratch scripts. The scripts' tests pass with every change, so the behavior is the same.

## Security and configuration

- **The download is pinned:** CI fetches one file over HTTPS from GitHub and checks its SHA-256 before using it, the same idea as pinning actions to a commit SHA (`AGENTS.md` rule 5). A changed file fails the step.
- **No secrets, no new permissions:** the step runs in the existing `scripts` job, with `contents: read`.
- **Failure modes:** GitHub's releases unreachable in CI: the step fails, and a rerun fixes it. ShellCheck missing or another version locally: `lint:shell` exits 10 with its message, and the hook refuses the commit. A finding: exit 1 with the findings, and the hook refuses the commit, as for a failing test. ShellCheck's own error: its status, 2 to 4, and its message. The listing failing, or a candidate unreadable: exit 11 ("If listing fails").
- **The project's rules:** rule 3, the spec docs in the same PR, each with a line in its Changes section: [`docs/devops.md`](../devops.md) (the CI table, "Run the tests", and a ShellCheck line in its setup); the runner's spec, [`docs/features/0007-agent-runner.md`](../features/0007-agent-runner.md) (its setup check, its implementation map's CI job and hook lines, and its acceptance checks' list of stubbed commands, which gains `shellcheck`); and the ticket system's spec, [`docs/features/0008-ticket-system.md`](../features/0008-ticket-system.md) (its line on what `npm run test:scripts` runs, which gains the new test). Rule 5, as above. Rules 1, 2, and 4 don't apply.
- **Known gaps:**
  - Workflows' `run:` steps aren't checked by this ticket. actionlint runs ShellCheck on them, and the image in `AGENTS.md`'s actionlint command includes it: checked 2026-11-29 on the cached `docker.io/rhysd/actionlint:latest` (actionlint 1.7.12, `/usr/local/bin/shellcheck` 0.11.0), and today's workflows pass. But that command is run by hand, before workflow changes, and its image isn't pinned, so a later pull can bring another ShellCheck. Running actionlint in CI, pinned, would fit with the zizmor row.
  - A shell script with neither a shell name nor a shell `#!` line (a file meant to be sourced, named `env` or `functions`) isn't found. Give it a `.sh` name and a `# shellcheck shell=` line.
  - Shell inside Markdown and the runner's prompts isn't checked.
  - Git runs the hook from the working tree, not the staged one: a commit that stages a changed `.husky/pre-commit` while the working tree's copy is deleted or different runs the working tree's. CI's `lint:shell` still checks the committed hooks.

## Tasks for the user

1. **Don't run the runner** (`scripts/agent-run.sh`) from the ready PR's merge until the building session has claimed this ticket by name (`scripts/ticket.sh claim 0011-shellcheck <agent>`): the runner would claim it, and couldn't push it. The builder checks that the claim is the session's: `git log -1 --format=%B origin/NNNN-shellcheck` after `git fetch` ends with `Claimed-By: <the session's agent name>` (`scripts/ticket.sh list` shows only that a claim exists).
2. **Install ShellCheck 0.11.0** on the dev machine, before the build starts (the builder needs it for today's findings, and the hook and the runner need it after): `sudo apt install shellcheck`, then `sudo apt-mark hold shellcheck`, so an upgrade can't move it past the pin. Done 2026-11-29. The builder checks with `bash scripts/lint-shell.sh --version-only`, which prints nothing and exits 0.

## Implementation map

- `scripts/lint-shell.sh` (new, bash): the candidates, the shell-file rules and their exceptions, the version check, and the ShellCheck call.
- `scripts/test/lint-shell.test.sh` (new): checks 2 to 6 below, run by `npm run test:scripts`.
- `package.json`: `lint:shell`, `check` runs it first, and `test:scripts` runs the new test.
- `.husky/pre-commit`: the ShellCheck step on every commit, and the snapshot made every time, from the commit's tree. `.husky/pre-commit` and `.husky/commit-msg`: `# shellcheck shell=sh`.
- `.github/workflows/ci.yml`: the two steps in the `scripts` job.
- `scripts/agent-run.sh`: the `shellcheck` line in `check`. `scripts/test/agent-run.test.sh`: a `shellcheck` stub that prints `version: 0.11.0`, beside the other stubs, so its cases pass on a machine without ShellCheck, and check 7.
- The shell files themselves: the fixes and disable comments for today's findings.
- `docs/backlog/0010-agent-pr-reviews.md` (ready, not built): its fixture's note, which says the fixture escapes ShellCheck by not being named `.sh`, says instead that it's under `scripts/test/fixtures/`, which this check skips (done in this ticket's ready PR).
- `docs/devops.md`, `docs/features/0007-agent-runner.md`: as in "The project's rules". `docs/backlog/agent-timer.md` (part 3's design, not built): its `install` copies `scripts/lint-shell.sh` beside `agent-run.sh`, since the runner's setup check runs it from its own folder. `README.md`: the hook's description ("The checks run automatically") and ShellCheck in its setup. `AGENTS.md`: "Verify", whose `npm run check` comment then lists ShellCheck and the scripts' tests.

## Acceptance checks

1. **Today's code is clean:** on the PR's branch, `npm run lint:shell` exits 0, locally and in CI: the `scripts` job's log shows the ShellCheck 0.11.0 download checked, and `lint:shell` with no findings.
2. **A finding fails:** in `scripts/test/lint-shell.test.sh`, in a scratch git repo with the files committed, `scripts/x.sh` holding the two lines `#!/bin/sh` and `cp $1 /tmp` makes `lint-shell.sh` exit 1 and print a line ending `[SC2086]`. The same with a scratch `.husky/pre-commit` holding `# shellcheck shell=sh` and `cp $1 /tmp`. A scratch repo with only clean files exits 0. Like `scripts/test/ticket.test.sh` (its line 18), the test first unsets the variables git sets while it runs a hook (`GIT_DIR`, `GIT_INDEX_FILE`, `GIT_WORK_TREE`, and the others it lists), since the pre-commit hook runs it; otherwise its scratch repos' git commands would reach the repo being committed. These cases, and those of checks 3 to 6 that run ShellCheck, need the real ShellCheck 0.11.0, and print `skip N` without it, as the `bwrap` cases do; CI has it, so they run there.
   - **Found anywhere:** the same finding in each of `tools/a.sh`, `app/b.bash`, an extensionless `bin/c` starting `#!/usr/bin/env bash`, `bin/d` starting `#!/bin/bash -e`, `bin/e` starting `#!/usr/bin/env -S sh -eu`, `my dir/f.sh` (a space), and a `.sh` whose name has a new line: each is reported, once.
   - **Not shell, not checked:** `bin/g` starting `#!/usr/bin/env node`, `bin/h` starting `#!/bin/zsh`, `z.sh` starting `#!/bin/zsh`, a `notes.txt`, `scripts/test/fixtures/i/j.fixture` and `scripts/test/fixtures/k.sh`, `vendor/node_modules/m/n.sh` committed with `git add -f`, and a committed `bad.sh` symlink to a file outside the repo, each holding the finding: none is reported, and the run exits 0.
   - **Names and directives:** a root `--dash.sh` with the finding is reported, and so is a root file named `-` starting `#!/bin/sh`, as `./-`. `q.sh` holding only `cp $1 /tmp`, with no `#!` line and no `shell=` directive, reports `[SC2148]`.
   - **Listing fails:** (also a failing `realpath`, a mode-`000` file, and a tracked file in a mode-`000` folder, each exit 11, while a tracked file deleted in the working tree is skipped with exit 0; added in review) with a `git` stub first on `PATH` that prints one valid NUL-terminated path and exits 1, and a `shellcheck` stub that records its calls and prints `version: 0.11.0`, it exits 11 with the message, and the stub's only call is `--version`.
   - **The `#!` forms:** each of `#!/usr/bin/env -S -- bash`, `#!/usr/bin/env -S -u X LC_ALL=C bash`, `#!/usr/bin/env -iS bash`, `#!/bin/busybox sh`, `#!/usr/bin/env -S FOO='a b' bash`, `#!/usr/bin/env -S "X=1 2" sh`, `#!/usr/bin/env -S bash\_-e`, `#!/usr/bin/env -S -uLC sh`, and `#!/usr/bin/env -Sbash`, as the first line of an extensionless file with the finding, is reported. Hooks are checked as `sh`: a `.husky/post-merge` starting `#!/usr/bin/env node` reports the finding (`SC2086`), and a `#!/bin/bash` hook and a `# shellcheck shell=bash` hook with an array report `SC3030`.
   - **Links on the path:** a committed `tools/x.sh`, with `tools/` then replaced in the working tree by a link to an outside folder holding a `x.sh` with the finding, isn't read.
   - **Ignored and untracked:** in the scratch repo, an untracked `new.sh` with the finding is reported; the same file listed in `.gitignore` isn't, and neither is one in `node_modules/`.
   - **The snapshot:** the scratch repo's commit tree exported as the hook does (`git write-tree`, `read-tree` into a temporary index, `checkout-index --all --prefix=<dir>/`; no `.git`), plus a root `node_modules` symlink to a folder with a bad `.sh`, gives the same findings as the repo itself, including the force-added `vendor/node_modules/m/n.sh` not being reported, and none from the symlink. An extensionless file named `tools/node_modules`, starting `#!/bin/sh`, with the finding, is reported in both.
   - **The snapshot is the commit:** in a separate scratch repo, a committed `s.sh` with the finding, marked `git update-index --skip-worktree` and deleted from the working tree, is in the export and reported (the repo itself skips it, as a file missing from the working tree). An `n.sh` added with `git add -N` holding `#!/bin/sh` and `echo ok` isn't in the export, and the run exits 0.
3. **A disable covers one command:** a scratch `scripts/y.sh` holding `#!/bin/sh`, `echo start`, `# shellcheck disable=SC2086 # reason`, `cp $1 /tmp`, and `cp $2 /tmp`, in that order, exits 1 with exactly one `[SC2086]` line, for line 5 (`cp $2`), and none for line 4.
4. **Local settings can't hide a finding, or break the version probe:** with `SHELLCHECK_OPTS=--not-an-option`, `--version-only` still exits 0. With `SHELLCHECK_OPTS=--exclude=SC2086` in the environment, and a `.shellcheckrc` with `disable=SC2086` both at the scratch tree's root and in its `scripts/`, the check 2 tree still exits 1 with `[SC2086]`. Probed 2026-11-29: without `--norc`, an rc file in either place hides the finding; with it, neither does.
5. **The version:** with a `shellcheck` stub first on `PATH` that prints `version: 0.9.0`, it exits 10 with the message, in both modes, and the stub is called only with `--version`. With no `shellcheck` on `PATH`, the same with "found none". The test gets a `PATH` without ShellCheck from a scratch bin folder of links to each command the script needs (`bash`, `git`, `find`, `env`, and the like), and nothing else.
6. **`.husky/_` is skipped:** a scratch `.husky/_/h` holding `#!/bin/sh` and `cp $1 /tmp`, which the `#!` rule would otherwise pick, doesn't fail it, in the snapshot and in a repo whose `.husky/_/.gitignore` is missing.
7. **The runner's setup:** in `scripts/test/agent-run.test.sh`, `scripts/agent-run.sh check` with the `shellcheck` stub printing `version: 0.9.0` reports `FAIL:` and the message, and exits 1; with the stub printing `version: 0.11.0`, its line says `ok: shellcheck 0.11.0`.
8. **The hook,** by hand on the branch, with the output in the PR (the hook isn't under test today), in a scratch clone with the hooks installed:
   - a finding staged in `.husky/pre-commit`: the commit fails and prints the finding;
   - a finding staged in a new `tools/x.sh`, outside `scripts/`: the commit fails and prints it;
   - a finding staged in a script, then fixed only in the working tree: the commit still fails, since the hook checks what's staged;
   - the reverse, a clean file staged and a finding only in the working tree: the commit succeeds;
   - only a doc staged: the hook prints its ShellCheck line, and the commit succeeds;
   - an intent-to-add `new.sh` (`git add -N`, empty in the index) and only a doc staged: the commit succeeds;
   - a clean change staged under `scripts/` only: ShellCheck passes, then `test:scripts` runs and prints `lint-shell.test.sh`'s passing cases (not skipped, since ShellCheck is installed), and the commit succeeds with the repo's index and branch unchanged by the test;
   - only `server/` staged, with a failing server test: the ShellCheck line is in the output, and the commit then fails on the server's check. The same for `app/` with a lint error. So the new step doesn't stop the others running;
   - the claim: with a `shellcheck` stub first on `PATH` printing `version: 0.9.0`, `scripts/ticket.sh claim <a ready ticket> me` against a scratch bare origin exits 2 with `lint-shell`'s version message, and the origin has no branch for the ticket.
9. `npm run check` passes locally, and every CI job on the PR is green.

## Readiness review

Refined 2026-11-26 by Claude Code (claude-opus-5-5), while the user was away. The user approved the split and answered Q1 to Q5 on 2026-11-27 (see the decisions).

- **Goal, restated:** catch shell mistakes in the repo's scripts and hooks with a free linter, before a commit and in CI, instead of by a reviewer; the scripts' behavior stays the same.
- **Is it needed:** not built: no `shellcheck` call in the repo, CI, or hooks (`grep -rn shellcheck`: only the two disable comments in `scripts/agent-run.sh`). No overlap with another row. Not dropped before (the backlog's history).
- **Split:** "Free static checks in CI and pre-commit" fails "Fits one PR" (item 4): four tools, each with its own install, version, findings on today's code, and places to run, whose checks could each ship alone. Proposed: one row per tool, none blocking another, ShellCheck first. Approved by the user, 2026-11-27.
- **Definition of Ready:** 1 pass. 2 pass. 3 pass (out-of-scope list). 4 pass: 22 findings today, 2 of them fixed by the hooks' shell directive (Q5, counted 2026-11-29). 5 pass after round 1. 6 pass (one task, with its check). 7 pass after round 1 (checks 1 to 9, the hook's by hand). 8 pass (rules 3 and 5). 9 pass. 10 pass: Q1 to Q5 answered on 2026-11-27.
- **Questions for the user** (recommended answers; "yes" accepts):
  - Q1, the split above → yes.
  - Q2, how ShellCheck is installed → apt on the dev machine (0.11.0 on Ubuntu 26.04), held at that version; the 0.11.0 release, checked by SHA-256, in CI; `lint-shell.sh` refuses another version.
  - Q3, which findings count → all severities, `style` included, since the code is small and the disables carry reasons.
  - Q4, today's findings → fixed, or disabled per line with the reason; never a file-wide or repo-wide disable.
  - Q5, install ShellCheck now (the user's task), so the refinement can count today's findings before the ticket is marked ready → yes: the count decides whether the fixes fit this PR.
- **Review round 1:** Codex (gpt-6.2-sol) and opencode (ollama-cloud/glm-5.3).
  - Restatements: both match.
  - Codex 1 and opencode 1 (blocking): Q1 to Q4 are open. Done: answered: they wait for the user.
  - Codex 2 (blocking): the baseline ran `npm run lint:shell` before it existed, and the user's install came "before the PR merges". Done: fixed, the install comes before the build, the builder writes the script first, and Q5.
  - Codex 3 (blocking): the runner can't push a workflow change. Evidence: `docs/features/0007-agent-runner.md:151`. Done: fixed, "Who builds it".
  - Codex 4 and opencode 6 (blocking, minor): the runner's setup only checked that a `shellcheck` exists, and couldn't print the install message. Evidence: `scripts/agent-run.sh:239-240`. Done: fixed, `--version-only` (check 7).
  - Codex 5 (blocking): the runner's tests would fail on a machine without ShellCheck. Done: fixed, a `shellcheck` stub beside the others.
  - Codex 6 and opencode 4 (blocking, minor): the scratch `scripts/x.sh` had no `#!`, so `SC2148` would stop check 3 passing. Done: fixed, the fixtures' exact lines.
  - Codex 7 (blocking): `SHELLCHECK_OPTS` and `.shellcheckrc` could hide a finding locally. Done: fixed, `--norc` and the variable unset (check 4).
  - Codex 8 and opencode 2 (blocking): the hook's `.husky/` case and its staged-versus-working-tree behavior weren't checked, and its message wasn't given. Done: fixed, the message, what it runs, and check 8's four cases.
  - Codex 9 (blocking): "every shell file" didn't match the file rules, and untracked files were unstated. Done: fixed, the scope stated as the rules, with why each holds today.
  - Codex 10 and opencode 7 (minor): only one spec doc got a Changes line, and their sections weren't named. Done: fixed.
  - opencode 3 (minor, needs a run): apt could move past 0.11.0. Done: fixed, `apt-mark hold`, and how the pin moves. The release URL's existence is for the builder's first CI run (no outside calls in a probe).
  - opencode 5 (minor): no existing missing-tool test to copy. Done: fixed, check 5 says how.
  - opencode 8 (minor): `AGENTS.md`'s "Verify" comment. Done: fixed, in the map.
  - opencode 9 (minor): line 96's disable comment was misquoted. Done: fixed.
  - opencode 10 (minor): exit 2 meant two things. Done: fixed, the version check exits 10.
  - Dropped: 0.
- **Review round 2:** Codex (gpt-6.2-sol) and opencode (ollama-cloud/glm-5.3), blocking findings only.
  - Restatements: both match.
  - Codex 1 (blocking): the runner would claim this ticket first and couldn't push it. Evidence: `scripts/agent-run.sh:641`. Done: fixed, a task for the user, and why it's only a risk while the runner is run by hand.
  - Codex 2 (blocking): setup reads the pin of the checkout the runner runs from, and the build `origin/main`'s. Evidence: `scripts/agent-run.sh:618`. Done: fixed with a build-time check, then answered instead in round 3 (below).
  - Codex 3 (blocking, needs a run): `--external-sources` could read a sourced file outside the hook's snapshot. Done: fixed by dropping the option; the scripts source nothing ShellCheck could follow (`grep`: one dynamic `.`, `scripts/test/agent-run.test.sh:218`).
  - Codex 4 (blocking, needs a run): the version probe kept `SHELLCHECK_OPTS`. Done: fixed, unset there too (check 4).
  - opencode 1 (blocking): `docs/features/0008-ticket-system.md` and 0007's stub list go stale. Evidence: `0008-ticket-system.md:185`, `0007-agent-runner.md:212`. Done: fixed, both in the rule-3 list.
  - Dropped: 0.
- **Review round 3:** Codex (gpt-6.2-sol) and opencode (ollama-cloud/glm-5.3), blocking findings only.
  - Restatements: both match.
  - Codex 1, 2, 4 and opencode 1 (blocking): round 2's build-time version check had gaps of its own: `main` can move between the check and the claim's fetch (`scripts/ticket.sh:287`), it ran before the clone's cleanup (`scripts/agent-run.sh:618`), and the runner's test seed has no `scripts/lint-shell.sh` (`scripts/test/agent-run.test.sh:94-99`). Done: the build-time check is dropped, and round 2's Codex 2 is answered instead: a mismatch right after a pin change makes the checks fail with `lint-shell`'s version message, and the stop for help carries it.
  - Codex 3 (blocking): `scripts/ticket.sh list` doesn't say who holds a claim (`scripts/ticket.sh:198`). Done: fixed, the user's task checks the claim commit's `Claimed-By:` trailer (`scripts/ticket.sh:336`).
  - Dropped: 0.
- **Review round 4:** Codex (gpt-6.2-sol) and opencode (ollama-cloud/glm-5.3), blocking findings only.
  - opencode: no findings, with a list of everything it checked.
  - Codex 1 (blocking, needs a run): the working tree's hook runs, not the staged one. Done: answered, a known gap; CI checks the committed hooks.
  - Codex 2 (blocking): a later try's uncommitted-changes failure can replace the version message in the draft. Evidence: `scripts/agent-run.sh:380`, `:678`. Done: answered, a known gap: the run's log keeps every try.
  - Codex 3 (blocking, needs a run): check 3's disable sat right after `#!`, where ShellCheck applies it to the whole file. Done: fixed, the placement rule, and a fixture with two findings, one disabled.
  - Dropped: 0.
- **Review round 5:** Codex (gpt-6.2-sol) and opencode (ollama-cloud/glm-5.3), blocking findings only. Five rounds in a row had blocking findings, so the user is asked how to go on.
  - opencode: no findings, with a list of what it checked.
  - Codex 1 (blocking): round 4's known gap said the run's log keeps every try, but each try's output replaces the last. Evidence: `scripts/agent-run.sh:380,388,654`. Done: fixed, the known gap now says so.
  - Codex 2 (blocking): part 3's install list (`docs/backlog/agent-timer.md:41`) doesn't copy `lint-shell.sh`, which the installed runner's setup check needs. Done: fixed, in the implementation map.
  - Codex 3 (blocking): check 8's `server/`-only case would pass with the old checks gone. Done: fixed, a failing server test and app lint must still fail the commit.
  - Dropped: 0.
- **Approved by the user:** 2026-11-29
- **Changed after approval, in the ready PR, at the user's request** (2026-11-29): the user asked what happens to shell scripts added outside `scripts/` and `.husky/` later. Now every shell script in the repo is checked, found by name or by its `#!` line, with `scripts/test/fixtures/` skipped ("The files checked"); `lint-shell.sh` is bash, for file names; the hook runs it on every commit; checks 2, 5, 6, and 8 gain the cases. Also corrected: actionlint's image does include ShellCheck (a known gap said it didn't). The user approved it again after round 8 (below).
- **Review round 6:** Codex (gpt-6.2-sol) and opencode (ollama-cloud/glm-5.3), blocking findings only, on the change after approval.
  - Restatements: both match.
  - opencode: no findings, with a list of what it checked.
  - Codex 1 (blocking): the hook now runs on the runner's claim commit, so a pin mismatch stops the claim, not the build's 3 tries. Evidence: `scripts/agent-run.sh:139`, `:641`; `scripts/ticket.sh:335`. Done: fixed, "The runner" says so, the known gap about the tries' output is gone, and check 8 has the claim case.
  - Codex 2 (blocking): a `.sh` with a `zsh` `#!` line matched two rules, and a sourced file named `.sh` had no dialect. Done: fixed, a `#!` line wins, a file without one needs a `shell=` directive, and check 2's cases.
  - Codex 3 (blocking): a force-added file under `node_modules/` was a candidate in a checkout but pruned in the snapshot. Done: fixed, skipped in both, with a check.
  - Codex 4 (blocking, needs a run): a name starting `-` is read as an option. Probed: exit 3, "unrecognized option". Done: fixed, `--` before the files, with a check.
  - Codex 5 (blocking, needs a run): `git checkout-index --all` leaves out skip-worktree files. Probed: `missing from snapshot`, and present with `--ignore-skip-worktree-bits`. Done: fixed, the hook exports with that flag, with a check.
  - Codex 6 (blocking): check 6's `.husky/_/h` matched no rule, so it couldn't fail. Done: fixed, it gets a `#!/bin/sh` line.
  - Dropped: 0.
- **Review round 7:** Codex (gpt-6.2-sol) and opencode (ollama-cloud/glm-5.3), blocking findings only.
  - Restatements: both match.
  - opencode: no findings; round 6's fixes hold, with a list of what it checked.
  - Codex 1 (blocking, needs a run): a file named `-` is read as standard input even after `--`. Probed: `-- -` reports `SC2148` for standard input, `-- ./-` the file's `SC2086`. Done: fixed, every name is passed as `./<path>`, with a check.
  - Codex 2 (blocking): the snapshot's `find` pruned any entry named `node_modules`, a file too, and check 2 put a folder and a link at one path. Done: fixed, only folders and links are pruned, and the check's paths are separate.
  - Codex 3 (blocking): symlinks were followed in a checkout but not in the snapshot. Done: fixed, skipped in both, with a check.
  - Codex 4 (blocking): the new test runs under the hook, and didn't clear git's hook variables as the other suites do (`scripts/test/ticket.test.sh:18`). Done: fixed, check 2 says so, and check 8 has a clean `scripts/`-only commit.
  - Codex 5 (blocking): a failed or partial listing had no result. Done: fixed, exit 11 without running ShellCheck, with a check.
  - Dropped: 0.
- **Review round 8:** Codex (gpt-6.2-sol) and opencode (ollama-cloud/glm-5.3), blocking findings only.
  - Restatements: both match.
  - Codex 1 (blocking): a tracked file's folder replaced by a link was still read, through the link. Done: fixed, the `realpath` rule, with a check.
  - Codex 2 (blocking, needs a run): the snapshot wrote an empty file for an intent-to-add entry, which fails `SC2148`. Probed: `ls-tree` lists only `README.md`, and ShellCheck reports `./unstaged.sh` `[SC2148]`. Done: fixed, the snapshot is made from `git write-tree`'s tree through a temporary index, which also replaces round 6's `--ignore-skip-worktree-bits` (probed: skip-worktree file present, intent-to-add file absent, and a `git commit -- <path>` sees exactly the commit), with checks.
  - Codex 3 (blocking): a hook with a non-shell `#!` line was skipped, though husky runs it with `sh -e` (`.husky/_/h`). Done: fixed, the place wins for hooks, and ShellCheck fails such a hook with `SC1008` (probed), with a check.
  - Codex 4 (blocking): `env`'s options, their arguments, and assignments weren't defined, so `#!/usr/bin/env -S -- bash` was missed. Done: fixed, the rule, with checks; `busybox sh` added, which ShellCheck supports.
  - Codex 5 (blocking): the listing-failure check said ShellCheck isn't called, but the version probe calls it first. Done: fixed, a recording stub whose only call is `--version`.
  - opencode 1 (blocking): check 2's snapshot case said "the same findings as the repo itself" and also that `s.sh`, skipped in the repo, is reported in the export. Done: fixed, `s.sh` is its own case.
  - opencode 2 (blocking, needs a run): whether `--norc` ignores a `.shellcheckrc` beside the script, not only at the root and in the home folder. Probed: with `--norc`, rc files at the root and in `scripts/` are both ignored; without it, either hides the finding. Done: answered, the doc holds; check 4 now puts the rc in both places, so it fails if `--norc` is dropped.
  - Dropped: 0.
- **Approved again by the user:** 2026-11-29, after round 8, with the change.

## Decisions made for this ticket

- **The split** (Q1, 2026-11-27): one row per tool, ShellCheck first; zizmor, gitleaks, and lychee are rows of their own, none blocking another.
- **apt, held at 0.11.0** (Q2, 2026-11-27): `sudo apt install shellcheck && sudo apt-mark hold shellcheck` on the dev machine; CI downloads the same release and checks its SHA-256; `lint-shell.sh` refuses any other version.
- **Every severity counts** (Q3, 2026-11-27), `style` included.
- **Today's findings are fixed, or disabled on their line with the reason** (Q4, 2026-11-27); never a file-wide or repo-wide disable.
- **ShellCheck is installed before the ticket is marked ready** (Q5, 2026-11-27), so today's findings can be counted first. The user installed it on 2026-11-29; the count is under "Today's findings".
- **Every shell script in the repo is checked, wherever it is** (2026-11-29, the user's question, with option B): by its name (`.sh`, `.bash`), by its place (`.husky/`), or by a shell `#!` line, except the test fixtures under `scripts/test/fixtures/`.

## Delivery and review

Built 2026-11-29 on the branch `0011-shellcheck`, by Claude Code (claude-opus-5-5), in a session with the user.

**The acceptance checks:**
1. **Today's code is clean:** `npm run lint:shell` exits 0 on the branch, with the apt 0.11.0 and with the release's binary. CI, on PR #28 (5dc7620 and bb536c0): the `scripts` job's log shows `shellcheck.tar.xz: OK` from `sha256sum -c`, then `npm run lint:shell` with no findings, then `lint-shell.test.sh`'s `ok 2` to `ok 6`, none skipped.
2. to 6. **In `scripts/test/lint-shell.test.sh`:** `ok 2` to `ok 6`, locally, in the pre-commit hook, and inside the runner's real `bwrap` sandbox (the runner's test runs the whole `test:scripts` there). To check that the test catches real breakage, eleven changes were made, one at a time, to a copy of `lint-shell.sh`: dropping `--norc`, keeping `SHELLCHECK_OPTS`, dropping the `realpath` rule, the `node_modules` skip, the `.husky/_` skip, the `./` before a hook's name, the `env` parsing, the hooks' place rule, the listing-failure exit, and the `#!` rule. Ten failed the test. The one that didn't, dropping the `--` before the names, is harmless: every name already starts with `./`.
7. **The runner's setup:** in `scripts/test/agent-run.test.sh`'s check 5 (as the runner's spec has it): `ok 5`, with the `shellcheck` stub printing `0.11.0` (`ok: shellcheck 0.11.0`) and `0.9.0` (`FAIL:` and the message, exit 1).
8. **The hook,** by hand on the branch, in a scratch clone with the hooks installed:
   - a finding staged in `.husky/pre-commit`: refused, `./.husky/pre-commit:71:4: note: Double quote to prevent globbing and word splitting. [SC2086]`;
   - a finding staged in a new `tools/x.sh`: refused, `./tools/x.sh:2:4: … [SC2086]`;
   - a finding staged in `scripts/agent-token.sh`, then fixed only in the working tree: refused, `./scripts/agent-token.sh:97:4: … [SC2086]`;
   - a clean `tools/y.sh` staged, with a finding only in the working tree: committed;
   - only a doc staged: `pre-commit: running ShellCheck on the staged content`, then committed;
   - an intent-to-add empty `new.sh` (`git ls-files --stage`: `e69de29…`, the empty blob) and a doc staged: committed;
   - a clean change staged in `scripts/agent-token.sh` only: ShellCheck, then `test:scripts`, which printed `lint-shell.test.sh`'s `ok 2` to `ok 6` (no `skip`), then committed; the branch was the same, the index matched the new `HEAD`, and its parent was the base;
   - only a failing server test staged: the ShellCheck line, then refused by the server's tests (`✖ fails on purpose`); only an app file with a lint error staged (a hook called conditionally): the ShellCheck line, then refused by `expo lint` (`react-hooks/rules-of-hooks`);
   - the claim: with a `shellcheck` stub printing `version: 0.9.0` first on `PATH`, `scripts/ticket.sh claim 0010-agent-pr-reviews me` against a scratch bare origin printed `lint-shell`'s version message and `ticket: the claim commit failed (see above), so nothing was pushed.`, and exited 2; the origin had only `main`.
9. `npm run check` passes locally (ShellCheck, the server, the app, and the three script suites). CI: all 4 checks (`server`, `app`, `scripts`, `pr-title`) passed on 5dc7620, bb536c0, and 4e4407b.

The first try of the scripts-only hook case failed, for a reason in the scratch setup, not the change. Its root `node_modules` was a link into `/tmp`, and the runner's in-sandbox test binds only the link's final target, so the sandbox couldn't follow the link's first hop. With a real `node_modules` folder, as a checkout has, it passed.

**Changed from the version marked ready,** small gaps decided in the build:
- An unknown option exits 12, with a usage line.
- `env`'s `-a ARG0` (GNU `env` 9's `--argv0`) and the long forms `--unset`, `--chdir`, and `--argv0` take an argument too.
- The names are sorted and de-duplicated (`sort -zu`), so both modes report in the same order, and a path in a merge conflict, which git lists once per stage, is checked once. A failed sort is a failed listing.
- The hook puts the snapshot and its index in one temporary folder (`$tmp/snapshot`, `$tmp/index`), removed on exit, so the index file isn't a candidate.
- Check 7 is a case in `agent-run.test.sh`'s check 5, beside the other `agent-run.sh check` cases, and the runner's spec lists it there.
- The spec of the check (the files, the run, the exit codes, the hook's snapshot, the known gaps) went into a new "ShellCheck" section of `docs/devops.md`, as the place that says what the system does now. `README.md` gained ShellCheck in its requirements and in the hook's table, and `AGENTS.md`'s "Verify" comment lists it.
- The release's SHA-256, computed from the download on 2026-11-29 (the release page lists no checksums): `8c3be12b05d5c177a04c29e3c78ce89ac86f1595681cab149b65b97c4e227198`. The binary inside reports `version: 0.11.0`, and gives the same results on the repo and in the tests as the apt build.

**Review:** Qodo, on PR #28 (5dc7620), found 2 bugs, both fixed:
- **A path that fails lets the lint pass** (medium): a `realpath` that failed skipped the file (`|| continue`), and a first line that couldn't be read was ignored, so with a broken `realpath` every file was skipped and the run exited 0. Fixed: on a regular file, a failed `realpath` is a failed listing (exit 11), and so is a file that can't be opened (a group whose redirect fails never runs, which tells it apart from `read`'s status 1 at a file's end). Tests: a `realpath` stub that fails gives exit 11 and calls ShellCheck only for `--version`; a file with mode `000` gives exit 11 (skipped when run as root).
- **Quoted `env -S` lines escape the check:** `#!/usr/bin/env -S FOO='a b' bash` was split into `FOO='a`, `b'`, and `bash`, so `b'` was taken as the program. Fixed: the `#!` line is split with `env -S`'s quotes and backslashes, without evaluating it. Tests: `#!/usr/bin/env -S FOO='a b' bash` and `#!/usr/bin/env -S "X=1 2" X\ Y=3 sh` are reported (the second changed in the agents' review, below, to a form `env` runs). Against the script before the fix, both new cases and the `realpath` case fail. Qodo's re-review of bb536c0 marked both resolved, with no new findings.

**The agents' review** (at the user's request, on 4154f02): Codex (gpt-6.2-sol) and opencode with each of its three models, glm-5.3, kimi-k3.1-pro, and deepseek-v4-pro, each read-only in its own throwaway clone with no remote (`git status` there listed only the review's own files afterwards, and the checkout and `origin`'s branches were unchanged). Each finding was checked against the code, with a probe where it said "needs a run":
- **Hooks were checked in their own dialect** (Codex 4, blocking): a `#!/bin/bash` hook with an array passed ShellCheck, but husky runs it with `sh`, where it fails (probed: `shellcheck=0`, `sh -e` exits 2 on `(`). Fixed: the hooks get a second ShellCheck call with `--shell=sh`, which overrides a `#!` line and a `shell=` directive (probed). Tests: a `#!/bin/bash` hook and a `# shellcheck shell=bash` hook with an array report `SC3030`; the `#!/usr/bin/env node` hook now reports its `SC2086` instead of `SC1008`.
- **A file under a folder that can't be searched was skipped** (Codex 6, kimi 1, blocking): `-f` is false there, as for a deleted file, so the run exited 0 (probed: `lint=0`). Fixed: for a candidate that isn't there, each folder on its path that exists must be searchable, or the listing fails (exit 11). Tests: a tracked file in a mode-`000` folder exits 11; a tracked file deleted in the working tree still exits 0.
- **`env` options with an attached argument** (Codex 3, deepseek 1): `#!/usr/bin/env -S -uLC sh` took `sh` as `-u`'s argument (`env` runs it: probed). Fixed: short options are read left to right, and `-u`, `-C`, `-a` take the rest of their word if there is any; `-Sbash` is read too. Tests: `-S -uLC sh` and `-Sbash`.
- **`\_` in `env -S`** (Codex 2): `env -S` splits on `\_` (probed: `env -S 'sh\_-c\_"echo env-S-ran"'` runs), and the splitter kept it as `_`. Fixed, with a test (`-S bash\_-e`). Codex also pointed out two test lines `env` can't run: `#!/usr/bin/env -u X LC_ALL=C bash` without `-S` (Linux passes the rest as one argument: probed, `env: cannot unset '=C sh'`) and `X\ Y=3` in `-S` (probed: `invalid sequence '\ '`). Both changed to forms that run; selecting a line that can't run would only check a file too many.
- **A checkout folder whose name ends in a new line** (Codex 7): `$(pwd -P)` dropped it, so every candidate was skipped (probed: `lint=0`). Fixed: the root is read with a trailing `x`, as the candidates are. Test added.
- **More than one argument** (Codex 8, kimi 2): `--version-only --bogus` exited 0 (probed). Fixed: more than one argument exits 12. Tests: `--bogus`, `--version-only --bogus`, and `-- --version-only`.
- **The test's ShellCheck probe went through the script** (Codex 5): a `--version-only` that wrongly exited 1 would have skipped the real cases, and the suite passed. Fixed: the test finds ShellCheck 0.11.0 with `shellcheck --version` itself, and check 5 asserts `--version-only` exits 0 with it (probed: breaking it now fails checks 4 and 5). Also glm 3: without ShellCheck, check 2 printed both `skip 2` and `ok 2`; now it prints one line, saying what was skipped.
- **`mktemp` failing exited 11 with no message** (glm 1, minor): fixed, through the same message as the other listing failures.
- **Undocumented details** (glm 2, minor): the first line's trailing carriage return is dropped, and the sort is `LC_ALL=C`. Both now in `docs/devops.md`.
- **Dead code** (glm 4, minor): `[ "$w" = - ]` in a branch that can't match `-`; gone with the new option parsing.
- **Checkout filters change the snapshot** (Codex 1, blocking): `git checkout-index` applies `smudge` filters and line-ending conversion from `.gitattributes` and `.git/info/attributes`, so a local filter could hide a finding (probed: the commit has `cp $1 /tmp`, the snapshot `echo ok`; `git archive` does the same). It was true of the hook's snapshot before this ticket too, for the server's and the app's checks. Answered, as a known gap in `docs/devops.md`: the repo has no `.gitattributes`, a filter is the user's own configuration, and CI checks the committed bytes. The user's decision (2026-11-29): a low-priority row at the bottom of the backlog, "Make the pre-commit snapshot ignore checkout filters", which would export the blobs without filters (`git ls-tree` and `git cat-file`) for every part's snapshot.

Against the script before these fixes, the new cases fail: `forms/s7` to `s9`, the two bash hooks, the folder name with a new line, the folder that can't be searched, and `--version-only --bogus`.

Qodo's review of 4e4407b found nothing new.

**Rules, skills, and reviewers' context:** one change, made in this PR at the user's request (2026-11-29): `AGENTS.md`'s "Verify" now says the hook runs ShellCheck on every commit, and not to start a shell comment with the word `shellcheck` unless it's a directive. The reason: a comment that starts with `# shellcheck` is read as a directive, so `# shellcheck: answers …` in a test stopped ShellCheck with `SC1073`.
