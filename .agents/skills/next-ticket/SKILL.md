---
name: next-ticket
description: Pick up the next ready ticket from this repo's backlog (docs/backlog/README.md), claim it so no other agent takes it, build it on its own branch, and take it through its PR and review. Use when asked to work on the backlog, pick up a ticket, or build a numbered backlog item such as 0003.
---

# Next ticket

The backlog is `docs/backlog/README.md`. Its "How it works" section defines the statuses and the lifecycle of a ticket. This skill is how an agent carries a ticket through that lifecycle. Several agents may run it at the same time, so the claim step is the only safe way to start one.

## 1. Claim a ticket

```bash
scripts/ticket.sh claim next <agent-name>        # the first free ready ticket
scripts/ticket.sh claim NNNN-slug <agent-name>    # only if the user named a ticket
```

Picking and claiming are one step, so the time between seeing a ticket as free and claiming it stays short. `claim next` goes through `main`'s `ready` tickets in priority order, skips those already claimed (their branch exists on `origin`) and those waiting on a blocker that isn't built yet (their row's Notes start "Blocked by: …"; `list` shows them as `waiting on: …`), and tries to claim the first free one. If another agent wins the race for it, it tries the next one. If a ticket stopped being `ready` after it was listed, it reads the list again once and starts over. It stops at the first ticket it wins. To see the tickets and which are claimed without claiming anything, run `scripts/ticket.sh list`.

Don't build an `idea` or `designed` item, and don't mark anything `ready` yourself: only the user decides that, through the `refine-ticket` skill or by hand. If the user asks you to get an item ready, use `refine-ticket`.

Use a name that tells agents apart, e.g. `claude-<short session id>`. The script, for each ticket it tries:
- creates the branch `NNNN-slug` from `origin/main`
- commits the status `in progress (claim <id>, <agent>, <time>)`
- pushes create-only, then checks that `origin` has *its* commit
- fetches `main` again and checks that the ticket is still `ready`, with the design doc it was claimed with

What the exit codes mean:
- **0:** the ticket is yours, and you're on its branch.
- **3:** with `next`, no free ticket is left: stop and tell the user. With a named ticket, another agent got there first: tell the user, or run `claim next`. Never delete or overwrite another agent's branch, and never push to it with `--force`.
- **2:** the ticket isn't `ready` or is waiting on a blocker, your checkout has changes (untracked files count), a local branch is in the way, or the claim commit failed. Your checkout is left as it was. Fix the cause or ask the user.
- **4:** the outcome isn't settled. Either `origin` couldn't be reached, or the claim is yours but `main`'s backlog or the ticket's blockers couldn't be read to check it's still ready (the message says which, and a missing file on `main` is for the user to fix). If the script kept your local branch, run `scripts/ticket.sh verify NNNN-slug` once the cause is gone. It returns 0 if the claim is yours, 3 if it isn't (the message says whether to claim again), 5 as below, and 4 if the cause is still there. If there is no local branch, as when the push failed and `origin` has no branch (`nobody holds the claim`), try the claim again.
- **5:** the claim is yours, but the user withdrew or changed the ticket on `main` while you claimed it, or gave it a blocker that isn't built. Don't build it. Tell the user, and leave the branch: it still holds the claim, and only the user releases it.

## 2. Build it

Read the ticket's design doc, `docs/backlog/NNNN-slug.md`, all of it. Its acceptance checks define what "done" means. Also follow `AGENTS.md`: its rules apply to every ticket.

- If the design doc turns out to be wrong or incomplete, don't guess at something big. Ask the user. Small gaps can be decided and written down in the doc.
- In the same branch, follow "Building it" in `docs/backlog/README.md`. The spec docs (`docs/README.md`, `docs/devops.md`, `docs/features/`) say what the system does now, and the ticket's doc becomes its history, in `docs/tickets/` ("Writing a feature doc" in `docs/README.md`):
  1. **The ticket doc:** `git mv docs/backlog/NNNN-slug.md docs/tickets/NNNN-slug.md`, and update its spec sections, including the implementation map, to match what was built. Its status line says built, with the date, followed by a **Spec docs changed** line linking each spec doc it changed.
  2. **Make its links stable:** links to spec docs by file only, with no `#…`; links to other docs in `docs/tickets/` as they are; anything else on `main` as a GitHub permalink; a file this PR adds as plain text (see "Stable links" in `docs/README.md`).
  3. **The spec:** for a new capability, write `docs/features/NNNN-slug.md`, with the ticket's number, and add it to the Features table in `docs/README.md`. For a change to an existing capability, edit its spec doc in place. Operational changes go in `docs/devops.md`. Never rename or delete a spec doc once the PR that added it has merged.
  4. **Changes lists:** a line for this ticket at the end of each changed spec doc's **Changes** section.
  5. **The index:** a row in `docs/tickets/README.md`, with the PR number added in a commit once the PR is open.
  6. Delete the ticket's row from `docs/backlog/README.md`, which also removes the claim status, and fix links to the old path everywhere outside `docs/tickets/`. Never edit a ticket doc in `docs/tickets/` whose PR has merged.
- Commit with Conventional Commits messages, and let the hooks run.
- Run `npm run check` before pushing. Run the Valkey tests too if the change touches rate limiting.

## 3. Open the PR

**First, review it with our agents.** After `npm run check` passes and the work is committed, run `main`'s copy of `scripts/agent-review.sh`, not the branch's, so a branch can't change how it's reviewed. From the repo root:

```bash
git fetch origin
script=scripts/agent-review.sh                 # main has no copy yet: the branch's own
if git cat-file -e origin/main:scripts/agent-review.sh 2>/dev/null; then
  d=$(mktemp -d)
  script=$d/scripts/agent-review.sh
  for f in scripts/agent-review.sh scripts/agent-review/opencode.md .agents/skills/refine-ticket/reviewers.md; do
    if ! { mkdir -p "$d/$(dirname "$f")" && git show "origin/main:$f" >"$d/$f"; }; then
      echo "couldn't copy $f from origin/main: stop and tell the user" >&2
      script=
      break
    fi
  done
fi
[ -n "$script" ] && bash "$script"
```

Run it in the background: a run can take longer than your foreground command limit (Claude Code's is 10 minutes). Leave the checkout alone until it's done: a change there reads as a write (exit 4). If a copy fails, it stops before running anything: tell the user, as for exit 7. It reviews the branch's commits since `main` with five reviewers at once (Codex, Claude Code, and opencode with each of its models), read-only, in a throwaway clone, and prints a summary and its run folder. It doesn't judge the findings; you do. The runner doesn't run it yet (ticket 0009's redesign will), so the runner's agent skips this part. What to do on each exit:
- **0:** check each finding: open the file and line it names, then keep it (fix it in a new commit, and run `npm run check` again), answer it (it's right as it is, with the reason), or drop it (no evidence, or evidence that doesn't show it). Say in the PR's body what the run found and what was done, naming any reviewer that didn't finish.
- **1** (no reviewer finished): run it once more. If it fails again, open the PR anyway, and say so in its body: the reviewers are a help, not a gate.
- **2:** look at what's uncommitted. If it's yours, commit it and run it again; if it isn't (a file you didn't write), stop and tell the user. **3:** nothing to review; go on.
- **4, 5, or 7:** stop and tell the user, with the script's output: a reviewer wrote something, opencode's permissions weren't read-only, or the setup failed.
- **6:** the branch moved while it ran. Run it again once the branch is still, so the PR's head is the one reviewed.
- **130 or 143:** it was interrupted, and cleaned up. Run it again.

Run it once per PR, before the PR opens. After the last attempt, add one row per reviewer per run to [`reviewers.md`](reviewers.md), from the summaries you kept, in one commit before the PR opens (rows written between attempts would be an uncommitted change, which the next attempt refuses). Which runs get rows is in that file.

Then open the PR:

- **Title:** a Conventional Commits title. The type and scope should match the change, e.g. `feat(server): delete expired session rows`. Use `!` for breaking changes.
- **Body:**
  - Start with `Ticket: NNNN-slug (docs/tickets/NNNN-slug.md)`.
  - Then what was built.
  - Then each acceptance check and how it was verified.
  - End with the attribution line.
- Link the PR in T3 Code if that tool is available.

## 4. Take it through review

- After each push, check the PR about 10 minutes later, then again 30 minutes after that if nothing changed. Look for Qodo's review, CI results, and comments.
- Fix each finding, or answer it with the reason it stays. Each fix is a new push, which starts the checks over.
- **Keep the branch up to date with `main`.** Other tickets' PRs edit the same tables: the Features table in `docs/README.md` and the backlog table. When `main` moves on, merge it into your branch with `git fetch origin && git merge origin/main`. Don't rebase, so no force-push is needed. In a table conflict, keep both sides: every merged ticket's feature row stays, and every merged ticket's backlog row stays gone. Then run `npm run check` again and push. Do this before asking the user to merge, too.
- Before the PR is merged, fill in the doc's **Delivery and review** section:
  - which acceptance checks passed, and how
  - what the review found, and what was done about each finding
  - whether anything should change in `AGENTS.md` rules, skills, or the context reviewers get

  If something should change, suggest it to the user rather than changing the rules in the same PR.
- The user merges. Don't merge it yourself.

## 5. Hand back

Tell the user the ticket, the PR link, the check and review status, and anything that needs their decision. Then, if asked to continue, go back to step 1.

If you have to stop partway, push what you have and tell the user. Leave the branch: it still holds the claim. Only the user releases a claim, by deleting the branch.
