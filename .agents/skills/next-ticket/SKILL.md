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

Run it in the background: a run can take longer than your foreground command limit (Claude Code's is 10 minutes). Leave the checkout alone until it's done: a change there reads as a write (exit 4). If a copy fails, it stops before running anything: tell the user, as for exit 7. It reviews the branch's commits since `main` with five reviewers at once (Codex, Claude Code, and opencode with each of its models), read-only, in a throwaway clone, and prints a summary and its run folder. It doesn't judge the findings; you do. The runner's build doesn't run it: its agent skips this part, and the runner runs it itself in each review round of its PRs (the review step in `docs/features/0007-agent-runner.md`). What to do on each exit:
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

Qodo doesn't review a PR on its own: the repo's `.pr_agent.toml` turns its automatic review off, and it reviews when asked, with a `/agentic_review` comment ("Code review" in `docs/devops.md`). So the PR is asked for one Qodo review, once it's ready, and for a second, last one only if code changed after it. (The runner asks on its own PRs, by these rules, once its review rounds have nothing left: a session doesn't ask there. See "The Qodo step" in `docs/features/0007-agent-runner.md`.)

### Ask Qodo once

Only the agent that holds the ticket's claim asks on its PR, so two sessions never ask at once on one PR.

What the steps below mean by:
- **A request:** an issue comment on the PR whose body, after any leading white space, starts with the command `/agentic_review`, alone or followed by white space (options, or other text). Count the requests from the PR itself, never from memory, so a session that resumes, or a post whose result was lost, can't ask twice:

  ```sh
  gh api --paginate "repos/JD-cookie/Test01/issues/<n>/comments?per_page=100" \
    --jq '.[] | select(.body | test("^\\s*/agentic_review(\\s|$)")) | "\(.id) \(.created_at) \(.user.login)"'
  ```

  One line per request: its comment id, time, and author. If the command fails, the count failed: tell the user, and don't post. A request recorded in the Delivery and review section still counts if its comment has since been deleted or edited: the requests are those recorded there plus those on the PR that aren't. You post at most two, through `gh` as `JD-cookie`. A request from any other login (the repo is public) costs a review too: tell the user about it, and post nothing until they decide whether it counts toward the two. A third or later request is handled like any other (its window, its answer, its findings); tell the user about it, and post nothing more.
- **A request's window:** from its `created_at` to the next request's `created_at`, or to now for the latest. Each of Qodo's results (all by `qodo-code-review[bot]`) belongs to the request whose window it falls in, so one result never answers two requests.
- **Qodo's answer to a request:** the first of Qodo's results in its window. That's either its issue comment whose body contains `<h3>Code Review by Qodo</h3>` and the marker `<!-- https://github.com/JD-cookie/Test01/commit/<sha> -->`, updated in the window (`updated_at`), or a skip or a notice posted in it. The marker names the commit Qodo reviewed, whatever the head was when the request was made: that's **the reviewed commit**. Qodo's other comment, `<h3>PR Summary by Qodo</h3>`, names a commit too, and isn't an answer. Qodo also edits its one review comment without a new review (a ticked checkbox, a dismissed finding, its own "Resolved" marks), which moves `updated_at`. So the comment is a new answer only if its marker names a commit not already recorded as reviewed in the Delivery and review section; one whose marker names a recorded commit is an edit, not an answer. (A request made with no new commit can only get a review of a recorded commit: tell the user.) A request recorded as answered stays answered, however its comment's `updated_at` moves later.
- **Qodo's findings,** for one answer: the review comment's numbered findings (read it whole, with its "Resolved" and "New" marks), the inline review comments (`gh api --paginate "repos/JD-cookie/Test01/pulls/<n>/comments?per_page=100"`, `updated_at` in the window), and the review bodies (`…/pulls/<n>/reviews`, `submitted_at` in the window: a review's `updated_at` is `null`). "No findings" means none in any of the three.
- **A skip or a notice:** a Qodo comment that says no review is coming: "Qodo did not complete this review — the change was judged trivial", a `<!-- qodo:billing-blocked -->` comment, or "reviews are paused".
- **Overlapping requests:** a request whose window ended, because a later request came, with no answer in it, and none listed for it in the Delivery and review section. Either two requests were posted before Qodo answered the first, or Qodo has since replaced the first answer (it updates its one review comment in place). Which findings answer which request can't be told: tell the user, with the requests' times and Qodo's comments, and post nothing until they decide.
- **What's been handled** is in the ticket doc's Delivery and review section, committed with each fix: each request, by its id, time, and author; each of Qodo's results, by its comment or review id and its time, with the reviewed commit its marker names (for an answer), and the id of the request whose window it fell in (read from a request list fetched after the result was, so a request posted in between isn't missed), what was done about each finding, and each decision of the user's (a skip, a notice, no answer, overlapping requests). A result not listed there isn't handled yet. Step 4 takes the reviewed commit from there, not from the live comment, which Qodo rewrites in place.
- **Ready for Qodo:** all of these:
  - CI is done and green on the PR's head:

    ```sh
    gh pr view <n> --json statusCheckRollup --jq '.statusCheckRollup
      | map(if .__typename == "CheckRun"
            then {k: "\(.workflowName)/\(.name)", t: (.startedAt // ""), s: "\(.status) \(.conclusion)"}
            else {k: .context, t: (.startedAt // ""), s: "COMPLETED \(.state)"} end)
      | group_by(.k)
      | map((map(select(.s | startswith("COMPLETED ") | not)) | first) // max_by(.t))
      | .[] | "\(.k) \(.s)"'
    ```

    It lists at least the four jobs `CI/server`, `CI/app`, `CI/scripts`, and `PR title/pr-title` (an empty or partial list isn't done), and every line it prints, those four and any job the PR itself adds, is `COMPLETED SUCCESS`. A job run more than once on the head counts by a run still queued or in progress if it has one, and otherwise by its latest run (editing the PR reruns `pr-title`, cancelling the run in progress; a queued run has no start time yet), and a commit status from an integration counts as `COMPLETED <its state>`. A job that hasn't reported yet, or is still `IN_PROGRESS` or `QUEUED` (`PENDING` for a status), means CI isn't done; any other result (`FAILURE`, `CANCELLED`, `SKIPPED`, `ERROR`) means it isn't green.
  - The branch is up to date with `main`: `git merge-base --is-ancestor origin/main HEAD` after `git fetch origin`.
  - Step 3's agent review is done: it exited 0 and its findings are fixed or answered, or it failed twice and the PR's body says so, or it exited 3 (nothing to review).

The steps:
1. **Count the requests so far.** None: go on to 2. One or more already (a session resumed, or someone else asked): don't post. Go to 3 with each request, oldest first, whose answer or findings aren't all handled yet, whether it came before or after the resume.
2. **When the PR is ready for Qodo,** count the requests again, right before posting, and post only if there are still none. Any there now (someone asked while CI ran) are handled as in 1, and nothing is posted. The PR's head must equal `git rev-parse HEAD` (`gh pr view <n> --json headRefOid --jq .headRefOid`). Post one comment, exactly `/agentic_review`:

   ```sh
   gh pr comment <n> --body /agentic_review
   ```

   If the command fails, or its result is lost, don't post again: the comment may be there anyway. Tell the user, who looks at the PR; a request on the PR is then counted as in 1. Push nothing until Qodo answers, so that it reviews what was asked about (if it reviews a later commit anyway, its marker says so). Someone may post at the same moment as your read: two requests then overlap, which goes to the user.
3. **Wait for Qodo's answer to it,** checking the PR about 10 minutes later, then 30 minutes after that, and read Qodo's findings. Then:
   - **A skip or a notice:** don't ask again. Tell the user, with the comment, and wait for their answer: a PR that changes code with no Qodo review is the user's call. Write their answer in the Delivery and review section.
   - **No answer** at the 30-minute check: check once more at 60 minutes (a review can take 20). Still none (no review, no skip, no notice): tell the user, as for a notice. Don't ask again.
   - **Overlapping requests:** tell the user, and post nothing until they decide.
   - **A late answer,** after the user decided about no answer: handle its findings like any other's; step 5 finds it. Post nothing more: if its fixes change code, the Delivery and review section says so, and a second request is the user's call.
   - **Findings:** fix or answer each, in new commits.
   - **No findings:** go on to the Delivery and review section.
4. **Ask once more, only if code changed after the review,** and only after the first request. If code outside `docs/` changed since the reviewed commit, whether it fixes Qodo's findings or not (a CI fix, a later change: code Qodo hasn't seen), count the requests again (as in 1) right before posting, and ask as in 2 only if there's still just one, once the PR is ready for Qodo again. Then handle the answer as in 3. If someone else has posted the second already, it's the second: handle its answer as in 3, and don't post. That's the last: never a third request. The second review's findings are fixed or answered, and their fixes aren't reviewed by Qodo again.

   What a merge of `main` brings doesn't count: it was reviewed in its own PRs. The test compares the PR's head with what the reviewed commit would be with the same `main` in it, Git's own merge (`git merge-tree --write-tree`, Git 2.38 or later) of the reviewed commit and the newest `main` commit the head contains. Any difference outside `docs/` is code Qodo hasn't seen: a fix, a merged topic branch, code written to resolve a conflict.

   Run it from the repo root, on the branch, at the PR's head: after `git fetch origin`, `gh pr view <n> --json headRefOid --jq .headRefOid` must equal `git rev-parse HEAD`. If someone else pushed to the branch, bring that in first (`git merge --ff-only origin/<branch>`), and if that fails, tell the user. `r` is the newest reviewed commit recorded in the Delivery and review section:

   ```sh
   r=<reviewed sha>
   (
     git fetch -q origin || exit 2
     git cat-file -e "$r^{commit}" 2>/dev/null || exit 2
     base=$(git merge-base HEAD origin/main) || exit 2
     out=$(git merge-tree --write-tree --no-messages --name-only "$r" "$base"); st=$?
     [ "$st" -eq 0 ] || [ "$st" -eq 1 ] || exit 2
     tree=$(printf '%s\n' "$out" | head -n 1)
     [ -n "$tree" ] || exit 2
     if [ "$st" -eq 1 ]; then
       names=$(printf '%s\n' "$out" | tail -n +2)
       [ -n "$names" ] || exit 0
       printf '%s\n' "$names" | grep -qvE '^"?docs/' && exit 0
     fi
     git diff --quiet "$tree" HEAD -- . ':!docs/'
     case $? in 0) exit 1 ;; 1) exit 0 ;; *) exit 2 ;; esac
   )
   ```

   It exits 0 when there's code to ask about, 1 when there isn't, and 2 when the test itself failed (a fetch, a missing commit): then tell the user, and don't post. When Git's own merge of the reviewed commit and `main` conflicts, `git merge-tree` exits 1 and lists the conflicted paths after the tree, one per line (a path with special or non-ASCII characters is quoted, `"docs/caf\303\251.md"`, hence the `"?`). A conflict in any path outside `docs/` asks without comparing trees, even if the branch's own merges went cleanly or kept its side: that asks once more than strictly needed, the safe way, and never lets code through unseen. A conflict only in `docs/` (the shared tables, most often) is left out like any other docs change, and the rest of the tree is compared. (`merge-tree` also exits 1 for a commit it can't find, so the test checks `$r` first.) The subshell keeps `exit` from closing your shell.
5. **Before handing the PR back for the merge,** and after every later push (a CI fix, the user's comments, a merge of `main`), count the requests again and go through every request, oldest first, as in 3: a result not handled yet is handled, a late answer included; a closed window with no answer is overlapping requests; and the latest request, with no answer yet, is waited for as in 3, whoever posted it. A request the user has already decided about (a skip, a notice, no answer) isn't taken to them again: only a late answer to it is looked for. Then, if only one request has been made and no decision of the user's stopped the asking, run 4's test again against the PR's head: code changed after the review gets the second request then, so it isn't merged unseen. After the second request, later code changes aren't reviewed by Qodo; the Delivery and review section names them.

### The rest of the review

- After each push, check the PR about 10 minutes later, then again 30 minutes after that if nothing changed. Look for CI results and comments, and for Qodo's answer while a request is open.
- Fix each finding, or answer it with the reason it stays. Each fix is a new push, which starts the checks over.
- **Keep the branch up to date with `main`.** Other tickets' PRs edit the same tables: the Features table in `docs/README.md` and the backlog table. When `main` moves on, merge it into your branch with `git fetch origin && git merge origin/main`. Don't rebase, so no force-push is needed. In a table conflict, keep both sides: every merged ticket's feature row stays, and every merged ticket's backlog row stays gone. Then run `npm run check` again and push. Do this before asking the user to merge, too.
- Before the PR is merged, fill in the doc's **Delivery and review** section:
  - which acceptance checks passed, and how
  - how many Qodo requests were made, and what each answer was: each of Qodo's results by its id and time, with its request's id (see "What's been handled")
  - what the reviews found, and what was done about each finding
  - whether anything should change in `AGENTS.md` rules, skills, or the context reviewers get

  If something should change, suggest it to the user rather than changing the rules in the same PR.
- The user merges. Don't merge it yourself.

## 5. Hand back

Tell the user the ticket, the PR link, the check and review status, and anything that needs their decision. Then, if asked to continue, go back to step 1.

If you have to stop partway, push what you have and tell the user. Leave the branch: it still holds the claim. Only the user releases a claim, by deleting the branch.
