# Start the runner on a timer

Status: **designed**. When the user marks it `ready`, it gets a number and this doc is renamed `NNNN-agent-timer.md`. In the PR that builds it, it moves to `docs/tickets/` (ticket 0006's layout), and that PR edits the runner's spec doc, `docs/features/0007-agent-runner.md`, in place.

This is part 4 of 4, split on 2026-11-19 from "An agent that builds ready tickets on a timer" (part 2 was redesigned and split in two on 2026-11-30):
1. [A runner that builds a ready ticket into a PR](../features/0007-agent-runner.md): built.
2. [The runner reviews its PRs with our agents](../tickets/0013-agent-review-rounds.md): built, the review step in [0007-agent-runner.md](../features/0007-agent-runner.md).
3. [The runner asks Qodo to review its PRs](../tickets/0014-agent-asks-qodo.md): built, the Qodo step in [0007-agent-runner.md](../features/0007-agent-runner.md).
4. **This one:** the timer.

Terms, the runner, and its checks are in the runner's spec, [0007-agent-runner.md](../features/0007-agent-runner.md). This doc only adds to them.

## Summary

Today the user runs `scripts/agent-run.sh` by hand, about every 15 minutes while a PR is in review: each run does one step (builds the next ready ticket into a PR, or takes its open PR one step through review rounds, CI, and Qodo) and exits. This part adds a systemd **user timer** that runs it every 15 minutes on the user's machine, set up with one command, so a `ready` ticket is built, reviewed, and brought to `Ready for review by the user.` without the user starting each step. It's the last part of the runner, and what ticket 0004's real run waits for.

It's for the user, who wants tickets built unattended, and who sets up a new machine with one command.

What doesn't change:
- What a run does (the runner's spec). In particular, the runner works on **one ticket at a time**: while any PR of its own is open (in review, waiting with `needs-help`, a draft, or `Ready for review by the user.` and not merged yet), a run only takes that PR a step further, or exits, and claims nothing. Only when its last PR is merged or closed does a run claim the next free `ready` ticket (`scripts/ticket.sh claim next`, the backlog's order, skipping tickets claimed by others or waiting on a blocker). So a PR that waits on the user holds up the queue until the user acts on it.
- The user still marks tickets `ready`, and merges.

### Out of scope

- Starting on a label or a push instead of a timer. A timer is enough for one ticket at a time.
- Running in GitHub Actions or the cloud (see "Decisions made for this ticket").
- More than one runner per machine, or more than one ticket at a time.
- Marking which `ready` tickets the timer may take (the user's decision, 2026-12-03): it takes the next free one, whatever it's about (see "User-facing behavior").
- Installing runner code that isn't merged: `install` takes `origin/main`'s (see "The runner's copy"). A flag to install a branch could be a later item.
- A command to pause the timer: `systemctl --user stop`/`start` does it (see "User-facing behavior").

## Concepts

- **Timer:** a systemd **user** timer. systemd is Linux's service manager: a *service* unit says what to run, and a *timer* unit says when to start that service. A user timer runs under the user's own account, with no root. With "linger" on (`loginctl enable-linger`), the user's systemd runs while the user is logged out too, and after a reboot.
- **The runner's copy:** the code the timer runs. `install` takes it from `origin/main`'s commit, with git, into a folder of its own, not from the user's working tree and not from the runner's clone.

## User-facing behavior

1. **Install and start the timer,** once per machine, and again after each merge that changes the runner: `scripts/agent-timer.sh install`, from the user's checkout, on any branch. It fetches `origin`, makes the copy from `origin/main`, writes the units (from `origin/main`'s templates too), and starts the timer. The first run starts at once, or 5 minutes after boot if the machine started less than 5 minutes ago (`OnBootSec`).
2. **`scripts/agent-timer.sh status`** shows the timer (its next and last run), the last run's result, whether a run is going now (the timer's or one by hand), the commit the copy was made from, whether `main` has newer commits that change the runner (then: run `install` again), whether the copy and the units still match it, and the last run's log.
3. **`scripts/agent-timer.sh check`** checks everything `install` needs, without writing the units or the copy, or starting anything.
4. **`scripts/agent-timer.sh uninstall`** stops the timer and removes the units and the copy. It leaves the runner's clone, its logs, and its run folders.
5. **Mark a ticket `ready`** as usual. If no PR of the runner's is open, a run claims it within about 15 minutes, and from then on takes it through review, as the runner's spec describes. If one is open, it waits for that PR to be merged or closed.
6. **To build a ticket in a session instead,** claim it first by name (`scripts/ticket.sh claim NNNN-<slug> <agent-name>`, as `next-ticket` does), before the timer's next run takes it. Or pause the timer.
7. **To pause the timer:** `systemctl --user stop jd-cookie-agent.timer`; to go on, `systemctl --user start jd-cookie-agent.timer`. A reboot starts it again, since it stays enabled. A run that's going when it's stopped finishes. To pause it on one PR only, turn that PR into a draft (the runner's spec).
8. **Running the runner by hand** still works with the timer installed: the lock lets only one run work at a time. A run by hand runs the checkout's code, not the copy.

## Processing

### The runner's copy and the units

`install`, in this order:
0. **Take the timer's own lock,** `flock -n` on `${XDG_RUNTIME_DIR}/jd-cookie-agent-timer.lock`, held until `install` exits. If another `install` or `uninstall` holds it, stop: "Another install or uninstall is going." `uninstall` takes it too, first, so the two never interleave: without it, an `uninstall` could take the runner's lock in the moment after `install` releases it (step 8), remove everything, and then `install`'s `enable` would enable a timer with no units behind it.
1. **Take the runner's lock,** `flock -n` on `${XDG_RUNTIME_DIR}/jd-cookie-agent.lock` (the runner's own; `agent-run.sh check` doesn't take it), on its own file descriptor. If a run holds it (the timer's or one by hand), stop: "A run is going: run install again when it ends (scripts/agent-timer.sh status shows it)." From here until step 8, a run the timer starts finds the lock held and exits 0 at once, and no run sees its files change under it.
2. **Fetch:** `git fetch origin main` in the checkout `agent-timer.sh` is in (`git -C "$self_dir/.."`, the folder above `scripts/`). If it fails, stop: "couldn't fetch origin". `<commit>` is then `git rev-parse origin/main`.
3. **Extract** `scripts/` and `.agents/` whole from that commit, with `git archive <commit> scripts .agents | tar -x -p -C <staging>`, into `<staging>` = `${XDG_DATA_HOME:-$HOME/.local/share}/jd-cookie-agent/bin.new/` (removed first, if an earlier `install` left it; only the locks' holder touches it). Git reads the commit's objects, so the checkout's branch and its local changes don't matter. `-p` takes each file's mode from the archive, not the shell's `umask` (probed 2026-12-03: without it, a `umask` of 077 extracted `agent-run.sh` as 700, and 022 as 755; with it, both 775, as git writes it with its `tar.umask`, 0002 by default), so `status`'s extraction gets the same modes whatever the `umask`. Whole folders, not a list of files: the runner reads `scripts/agent-run/` (the prompts and `settings.json`), `agent-token.sh`, `lint-shell.sh`, `agent-review.sh`, `agent-review/opencode.md`, and `../.agents/skills/refine-ticket/reviewers.md` from beside itself (`self_dir`), and a later change that reads one more file needs no change here. Then write `<commit>` to `<staging>/commit.txt`.
4. **Check:** run the staged copy's `bash <staging>/scripts/agent-run.sh check`, so the check sees the files beside the copy, as the timer will, and the other checks in "Checks" below. If one fails, remove `<staging>` and stop with its output.
5. **Render the units** into `<staging>/units/`, from the staged copy's templates, `<staging>/scripts/agent-timer/jd-cookie-agent.service` and `jd-cookie-agent.timer` (below). So the units come from `origin/main` too, like the code: an `agent-timer.sh` in an old checkout only fills in the placeholders.
6. **Swap:** `rm -rf bin.old`, then `mv bin bin.old` if `bin` exists, `mv bin.new bin`, and `rm -rf bin.old`. `bin` is `${XDG_DATA_HOME:-$HOME/.local/share}/jd-cookie-agent/bin/`, beside the runner's clone (`repo/`). The copy has the repo's layout, so the service runs `<bin>/scripts/agent-run.sh`.
7. **Write the units:** copy `bin/units/*` into the units folder (below), and `systemctl --user daemon-reload`.
8. **Release the lock,** then `systemctl --user enable --now jd-cookie-agent.timer`. The lock goes first: on a first install, the timer starts its service at once (see "The units"), and that run must find the lock free.

If step 7 or 8 fails, the copy is already new: `install` exits 1 with "The copy is updated, but the units may not be: fix the cause, then run install again". `status` shows what's left: the unit files differ (a failed write), or systemd hasn't loaded them or the timer isn't enabled and active (a failed `daemon-reload` or `enable`). Running `install` again repeats every step, so it's how to recover from any failure. On a timer that's already enabled, `enable --now` changes nothing else.

The timer then runs the commit the user merged, whatever the checkout is on later, and nothing from the runner's clone, which the agent edits.

### The units

**Where:** the folder systemd's user manager reads, `<config>/systemd/user/`, where `<config>` is the manager's `XDG_CONFIG_HOME` (`systemctl --user show-environment`), or `$HOME/.config` if it has none. Not the shell's `XDG_CONFIG_HOME`: the manager is already running, and doesn't see a variable set only in the shell (probed 2026-12-03: with `XDG_CONFIG_HOME` set to another folder in the shell, `systemctl --user show -p UnitPath` still lists only `~/.config/systemd/user`). `check` checks that the folder is in `systemctl --user show -p UnitPath --value`.

**The templates** are in `scripts/agent-timer/`, with placeholders that `agent-timer.sh` fills in (`{{BIN}}`, `{{PATH}}`, `{{XDG_CONFIG_HOME}}`, `{{XDG_DATA_HOME}}`, `{{XDG_STATE_HOME}}`):
- **`jd-cookie-agent.service`:** `Type=oneshot`, `ExecStart={{BIN}}/scripts/agent-run.sh`.
  - `TimeoutStartSec=5h`, a cap on the whole run. systemd has no start timeout for `Type=oneshot` unless one is set. The longest run is a review round: the review run, run twice when the first exits 1 (up to 16 minutes each, 15 and the kill time), `npm ci` in three parts, then three agent tries of up to 46 minutes (45 and the kill time), each followed by `npm run check` (up to 21 minutes) and the title check (up to 2): about 4 hours and 10 minutes. A build is shorter (three tries, no review run). 5 hours leaves about 50 minutes for `npm ci`, the merge, the token calls, and the PR reads. At the cap, systemd stops the run, SIGTERM then SIGKILL to every process it started, and the next run finds its work as after a crash (the runner's spec handles both: a claim with no PR, and a round that died).
  - `Environment=` lines, resolved when `install` runs, so the service sees the same folders and tools `install` checked: `XDG_CONFIG_HOME`, `XDG_DATA_HOME`, and `XDG_STATE_HOME` (each the shell's value, or its default under `$HOME`; the runner finds `app.pem` and its folders by them), and `PATH`, the shell's `PATH` when `install` ran, so `node`, `npm`, `claude`, `codex`, `opencode`, `gh`, `jq`, and `bwrap` are found. Each is written as `Environment="NAME=value"`, with `%` written `%%`, and `\` and `"` escaped with `\` (systemd's rules for that line). Probed 2026-11-19: `claude -p` under `systemd-run --user`, with only `PATH` set, answered with the user's Claude login and exited 0. A user service's environment has `HOME`, `USER`, `XDG_RUNTIME_DIR`, and a default `PATH`, but not `XDG_CONFIG_HOME`, `XDG_DATA_HOME`, or `XDG_STATE_HOME`, hence those lines. On this machine, `node`, `npm`, `codex`, and `opencode` are under nvm (`~/.nvm/versions/node/v24.22.1/bin`), `claude` in `~/.local/bin`, and `gh`, `jq`, and `bwrap` in `/usr/bin` (2026-12-03).
  - **`{{BIN}}` is a plain, absolute path:** `ExecStart=` also splits on spaces, and expands `%` and `$`, by other rules than `Environment=`, and needs an absolute path (probed 2026-12-03: `systemd-analyze verify` on `ExecStart=relative/…` says "Neither a valid executable name nor an absolute path" and exits 1). So `install` (and `check`) stop if `<bin>` has a character other than letters, digits, `/`, `.`, `_`, and `-`: "the data folder's path has characters the unit can't hold: <path>". `$HOME/.local/share/...` has none. They also stop if `XDG_CONFIG_HOME`, `XDG_DATA_HOME`, or `XDG_STATE_HOME` is set but not absolute (doesn't start with `/`): "<name> must be an absolute path". The XDG spec says to ignore a relative one, but the runner uses it as it is, so the timer would run with other folders than a run by hand.
- **`jd-cookie-agent.timer`:** `OnBootSec=5min` and `OnUnitInactiveSec=15min`, with `[Install] WantedBy=timers.target`. A run starts 15 minutes after the last one ended, and 5 minutes after a boot. Probed 2026-12-03 (systemd 259), with transient timers: one started when `OnBootSec` had long passed ran its service at once, then again `OnUnitInactiveSec` later; and one whose service failed (`/bin/false`) kept starting it, so a failed run doesn't stop the timer.

systemd doesn't start a service that's still running, and the runner's lock covers a run started by hand while the timer's is going.

### Keeping the run folders and logs

Every run makes a folder, `${XDG_STATE_HOME:-$HOME/.local/state}/jd-cookie-agent/runs/<UTC time>/` (a run on an open PR saves its reads of the PR there, in `gh/`), and a log in `logs/`. By hand that's a few a day; on a timer, about 96. Today nothing removes a run folder, and the runner keeps the newest 200 logs, about two days of timer runs. So this part changes the runner: at the start of each run, after taking the lock, it removes the logs and run folders older than `KEEP_DAYS` (30, a constant at the top of `agent-run.sh`, replacing `KEEP_LOGS`), by the UTC time in their names, except a run folder with saved work: one that has a `base.txt` anywhere in it (`find <folder> -name base.txt`). A stop saves its work in the run folder itself, and an abandoned round's push in `abandoned-<round id>/` inside it (the runner's spec, "Stopping for help" and the review step's step 1), and both are named on the PR for restoring the work, so they stay until the user removes them. A run that exits on the lock removes nothing.

### Checks

`scripts/agent-timer.sh check`, which `install` runs too (its steps 2 to 4), and which writes nothing but the fetch's update of `origin/main` in the checkout, and a temporary folder:
- the copy: steps 2 to 4 of `install`, with a `mktemp -d` folder as `<staging>`, without the lock: its `agent-run.sh check` checks the tools, the sandbox, `app.pem`'s mode, `APP_CLIENT_ID`, a token, and the review files beside it. Then it removes the folder;
- that `XDG_RUNTIME_DIR` is set, and is the same as the user manager's (`systemctl --user show-environment`): the service gets the manager's, so with another value the locks `install` takes wouldn't be the ones the timer's runs take (on this machine both are `/run/user/1000`, 2026-12-03); that `systemctl` and `systemd-analyze` are on `PATH`, that the units folder is in the manager's `UnitPath`, that `<bin>`'s path is plain and absolute, and that the three XDG folders, where set, are absolute (above);
- that linger is on (`loginctl show-user "$USER" -p Linger` prints `Linger=yes`). If not, it says to run `sudo loginctl enable-linger "$USER"`, and doesn't fail: the timer then runs only while the user is logged in.

It prints each result, and exits 1 if one fails.

`uninstall`: first the timer's own lock, as `install`'s step 0. Then, if the timer's unit file is in the units folder, `systemctl --user disable --now jd-cookie-agent.timer`, which stops the timer but not a run that's going; if that fails, it stops with its output. Without the file, it skips the call: `disable` on a unit that doesn't exist exits 1 (probed 2026-12-03: "Unit … does not exist"). A timer that's still loaded though its file is gone stops at `uninstall`'s `daemon-reload` below (probed 2026-12-03: after the reload, such a timer is `LoadState=not-found`, `ActiveState=failed`, and doesn't fire). Then it takes the runner's lock, `flock -n`: if a run holds it, it stops with "A run is going: run uninstall again when it ends", and leaves the units and the copy. Otherwise it removes both units and `bin/`, and runs `systemctl --user daemon-reload`. A unit or a copy that's already gone isn't an error. It leaves the clone, the logs, and the run folders.

`status` prints:
- `systemctl --user list-timers --all jd-cookie-agent.timer --no-pager` (the next and last run), and `systemctl --user show jd-cookie-agent.service -p ActiveState -p Result -p ExecMainStatus` (whether the timer's run is going, and how its last one ended)
- whether a run holds the lock now, by `flock -n` on it and releasing it at once: `a run is going` (the timer's or one by hand) or `no run is going`
- `installed from <commit>`, from `bin/commit.txt`, or `not installed`
- the commits on the checkout's `origin/main` after `<commit>` that change `scripts/` or `.agents/` (`git log --oneline <commit>..origin/main -- scripts .agents`, without fetching), with "run install to update", or `up to date with origin/main (as last fetched)`
- whether the copy still matches its commit: it extracts `<commit>`'s `scripts/` and `.agents/` into a temporary folder, as `install` does (`tar -x -p`), and compares it with `bin/`, without `commit.txt` and `units/`: the contents (`diff -r`), and each path's type and mode under the folder (`find . -mindepth 1 -printf '%P %y %m\n' | sort` on both; `diff -r` ignores modes, and the service needs `agent-run.sh` executable). `-mindepth 1` leaves out the folder itself: its mode isn't from the archive (probed 2026-12-03: `bin.new` made under `umask 022` is 755, a `mktemp -d` folder 700, with the same files inside). It prints `the copy matches <commit>` or `the copy differs from <commit>: run install`
- whether the installed unit files are the ones `install` would write now: it renders the templates from that temporary folder (`<commit>`'s), with the same values `install` uses (`<bin>`, the shell's `PATH`, and the three XDG folders), and compares them with the installed files. It prints `the units match` or `the units differ: run install`. Not `bin/units/`: the agent can change it as well as the installed files ("Security and configuration"), and then the two would still match. Run from a shell with another `PATH` than `install`'s, it says the units differ too, which is right: `install` would write other ones
- whether systemd has them loaded and the timer on: `systemctl --user show jd-cookie-agent.timer -p LoadState -p UnitFileState -p ActiveState -p NeedDaemonReload`, and `systemctl --user show jd-cookie-agent.service -p LoadState -p NeedDaemonReload` (`NeedDaemonReload` is each unit's own: a change to the service file alone shows only on the service). `the timer is on` when the timer's are `loaded`, `enabled`, `active`, and `no`, and the service's `loaded` and `no`, else `the timer isn't loaded, enabled, and active: run install` (probed 2026-12-03: with no such unit, it prints `LoadState=not-found`, `ActiveState=inactive`, an empty `UnitFileState`, and `NeedDaemonReload=no`)
- the newest log's last 40 lines. The journal has each run's output too: `journalctl --user -u jd-cookie-agent`.

Every subcommand needs `XDG_RUNTIME_DIR` (a login session), as the runner does, and the same value as the user manager's (see "Checks"): `install`, `uninstall`, and `status` check it before they take or probe a lock or change anything, and stop if it differs, since their locks would then not be the ones the timer's runs take.

## Security and configuration

- **Who can trigger it:** only the timer, or the user running the scripts.
- **What the timer runs:** `origin/main`'s commit as of the last `install`, which only a merged PR changes (the ruleset on `main`). Not the checkout's branch or its local changes, and not the runner's clone.
- **The agent can change the copy and the units:** it runs as the user, so a command it's allowed (`node -e`) can write `bin/` or `~/.config/systemd/user/`, as it can already write the user's checkout (the runner's spec, "Known gaps": "The agent can read the machine's credentials"). The copy protects the timer from the user's own branch, not from the agent. `status` says when the copy or the units no longer match its commit (it compares them with a new extraction of `<commit>`, and units rendered from it, not with anything in `bin/`), and `install` again replaces them. Running the agent as its own Linux user (a backlog item) closes it.
- **Failure modes,** added to the runner's:
  - A run longer than 5 hours is stopped by systemd: the next run finds its work as after a crash.
  - A failed run (exit 1) doesn't stop the timer (probed). `status` shows its result, and its log says why.
  - **A tool moved:** the `PATH` is the one from `install`. If a tool moves, say after nvm installs another Node version and removes the old one, each run's setup check fails and the run exits 1, every 15 minutes, until the user runs `install` again.
  - **The Claude login expired:** each `claude -p` try fails at once, so after 3 tries the run stops for help with Claude's output, as with a usage limit it doesn't recognize. The user signs in again (`claude auth login`), then removes `needs-help`. The other reviewer CLIs' logins are the same: a failed reviewer shows in the round's reviewer table.
  - A reboot or a shutdown during a run is a crash, as in the runner's spec.
  - **Linger off:** the timer runs only while the user is logged in. `check` warns.
  - `install` during a run: refused (the lock), so a run never sees its files change. A timer run during `install` exits at once (the lock), and the next one comes 15 minutes later.
  - `install` fails after the swap (writing the units, `daemon-reload`, or `enable`): the copy is new and the units may be old, or not loaded. It says so and exits 1; `status` shows which (the files differ, or the timer isn't on); `install` again, once the cause is fixed, finishes it.
  - `install` and `uninstall` at once: the second stops (the timer's own lock).
- **The project's rules:** rule 3, the runner's spec and `docs/devops.md`'s runner section get the timer in the same PR. Rule 2: the timer adds no state of its own beyond the copy's commit. The others are as in the runner's spec.
- **Settings:** the interval and the time cap are in the units, written by `install` (`OnUnitInactiveSec`, `TimeoutStartSec`), and `KEEP_DAYS` is a constant in `agent-run.sh`. No new environment variables.

## Tasks for the user

- **After this PR merges:** run `scripts/agent-timer.sh install`. The builder can't: it starts the timer, and the timer should run the merged `main`. Check: `scripts/agent-timer.sh status` shows the timer, `installed from` the merge commit, and that the copy matches it.
- **After that:** the real run (check 4). It happens after this PR merges, when this ticket's doc is frozen (ticket 0006), so its results go in 0004's "Delivery and review", in the run's PR before it merges, with a link back to this ticket's doc.
- **Already done on this machine:** linger is on (2026-11-18, checked again 2026-12-03).

## Implementation map

- `scripts/agent-timer.sh` (new): `check`, `install`, `uninstall`, `status`, as above. It reads nothing from the runner's clone.
- `scripts/agent-timer/jd-cookie-agent.service` and `jd-cookie-agent.timer` (new): the unit templates ("The units").
- `scripts/agent-run.sh`: `KEEP_DAYS` replaces `KEEP_LOGS`, and the cleanup of old logs and run folders moves to after the lock ("Keeping the run folders and logs").
- `scripts/test/agent-run.test.sh`: checks 1 to 3 below, with its stubs (the runner's `check` needs them), plus stubs for `systemctl` and `loginctl`. The file's header names the new checks.
- The runner's spec, `docs/features/0007-agent-runner.md`, edited in place, with a Changes line:
  - the status line ("parts 1, 2, and 3 of 4"), the summary, "Out of scope" (the timer is no longer to come), and `User-facing behavior` (the timer, besides running it by hand)
  - three places that call the timer "part 3", which was renamed part 4 on 2026-11-30: "Part 3 makes the timer run a copy instead" (before "One run"), "probed for the service, see part 3" (step 1), and "Part 3's `agent-timer.sh check` runs it too" (in "Checking the setup")
  - "Logs": `KEEP_DAYS`, and the run folders
  - a section "The timer", with this doc's "Processing", and the timer's checks as acceptance checks 21 to 23, and its known gap (the agent can change the copy)
  - the implementation map: `scripts/agent-timer.sh` and its templates
- `docs/devops.md`, "The runner": installing, updating, following, pausing, and removing the timer; that it takes the next free ready ticket once its last PR is merged or closed, and how to build a ticket in a session instead; the failure modes the user fixes (`install` again after a tool moves, `claude auth login`).
- `docs/README.md`: the runner's row in the Features table ("parts 1 to 3 of 4" becomes all four), and the Changes line for this ticket.
- `AGENTS.md`: a row for `scripts/agent-timer.sh` in the table.

## Acceptance checks

Checks 1 to 3 are in `agent-run.test.sh`, printing `ok 21` to `ok 23` (the runner's spec numbers them on). They run `agent-timer.sh` with `XDG_CONFIG_HOME`, `XDG_DATA_HOME`, `XDG_STATE_HOME`, and `XDG_RUNTIME_DIR` set to scratch folders, in a scratch checkout whose `origin` is a local bare repo: its `main` has the working tree's `scripts/` and `.agents/`, so the copy, and the unit templates, are the code under test. The `systemctl` stub records its arguments, answers `show-environment` with no `XDG_CONFIG_HOME` and `show -p UnitPath --value` with a list holding the scratch units folder (`$HOME/.config/systemd/user` under a scratch `HOME`), and can be told to fail one command; the `loginctl` stub prints `Linger=yes`.

1. **Install and uninstall:**
   - `install` writes both units in the scratch units folder, `bin/scripts/agent-run.sh` (executable, with the archive's mode), `bin/scripts/agent-run/settings.json`, `bin/.agents/skills/refine-ticket/reviewers.md`, and `bin/commit.txt` with the bare repo's `main` commit, and leaves no `bin.new`. It calls `systemctl --user daemon-reload`, then `systemctl --user enable --now jd-cookie-agent.timer`, and the lock is free when the stub gets `enable` (the stub tries `flock -n` on it).
   - The service has `Type=oneshot`, `TimeoutStartSec=5h`, `ExecStart=` the copy's `agent-run.sh`, and `Environment=` lines with the three XDG folders and `PATH`; a `PATH` with a `%` in it (a scratch folder named so) is written as `%%`. The timer has `OnBootSec=5min`, `OnUnitInactiveSec=15min`, and `WantedBy=timers.target`.
   - `systemd-analyze verify` on the two installed files exits 0 and prints no line that names either file (skipped, with `skip 21`, where there's no `systemd-analyze`). Probed 2026-11-19 (systemd 259): `verify` exits 0 even for an unknown key and only prints a warning, hence the check on its output; `--user verify` fails with no login session, as in CI, while plain `verify` works; a missing `ExecStart` program makes it exit 1.
   - `uninstall` calls `systemctl --user disable --now jd-cookie-agent.timer`, removes both units and `bin/`, and leaves the state folder. A second `uninstall`, and one where nothing was installed, exit 0 without calling `disable`; one with only `bin/` left removes it.
   - **Stops,** each exiting 1, writing no unit, changing nothing in `bin/`, and leaving no `bin.new`: with `app.pem` readable by others (mode `644`), `check` and `install`; with the fetch failing (origin's path moved away), `install`; with an `XDG_DATA_HOME` that has a space in it, `check` and `install`, naming the path; with a relative `XDG_STATE_HOME`, `check` and `install`, naming it; with the stub's `show-environment` giving another `XDG_RUNTIME_DIR` than the test's, `check`, `install`, and `uninstall` (which leaves the units and `bin/`), and `status` exits 1 too; with another process holding the lock, `install`, with "A run is going", before it fetches; and `uninstall` the same, leaving the units and `bin/`.
   - With the stub failing `daemon-reload` (and then answering `show` with `NeedDaemonReload=yes`), `install` exits 1 with "The copy is updated, but the units may not be", and `status` says `the units match` and `the timer isn't loaded, enabled, and active`; the same when only the service's `show` answers `NeedDaemonReload=yes`; a second `install`, with the stub working (answering `loaded`, `enabled`, `active`, `no`), exits 0, and `status` says `the timer is on`. With the stub failing `enable`, the same message.
   - With another process holding the timer's own lock, `install` and `uninstall` exit 1 with "Another install or uninstall is going", and change nothing.
   - With `Linger=no`, `check` says to run `sudo loginctl enable-linger`, and exits 0. With a `UnitPath` that doesn't list the units folder, `check` exits 1.
2. **The copy is `origin/main`'s:**
   - With the scratch checkout on a branch whose committed `scripts/agent-run/settings.json` and `scripts/agent-timer/jd-cookie-agent.timer` differ from `main`'s, and an uncommitted change to its `scripts/agent-run.sh`, `install` makes a copy whose files are `main`'s, and a timer unit from `main`'s template.
   - The service's command, run with the unit's `Environment=` values (the runner with its stubs, and one ready ticket), passes `claude` a `--settings` file with `main`'s content.
   - `status` prints `installed from <main's commit>`, `the copy matches`, `the units match`, `the timer is on`, and `no run is going`; with another process holding the lock, `a run is going`.
   - After a new commit on the bare repo's `main` that changes `scripts/`, and a fetch, `status` names that commit and says to run install. With `install` run under `umask 077` and `status` under `umask 022`, it says the copy matches. After a change to a file's content in `bin/`, and separately after `chmod -x` on `bin/scripts/agent-run.sh`, it says the copy differs. With `install` run under `umask 022` and `status` under `umask 077`, it says the copy matches too. After a change to the installed service file, separately with the timer file removed, and separately with the same change to both the installed service file and `bin/units/`, it says `the units differ: run install`.
3. **Old run folders and logs:** with run folders and logs named 31 days ago and 29 days ago, one 31-day-old run folder with a `base.txt`, and one with only `abandoned-<id>/base.txt`, a run removes the other 31-day-old ones, keeps those two, and keeps the 29-day-old ones. A run that exits on the lock removes nothing.
4. **The real run,** with the user, after the merge: with the timer installed and one small ticket `ready` ("Delete expired session rows", ticket 0004), the timer's runs claim it, build it, open a PR as `jd-cookie-agent[bot]`, and take it through review rounds, Qodo's review (which the runner asks for), and the rounds after it, until it comments `Ready for review by the user.` The check passes there. A stop with `needs-help` on the way doesn't end it: the user fixes what's needed and removes the label, as the runner's spec says, the timer goes on, and the record says where and why the user stepped in. If the PR never gets there (the user closes it, or the run can't go on), the check hasn't passed, and the record says why; it's run again on the next small ticket. Shown by the PR, its comments, the runner's logs, and `journalctl --user -u jd-cookie-agent`. Record what happened in 0004's "Delivery and review", in the run's PR before it merges (see "Tasks for the user"): who opened the PR, the checks, the rounds and their reviewers, Qodo's requests and findings, the retries, and where the user had to step in. That record is a commit on the PR's branch after `Ready for review by the user.`, by the user or a session: a head the agents didn't review, so the next timer run runs one more round, and comments `Ready for review by the user.` again on the new head; that's expected, and the record notes it. It's the first real run of the review rounds and of the Qodo step.
5. `npm run check` passes locally and in CI, and `docs/devops.md`'s runner section has the timer.

## Readiness review

Split on 2026-11-19 from "An agent that builds ready tickets on a timer", after its review round 2. That doc's two review rounds covered this part's design too; their record is in [the runner's ticket](../tickets/0007-agent-runner.md#readiness-review). Answered questions that apply here (see that record): Q3 (the probe of `claude -p` under `systemd-run --user`: it worked).

Refined 2026-12-03 by Claude Code (claude-opus-5-5).

- **Goal, restated:** the user runs the runner by hand every 15 minutes while a PR is in review. A systemd user timer, installed with one command, runs it instead, from a copy of `origin/main`'s runner, so ready tickets go from `ready` to `Ready for review by the user.` unattended, one at a time.
- **Is it needed:** already built? No: no `scripts/agent-timer.sh` or unit files in the repo, and the runner's spec lists the timer as the part left (looked in `scripts/`, `docs/features/0007-agent-runner.md`, `docs/tickets/`, `docs/devops.md`). Overlaps? "Remove the Qodo hackathon from the repo" also edited this doc's "Day 4 of the hackathon" (Q1). No open PRs. Dropped before? No.
- **Definition of Ready** (before this refinement's edits): 1 fail (it described parts 1 and 2 only, and cited the hackathon), 2 open (the overlap), 3 pass, 4 pass, 5 fail (the copy's flat file list would fail the runner's own setup check since parts 2 and 3; a 4-hour cap under the longest run; "part 3" for the timer in the runner's spec), 6 pass, 7 fail (check 3 predated the Qodo step; check 2 was vague), 8 pass, 9 fail (no failure modes for the copy, `PATH`, or an expired login; run folders never removed), 10 fail (Q1 to Q4).
- **Questions and answers:**
  - Q1: remove "Day 4 of the hackathon" from this doc and its row now, and drop those two places from "Remove the Qodo hackathon from the repo"? → Yes (2026-12-03).
  - Q2: the timer takes the next free `ready` ticket once its last PR is merged or closed, whatever it's about, with no opt-in mark; to build one in a session, claim it by name first, or pause the timer? → Yes (2026-12-03).
  - Q3: where `install` takes the copy from: the working tree as it is; only a clean checkout at `origin/main`; or `origin/main`'s commit with `git archive`, on any branch, with the commit recorded and shown by `status`? → The last (2026-12-03).
  - Q4: on a timer, about 96 run folders a day, never removed, and the newest 200 logs are about two days: keep both for 30 days (`KEEP_DAYS`), never removing a run folder with saved work (`base.txt`)? → Yes (2026-12-03).
- **Review round 1:** Codex (gpt-6.1-sol) and opencode (ollama-cloud/kimi-k3.1-pro). Both restatements match the goal above.
  - Codex 1 (blocking): two `install`s at once share `bin.new` before either takes the lock. Evidence: the old steps 2 to 4 (fixed staging, lock only at step 4). Done: fixed, the lock is now step 1, so only its holder touches `bin.new`.
  - Codex 2, opencode 1 (blocking): the cleanup would delete saved work under `abandoned-<id>/base.txt`. Evidence: `scripts/agent-run.sh:1255-1260` (`local dir=$run/abandoned-$rid`, `save_work`). Done: fixed, a `base.txt` anywhere in the folder keeps it; check 3 has that case.
  - Codex 3, opencode 5 (blocking): `ExecStart=` had no quoting or escaping rule for `<bin>`. Evidence: the old "The units". Done: fixed, `install` and `check` stop on a `<bin>` with characters outside a plain set; a case with a space in `XDG_DATA_HOME`.
  - Codex 4 (blocking, needs a run): the shell's `XDG_CONFIG_HOME` can put the units where the running manager doesn't look. Ran: with `XDG_CONFIG_HOME` set in the shell, `systemctl --user show -p UnitPath` didn't list it. Done: fixed, the units folder is the manager's (`show-environment`), and `check` checks it's in `UnitPath`.
  - Codex 5 (minor): check 1 didn't assert the timer's settings. Done: fixed.
  - opencode 2 (blocking): an old checkout's `agent-timer.sh` would write old units. Done: fixed, the units are rendered from templates in the staged copy (`scripts/agent-timer/`), and `status` compares them.
  - opencode 3 (blocking): `status` couldn't show a run by hand. Done: fixed, `status` probes the lock.
  - opencode 4 (blocking, needs a run): `diff -r` ignores modes. Ran: `diff -r` on a 755 and a 644 copy of one file exits 0. Done: fixed, `status` compares types and modes too; a `chmod -x` case.
  - opencode 6 (blocking): `enable --now` started the first run while `install` still held the lock, so it exited at once. Evidence: the old step 4 ("held until `install` exits") and `scripts/agent-run.sh:2096-2098`. Done: fixed, the lock is released before `enable --now`; the stub checks it.
  - opencode 7 (blocking): no recovery for a failure after the swap. Done: fixed, the message, `status`, and `install` again; a case with `daemon-reload` failing.
  - opencode 8 (minor): the time math left out a second review run (`scripts/agent-run.sh:1559`, `for k in 1 2`). Done: fixed, about 4 hours 10 minutes, under the 5-hour cap.
  - Dropped: 0.
- **Review round 2:** Codex (gpt-6.1-sol) and opencode (ollama-cloud/kimi-k3.1-pro), on round 1's fixes. Both restatements match.
  - Codex 1, opencode 2 (blocking): after a failed `daemon-reload` or `enable`, the unit files already match, so "`status` says the units differ" couldn't hold. Evidence: the old step 7 and check 1's case. Done: fixed, `status` also shows systemd's view of the timer (`LoadState`, `UnitFileState`, `ActiveState`, `NeedDaemonReload`), and the case expects `the units match` and `the timer isn't … active`.
  - opencode 1 (blocking): `install` releases the runner's lock before `enable`, so an `uninstall` in that moment could remove everything and leave an enabled timer with no units. Done: fixed, a second lock, the timer's own, held through the whole of `install` and of `uninstall`; a case.
  - opencode 3 (blocking): check 4 could pass on a `needs-help` stop without a round or Qodo. Done: fixed, it passes only at `Ready for review by the user.`; a stop on the way is recorded and the timer goes on after the user's fix.
  - opencode 4 (blocking, needs a run): a relative `XDG_DATA_HOME` makes a relative `ExecStart`. Ran: `systemd-analyze verify` on `ExecStart=relative/…` says "Neither a valid executable name nor an absolute path", exit 1. Done: fixed, `check` and `install` stop on a relative path in any of the three XDG folders; a case.
  - Dropped: 0.
- **Review round 3:** Codex (gpt-6.1-sol): no findings. opencode (ollama-cloud/kimi-k3.1-pro): 3. Both restatements match.
  - opencode 1 (blocking, needs a run): `NeedDaemonReload` is per unit, so a failed reload after a change to the service file alone would still show `the timer is on`. Not run: the probe writes units into `~/.config/systemd/user`. Done: fixed anyway, at the cost of one more `show`: `status` reads the service's `NeedDaemonReload` too; a case.
  - opencode 2 (blocking): the locks use the shell's `XDG_RUNTIME_DIR`, the service the manager's. Evidence: the service gets `XDG_RUNTIME_DIR` from the manager (this doc, "The units"); on this machine both are `/run/user/1000`. Done: fixed, `check` and `install` stop if they differ; a case.
  - opencode 3 (blocking): no case reached `the units differ`. Done: fixed, two cases.
  - Dropped: 0.
- **Review round 4:** Codex (gpt-6.1-sol): 1. opencode (ollama-cloud/kimi-k3.1-pro): no findings. Both restatements match.
  - Codex 1 (blocking): `uninstall` didn't check that the shell's `XDG_RUNTIME_DIR` is the manager's, so it could take other locks and remove `bin/` under a running run, which reads its prompts and settings again on each try (`scripts/agent-run.sh:842`, `fill "$prompts/settings.json" …`). Done: fixed, every subcommand checks it before a lock; the case covers `uninstall` and `status`.
  - Dropped: 0.
- **Review round 5:** Codex (gpt-6.1-sol): no findings. opencode (ollama-cloud/kimi-k3.1-pro): 3. Both restatements match.
  - opencode 1 (blocking, needs a run): `uninstall` always calls `disable`, which fails on a missing unit, though "already gone isn't an error". Ran: `systemctl --user disable --now <no such unit>.timer` printed "Unit … does not exist", exit 1. Done: fixed, `disable` only when the timer's file is there; cases for a second `uninstall` and none installed.
  - opencode 2 (blocking, needs a run): `tar -x` applies the `umask`, so `status` could see other modes than `install` made. Ran: 700 under `umask 077`, 755 under 022; with `-p`, 775 both. Done: fixed, `tar -x -p` in both; a case with two `umask`s.
  - opencode 3 (minor): "the first run starts at once" isn't so in the first 5 minutes after boot. Done: fixed, the sentence says so.
  - Dropped: 0.
- **Review round 6:** Codex (gpt-6.1-sol): 1. opencode (ollama-cloud/kimi-k3.1-pro): 3. Both restatements match.
  - Codex 1 and opencode 2 (blocking, needs a run): `status`'s mode comparison takes in the extraction folder itself, whose mode isn't from the archive. Ran: `bin.new` made under `umask 022` is `d 755`, a `mktemp -d` folder `d 700`, so `find .` differs on the root line; with `-mindepth 1`, no difference. Done: fixed, `-mindepth 1`; the case runs both `umask` orders.
  - opencode 3 (blocking): `status` compares the installed units only with `bin/units/`, so the same change to both shows `the units match`. Evidence: line 101 ("whether the installed unit files match `bin/units/`"); the agent can write both ("Security and configuration"). Done: fixed, `status` renders the units from its new extraction of `<commit>` with `install`'s values and compares with those; a case.
  - Dropped: 1. opencode 1 (blocking, needs a run): `uninstall` skips `disable --now` when the timer's file is gone, so a loaded timer would keep firing. Ran: a scratch timer, started, then its file removed (and separately both files), then `daemon-reload`: `LoadState=not-found`, `ActiveState=failed`, not active, so the reload that ends `uninstall` stops it. The doc now says so.

## Decisions made for this ticket

- **A systemd user timer on the user's machine, installed by a script** (2026-11-18), so a new machine is set up with one command. Not GitHub Actions: it would need a Claude API key as a secret in a public repo, and it couldn't use the user's Claude login. Not T3 Code's scheduled tasks: nothing would be in the repo to review or reuse.
- **The user starts the timer** (2026-11-18): `install` is a task for the user, after the merge.
- **No hackathon in this doc** (2026-12-03): the user stopped taking part on 2026-12-01. The timer and its real run on 0004 stay: they're how the runner becomes automatic. The item "Remove the Qodo hackathon from the repo" no longer lists this doc and its row.
- **The timer takes the next free ready ticket** (2026-12-03), whatever it's about, including changes to the runner, with no opt-in mark: the smallest design, and 0004 is the only ready ticket. To build one in a session, claim it by name first, or pause the timer.
- **The copy is `origin/main`'s commit** (2026-12-03), taken with `git archive` after a fetch, on any branch, with the commit recorded and shown by `status`: like a deploy of a reviewed commit, not of a working folder, and it can't fail because the user is in the middle of a branch. Not the working tree (it would install a branch's or an edit's code, silently), and not "only on a clean `main`" (it refuses whenever the user is mid-work). It gives up installing unmerged runner code to try it; the tests cover that.
- **Run folders and logs are kept 30 days** (2026-12-03), not the newest 200 logs and every run folder: on a timer, 200 logs are about two days, and the run folders would grow without end. A run folder with saved work stays, since a stop's PR names it for restoring the work.
