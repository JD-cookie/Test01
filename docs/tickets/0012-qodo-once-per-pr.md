# Ask Qodo once per PR

Status: built (2026-11-30), as ticket 0012, by Claude Code (claude-opus-5-5) in a session with the user (claim `9d171532`, `claude-00cb8987`).

**Spec docs changed:** [docs/devops.md](../devops.md) (its new "Code review" section, and "The runner"), [0003-refine-ticket-skill.md](../features/0003-refine-ticket-skill.md), [0007-agent-runner.md](../features/0007-agent-runner.md), [0010-agent-pr-reviews.md](../features/0010-agent-pr-reviews.md).

From [the research on cheaper reviews](https://github.com/JD-cookie/Test01/blob/4e64c45f06332868987d91f7404ed8d150592817/docs/backlog/review-tools-research.md), item 3. It was blocked by ticket 0010, "Agent reviews of a PR on our subscriptions", which is built ([docs/features/0010-agent-pr-reviews.md](../features/0010-agent-pr-reviews.md)).

## Summary

**Today:** Qodo reviews a PR when it opens and again on every push ("Review every push", on by default). Each fix pushed for one of its findings starts another review, so the PRs with the most rounds cost the most: PR #22 was reviewed 9 times, and PR #29 (ticket 0010) about 7. Qodo is paid now, and the pace of PRs will grow as the runner takes over. Ticket 0010 added a review by our own agents before the PR opens, on the subscriptions already paid for, so most obvious problems are found before Qodo sees the PR.

**Wanted:** Qodo reviews a PR only when asked, with a `/agentic_review` comment, and the agent that builds a ticket asks once, at the end: after our agents' review is checked and its findings fixed, and CI is green. Qodo's findings get one round of fixes, and Qodo is asked one more, last time only when code outside `docs/` changed after its review, fixes or not (Q3). So a PR gets one Qodo review, or two at most, instead of one per push.

It's for the user: the same Qodo review on each PR, for a fraction of the reviews.

**What doesn't change:** every PR that changes code is still asked for a Qodo review, and every finding is still fixed or answered (`AGENTS.md`); when Qodo declines (a skip or a notice), the user decides, as today. Our agents' review (`next-ticket` step 3) and CI are as they are. Qodo's PR summary (`/agentic_describe`) stays automatic. release-please's PRs still get no review: Qodo is set to skip that App's PRs (its exclusion list, "Setup" task 3 in `docs/features/0007-agent-runner.md`), and nobody asks.

**Who builds it:** a session with the user, not the runner. Check 6 watches Qodo on this ticket's own PR and asks by hand, and the runner's agent can't use `gh` (`scripts/agent-run/build.md`). The runner could still claim it, as a free `ready` ticket, so the user doesn't run the runner between the ready PR's merge and the session's claim ("Tasks for the user").

### Out of scope

- The runner asking Qodo, and its fix rounds: ticket 0009's redesign (PR #24, held open), which builds on this. Until then, the user asks for the runner's PRs by hand (Q4).
- Reviewing Qodo's fixes with our agents again: also 0009's.
- Changing what Qodo reviews (`override_effort`, the "judged trivial" skip): the research advises against forcing a depth.
- Qodo's PR summary trigger.

## Concepts

- **Asking Qodo:** a PR comment whose text is exactly `/agentic_review`. Qodo answers it "regardless of your Code review trigger setting" ([use Qodo in PRs](https://docs.qodo.ai/code-review/use-qodo-in-prs)).
- **A request:** an issue comment on the PR, by anyone, whose body, after any leading white space, starts with the command `/agentic_review`, alone or followed by white space (options, or other text). The number of requests so far is counted from the PR itself, not remembered, so a session that resumes, or a post whose result was lost, can't ask twice:

  ```sh
  gh api --paginate "repos/JD-cookie/Test01/issues/<n>/comments?per_page=100" \
    --jq '.[] | select(.body | test("^\\s*/agentic_review(\\s|$)")) | "\(.id) \(.created_at) \(.user.login)"'
  ```

  One line per request: its comment id, time, and author. A request recorded in the Delivery and review section still counts if its comment has since been deleted or edited. A request from a login other than the user's (the builder posts through `gh` as the user) goes to the user, who decides whether it counts toward the two; the builder posts nothing until then. The builder posts at most two (the second only as "Ask once more" says). Others may post more: a third or later request is handled like any other (its window, its answer, its findings), and the builder tells the user about it and posts nothing more.
- **A request's window:** from the request's `created_at` to the next request's `created_at`, or to now for the latest. Each of Qodo's results (all by `qodo-code-review[bot]`) belongs to the request whose window it falls in, so one result never answers two requests.
- **Qodo's answer to a request:** the first of Qodo's results in its window: its issue comment whose body contains `<h3>Code Review by Qodo</h3>` and the marker `<!-- https://github.com/JD-cookie/Test01/commit/<sha> -->`, updated in the window (`updated_at`), or a skip or a notice (below) posted in it. The marker names the commit Qodo reviewed, whatever the head was when the request was made: that's "the reviewed commit", and code after it is what "Ask once more" checks. Qodo also edits its one review comment without a new review (a ticked checkbox, a dismissed finding, its "Resolved" marks), which moves `updated_at`: so the comment is a new answer only if its marker names a commit not already recorded as reviewed in the Delivery and review section, and a request recorded as answered stays answered. Its other comment, `<h3>PR Summary by Qodo</h3>`, names a commit too and isn't an answer (both as ticket 0009's design records, [docs/backlog/agent-review-rounds.md](https://github.com/JD-cookie/Test01/blob/b849d7efe8e751072a549f5b71aa09522f2d78c2/docs/backlog/agent-review-rounds.md), "Wait for the review").
- **Qodo's findings,** for one answer: its review comment's numbered findings (read whole, with their "Resolved" and "New" marks), and the inline review comments (`pulls/<n>/comments`) and review bodies (`pulls/<n>/reviews`) in the same window: `updated_at` in the window for the comments, `submitted_at` for a review (a review's `updated_at` is `null`: probed on PRs #10 and #29, 2026-11-29). Ticket 0009's design collects the same three ([docs/backlog/agent-review-rounds.md](https://github.com/JD-cookie/Test01/blob/b849d7efe8e751072a549f5b71aa09522f2d78c2/docs/backlog/agent-review-rounds.md), step 3). "No findings" means none in any of the three.
- **Overlapping requests:** a request whose window ended, because a later request came, with no answer in it, and none listed for it in the ticket doc's Delivery and review section. Either two requests were posted before Qodo answered the first, or Qodo has since replaced the first answer (it updates its one review comment in place). Either way, which findings answer which request can't be told: tell the user, with the requests' times and Qodo's comments, and post nothing until they decide (Q6).
- **What's been handled** is in the ticket doc's Delivery and review section, committed with each fix: each request, by its id, time, and author; each of Qodo's results, by its comment or review id and its time, with the reviewed commit its marker names (for an answer, and step 4 takes `r` from there), and the id of the request whose window it fell in, read from a request list fetched after the result was (so a request posted in between isn't missed), with what was done about each finding, and each decision of the user's (a skip, a notice, no answer, overlapping requests). A result not listed there isn't handled yet.
- **Ready for Qodo:** CI is done and green on the PR's head: `gh pr view <n> --json statusCheckRollup` with the `jq` filter in `next-ticket`'s step 4, which keeps each job's run still queued or in progress, or else its latest run on the head (editing the PR reruns `pr-title`, cancelling the run in progress) and reads a commit status as `COMPLETED <state>`, lists at least this repo's four jobs, `server`, `app`, `scripts` (`.github/workflows/ci.yml`), and `pr-title` (`pr-title.yml`) (an empty or partial list isn't done), and every line it prints, those four and any job the PR itself adds to a workflow (GitHub lists a workflow's jobs as soon as it starts), is `COMPLETED SUCCESS` (`gh` 2.46's `pr checks` has no `--json`; probed on PR #29, 2026-11-29). A job that hasn't reported yet means CI isn't done, and so does one still `IN_PROGRESS` or `QUEUED`; any other conclusion (`FAILURE`, `CANCELLED`, `SKIPPED`) means it isn't green; the branch is up to date with `main` (`git merge-base --is-ancestor origin/main HEAD` after `git fetch origin`), and, for a PR built with `next-ticket`, step 3's agent review is done: it exited 0 and its findings are fixed or answered, or it failed twice and the PR's body says so (step 3's rule), or it was 3 (nothing to review). For other PRs, see "Other PRs".
- **A skip or a notice:** a Qodo comment that says no review is coming: "Qodo did not complete this review — the change was judged trivial" (seen on PRs #24, #26, #27), a `<!-- qodo:billing-blocked -->` comment, or "reviews are paused" (PR #24, when the trial ended).

## Processing

### The trigger: manual, in the repo

A new file at the repo root, `.pr_agent.toml`:

```toml
# Qodo's settings for this repo. They win over the portal's ("Portal settings have the lowest
# precedence overall"). Spec: "Code review" in docs/devops.md.
[github_app]
# Run on a PR's open only the summary, not the review: a review is asked for with a
# /agentic_review comment, once per PR (next-ticket step 4).
pr_commands = ["/agentic_describe"]
# And none on a push.
handle_push_trigger = false
```

From Qodo's docs, read 2026-11-29 ([portal configuration](https://docs.qodo.ai/install-and-configure/configuration-overview/portal-configuration), [configuration reference](https://docs.qodo.ai/install-and-configure/configuration-overview/configuration-and-command-reference), [use Qodo in PRs](https://docs.qodo.ai/code-review/use-qodo-in-prs)):
- `.pr_agent.toml` at the repo root "takes precedence over any portal setting".
- `pr_commands`: "Commands run automatically when a PR is opened or updated. Remove a command to disable its trigger." The example for manual reviews is exactly `[github_app]` with `pr_commands = ["/agentic_describe"]`.
- `handle_push_trigger` (default `false`) gates `push_commands`, which run "when new commits are pushed". The portal's "Review every push" is on today; whether it maps to this key isn't stated, so the file sets it `false` explicitly.
- A `/agentic_review` comment runs a review "at any time … regardless of your Code review trigger setting".

Not stated in the docs, and so seen on real PRs: which branch's `.pr_agent.toml` Qodo reads, the PR's or `main`'s. This ticket's own PR shows it (check 6): it adds the file on its branch only. If Qodo reviews it on open, as today, it reads `main`'s; if it posts only the summary, it reads the branch's. The PR after the merge, which has the file on both, then shows the trigger works (check 7).

### In `next-ticket`

Step 4, "Take it through review", gets a new first part, **Ask Qodo once**:
Only the agent that holds the ticket's claim asks on its PR, so two sessions never ask at once on one PR.
1. **Count the requests so far** (see Concepts). None: go on to 2. One or more already (a session resumed, or someone else asked): don't post; go to 3 with each request, oldest first, whose answer or findings aren't all handled yet (see "What's been handled"), whether they came before or after the resume.
2. **When the PR is ready for Qodo,** count the requests again, right before posting, and post only if there are still none. Any there now (someone asked while CI ran) are handled as in 1, and nothing is posted; if the count fails, tell the user, and don't post. The PR's head must equal `git rev-parse HEAD` (`gh pr view <n> --json headRefOid --jq .headRefOid`). Post one comment, exactly `/agentic_review` (`gh pr comment <n> --body /agentic_review`). If the command fails, or its result is lost, don't post again: the comment may be there anyway. Tell the user, who looks at the PR; a request on the PR is then counted as in 1. Push nothing until Qodo answers, so that it reviews what was asked about (if it reviews a later commit anyway, its marker says so). Someone may post at the same moment as the read: two requests then overlap, which goes to the user.
3. **Wait for Qodo's answer to it,** checking the PR as now (10 minutes, then 30), and read Qodo's findings (see Concepts). Then:
   - **A skip or a notice:** don't ask again. Tell the user, with the comment, and wait for their answer: a PR that changes code with no Qodo review is the user's call (Q6). Write their answer in the Delivery and review section.
   - **No answer** at the 30-minute check: check once more at 60 minutes (a review can take 20). Still none (no review, no skip, no notice): tell the user, as for a notice. Don't ask again.
   - **Overlapping requests** (see Concepts): tell the user, and post nothing until they decide.
   - **A late answer,** after the user decided about no answer: handle its findings like any other's; step 5 finds it. The builder still posts nothing more (Q6): if its fixes change code, the Delivery and review section says so, and a second request is the user's call.
   - **Findings:** fix or answer each, as now, in new commits.
   - **No findings:** go on to the Delivery and review section, as now.
4. **Ask once more, only if code changed after the review,** and only after the first request: if code outside `docs/` changed since the reviewed commit, whether it fixes Qodo's findings or not (a CI fix, a later change: code Qodo hasn't seen), count the requests again (as in 1) right before posting, and ask as in 2 only if there's still just one, when the PR is ready for Qodo again; then handle the answer as in 3. If someone else has posted the second already, it's the second: handle its answer as in 3, and don't post. That's the last: never a third request. The second review's findings are fixed or answered, and their fixes aren't reviewed by Qodo again. "Code changed" leaves out what a merge of `main` brings, which was reviewed in its own PRs. The test runs at the PR's head (someone else's push is brought in first, or goes to the user), with `r` from the Delivery and review section. It compares the PR's head with what the reviewed commit would be with the same `main` in it: Git's own merge (`git merge-tree --write-tree`, Git 2.38 or later) of the reviewed commit and the newest `main` commit the head contains (`git merge-base HEAD origin/main`). Any difference outside `docs/` is code Qodo hasn't seen: a fix, a merged topic branch, code written to resolve a conflict. Where Git's own merge of the reviewed commit and `main` conflicts in a path outside `docs/`, the test asks, even when the branch's merges went cleanly or kept the branch's side: such as a conflict resolved by keeping the branch's side, or a line that `main` first changed the same way as the branch and then changed again, merged into the branch each time. That asks once more than strictly needed, the safe way: it never lets code through unseen.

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

   It exits 0 when there's code to ask about, 1 when there isn't, and 2 when the test itself failed (a fetch, a missing commit): then tell the user, and don't post. `git merge-tree` exits 1 when Git's own merge conflicts (and also for a commit it can't find, so the test checks `$r` first), and lists the conflicted paths after the tree (`--name-only`), one per line, quoting a path with special or non-ASCII characters (`"docs/caf\303\251.md"`). A conflict in any path outside `docs/` asks, without comparing trees: a conflict resolved by keeping one side can leave a tree that matches the head. A conflict only in `docs/` (most often the shared tables) is left out like any other docs change, and the rest of the tree is compared, so it doesn't spend the last request. The subshell keeps `exit` from closing the agent's shell. Probed 2026-11-30 (Git 2.53) in scratch repos, all sixteen cases of check 3 as expected. Earlier versions, from rounds 1 to 5, walked the branch's commits and merges one by one, and each round found a case they got wrong (a merge of `main`, a conflict's resolution, a topic branch, a clean merge of edits to one file); the comparison with Git's own merge covers them all at once.

5. **Before handing the PR back for the merge,** and after every later push (a CI fix, the user's comments, a merge of `main`), count the requests again (as in 1) and go through every request, oldest first, as in 3: a result not handled yet (see "What's been handled") is handled, a late answer included; a closed window with no answer is overlapping requests; and the latest request, with no answer yet, is waited for as in 3, whoever posted it. A request the user has already decided about isn't taken to them again: only a late answer to it is looked for. Then, if only one request has been made and no decision of the user's (Q6) stopped the asking, check 4 again against the PR's head: code changed after the review gets the second request then, so it isn't merged unseen. After the second request, later code changes aren't reviewed by Qodo; the Delivery and review section names them.

"The reviewed commit" is the one Qodo's answer names in its marker. The rest of step 4 stays: keeping the branch up to date, the Delivery and review section (which says how many requests were made, and what each answer was), and the user merging.

### Other PRs

- **The user's own PRs, and PRs not built with `next-ticket`:** whoever opens the PR asks once it's ready for Qodo (Q7): CI green on its head and the branch up to date with `main`. Running our agents' review first (`docs/devops.md`, "Agent reviews before a PR") is recommended, not required. The same second-and-last rule holds. `AGENTS.md`'s "Working in this repo" says so.
- **`refine-ticket`'s ready PRs** (docs only): nobody asks Qodo (Q5). Two independent agents reviewed the doc in the refinement, and Qodo skipped every one so far as "judged trivial" (#24, #26, #27). `refine-ticket`'s step 9, its last sub-step ("Take it through review"), says so; the user can still ask by hand.
- **The runner's PRs:** the user asks, when looking at one, once its CI is green (Q4), until ticket 0009 has the runner ask. `docs/devops.md`'s "The runner" and the runner's spec, `docs/features/0007-agent-runner.md` ("User-facing behavior", step 3), say so.
- **release-please's PRs:** unchanged: Qodo is set to skip that App's PRs, and nobody asks.

## Security and configuration

- **Who can trigger a review:** anyone who can comment on the PR. Qodo's docs don't say whether it limits who may trigger it by comment (the repo is public). A stranger's `/agentic_review` would cost a review, and count toward the two, so the builder tells the user about a request from any other login and posts nothing until they decide. Known gap.
- **The setting is in the repo:** a branch can change `.pr_agent.toml`, for example to turn automatic reviews back on. That costs reviews, not safety, and shows in the PR's diff. Which branch's copy Qodo reads is check 6.
- **Failure modes:** Qodo down or out of credits: a skip or a notice, and the user decides (as today). A forgotten request: the PR has no review; the Delivery section, which says how many requests were made, makes it visible. No answer by the 60-minute check: the user is told, and nobody asks again. A post whose result was lost: not retried, and the user looks; a resumed session counts what's on the PR (GitHub creates a comment before `gh` returns, so a session that starts after the old one ended sees any post it made).
- **Rules:** rule 3, the spec docs in the implementation map, each with a Changes line; `AGENTS.md`'s "PRs get a Qodo review" changes to say how. Rules 1, 2, 4, and 5 don't apply (no limits, no server, no versions, no workflow).

## Tasks for the user

1. **Don't run the runner** (`scripts/agent-run.sh`) from the ready PR's merge until the building session has claimed this ticket by name (`scripts/ticket.sh claim 0012-qodo-once-per-pr <agent>`): the runner would claim it, and can't do check 6. The builder checks the claim is the session's: after `git fetch`, `git log -1 --format=%B origin/0012-qodo-once-per-pr` ends with `Claimed-By: <the session's agent name>`.
2. **Nothing in the portal before the merge:** the trigger is in the repo (Q1).
3. **After the merge, only if check 7 shows that Qodo still reviews a PR on its own** (on open or on a push): in the Qodo portal, Workflow tab → "Code review trigger" → "Manual only", and "Review every push" off. The builder of the PR after that checks it there, with check 7's windows, and writes the result in `STATUS.md`.

## Implementation map

- `.pr_agent.toml` (new): the trigger.
- `.agents/skills/next-ticket/SKILL.md`: step 4's new first part, "Ask Qodo once".
- `AGENTS.md`: "Working in this repo", how a PR gets its Qodo review.
- `.agents/skills/refine-ticket/SKILL.md`: step 9's last sub-step, a ready PR doesn't ask Qodo. Its spec, `docs/features/0003-refine-ticket-skill.md`, says the same in a new "Its review" paragraph of step 9, with a Changes line.
- `README.md`: `.pr_agent.toml` in the list of the repo's files.
- `docs/devops.md`: a "Code review" section (our agents' review before the PR, then Qodo once, by comment, and a second, last time only when code outside `docs/` changed after the review, fixes or not; what a skip, a notice, or no answer means), and "The runner"'s "After the PR" bullet (the user asks). With a Changes line.
- `docs/features/0007-agent-runner.md`: "User-facing behavior", step 3 ("Take it through Qodo's review as for any PR") says the user asks, once its CI is green, until 0009. With a Changes line.
- `docs/features/0010-agent-pr-reviews.md`: its "What it doesn't do" line, "Qodo still reviews every PR", says Qodo is asked once, after this review. With a Changes line.

## Acceptance checks

1. **The file:** `.pr_agent.toml` at the repo root is valid TOML with the two keys: `python3 -c 'import tomllib; c = tomllib.load(open(".pr_agent.toml", "rb"))["github_app"]; assert c == {"pr_commands": ["/agentic_describe"], "handle_push_trigger": False}, c'` exits 0, in the PR's body.
2. **The skill and the docs say it:** `grep -c` in the PR's body shows each of these: `next-ticket`'s step 4 has "Ask Qodo once", the request-count command, `gh pr comment <n> --body /agentic_review`, the marker `<!-- https://github.com/JD-cookie/Test01/commit/`, and the `git merge-tree --write-tree` test; `refine-ticket`'s step 9 says a ready PR doesn't ask Qodo; `AGENTS.md`, `docs/devops.md`, and the 0003, 0007, and 0010 specs each mention `/agentic_review`. (Skill text can't run on its own; checks 6 and 7 are its runs on real PRs.)
3. **The second-and-last test:** in a scratch repo, the test of "Ask once more" exits 1 after a clean merge of a `main` that adds a script plus a fix to `docs/x.md`, 0 after a further fix to a file outside `docs/`, 0 after a merge whose conflict in a script was resolved with new text, 0 after the same merge resolved by keeping the branch's side (the safe way), 0 after a clean merge of a topic branch (not on `main`) that adds a script, 1 after the same topic once it's on `main`, 1 after a merged topic branch that changes only `docs/`, 1 after a clean merge of a `main` that edited other lines of a script the branch changed, 0 after a clean merge in which the merge commit itself adds code, 0 after two clean merges of a `main` that first made the branch's own change to a line and then changed it again (the safe way), 0 after a merge of a `main` that deleted a script the branch changed, resolved by keeping the script (a conflict), 1 after a merge whose only conflict is in `docs/` (resolved) while `main` adds a script, 0 after the same merge with code slipped into its resolution, 0 after a merge with conflicts in `docs/` and in a script at once, 1 after a merge whose only conflicts are in `docs/café.md` and `docs/q"x.md` (quoted paths), and 2 with a reviewed sha that doesn't exist. The commands and the exits go in the PR's body.
4. **The request count and the marker:** the count command prints nothing on PR #29 (no `/agentic_review` comment) and one line on PR #24, the user's one request, with its id, time, and author (`7209981198 2026-11-27T04:39:06Z JD-cookie`; probed 2026-11-29, and with the id 2026-11-30). PR #29's "Code Review by Qodo" comment holds the marker `<!-- https://github.com/JD-cookie/Test01/commit/7db2c6c… -->` for its last head (probed). Read-only `gh api` calls, in the PR's body.
5. **This PR, CI:** `npm run check` passes and every CI job is green.
6. **This PR, Qodo:** the file is on its branch only. The builder doesn't ask at first, and records what Qodo does, with comment ids and times, in the ticket doc's Delivery and review section. If anyone posts a request before the 30-minute check, the observation is inconclusive: say so there, and handle the request by the new step 4.
   - **A review (or a skip) without a request,** before the 30-minute check: Qodo read `main`'s copy (which has no file, so the portal's automatic trigger ran). Handle it as today. The post-merge PR (check 7) is then the first real test of the file.
   - **Only a "PR Summary by Qodo" at the 30-minute check:** most likely the branch's copy turned the review off, but a slow review looks the same. The builder then asks once, by the new step 4. Which copy was read can't be settled on this PR, since a late automatic review and the request's answer look alike: check 7, with its separate windows, settles whether the trigger works.
   - **Nothing from Qodo at all** at the 30-minute check, not even the summary: tell the user, with the PR's comments, before going on (the summary is automatic either way, so its absence means Qodo isn't running on the repo).
7. **The next PR, after this one merges** (built with `next-ticket`, or the user's), recorded in its own ticket doc or in `STATUS.md`, in separate windows so a late automatic review can't pass for an answer. Qodo shows it's working with a "Qodo is busy working" comment, deleted when it's done, and a review can take 20 minutes (PR #29's review of 7db2c6c, pushed 05:39:58Z, updated its comment at 06:00:29Z), so each window is 45 minutes, checked at 10, 30, and 45: after it opens, Qodo's summary, and no review, skip, or "busy working"; after a push made before the request, no review, skip, or "busy working"; then one request, which brings one answer, whose marker names the head it was made on (no push between). A review, a skip, or a "busy working" in either of the first two windows means the automatic trigger still runs, whatever comes after, if the window had no request in it (the count command's times); a window with a request is inconclusive, and that window is observed again on the PR after. Each result that differs gets a line in `STATUS.md` and goes to the user: a review on open or on a push is fixed by the portal task above, then checked again on the PR after; no answer to the request, or no summary, is a finding for the user, with the comments, and no portal change.

## Readiness review

Refined 2026-11-29 and 2026-11-30 by Claude Code (claude-opus-5-5), in 8 review rounds: the skill stops after 5 with blocking findings, and the user chose rounds 6 to 8, then approval with round 8's fixes unreviewed.

- **Goal, restated:** Qodo reviews every push today, so the PRs with the most fix rounds cost the most. Turn its automatic review off in the repo, and have whoever opens a PR ask for one review with a `/agentic_review` comment once it's ready (our agents' review done, CI green), with one more, last request only when code changed after the review.
- **Is it needed:** not built: no `.pr_agent.toml` and no `/agentic_review` anywhere in the repo, the skills, or the scripts (`grep -rn`). Overlaps: ticket 0009's redesign (PR #24, held open) builds on it; it doesn't repeat it. Not dropped before (the backlog's history). Its blocker, 0010, is built.
- **Definition of Ready:** 1 pass (today's and the wanted behavior, and what doesn't change). 2 pass. 3 pass (out-of-scope list; the runner's part is 0009's). 4 pass (one config file, two skill steps, docs). 5 pass after rounds 1 to 8 (the exact file, comment, count command, marker, CI predicate, request windows, and test). 6 pass (no task before the merge; the portal fallback, with when and how it's checked). 7 pass after round 1 (checks 1 to 7, the last two on real PRs). 8 pass (rule 3). 9 pass (who can ask, failures, known gaps). 10 pass: Q1 to Q7 answered on 2026-11-29, Q3 again on 2026-11-30.
- **Questions and answers** (2026-11-29, the user's "Yes" to each recommendation): Q1 the trigger in `.pr_agent.toml` → yes. Q2 ask when ready for Qodo → yes. Q3 one more, last request only after code fixes → yes; restated on 2026-11-30 after round 4 (any code change after the review, fixes or not) → yes. Q4 the runner's PRs asked for by the user, by hand, until 0009 → yes. Q5 ready PRs don't ask → yes. Q6 a skip or a notice goes to the user → yes. Q7 other PRs, whoever opens it asks → yes.
- **Review round 1:** Codex (gpt-6.2-sol) and opencode (ollama-cloud/deepseek-v4-pro).
  - Restatements: both match.
  - Codex 1 (blocking): "ready for Qodo" required our agents' review, which `next-ticket` lets fail twice and the runner skips. Done: fixed, the readiness rule per kind of PR (Concepts, "Other PRs").
  - Codex 2 (blocking): "the reviewed head" was the head when asked, and a stale review or skip could pass for an answer. Evidence: [docs/backlog/agent-review-rounds.md](https://github.com/JD-cookie/Test01/blob/b849d7efe8e751072a549f5b71aa09522f2d78c2/docs/backlog/agent-review-rounds.md) ("Wait for the review"). Done: fixed, Qodo's answer is its review comment with the commit marker, updated after the request; no push while waiting; a review of another commit counts as the answer.
  - Codex 3 (blocking): a resumed session could ask twice. Done: fixed, the requests are counted from the PR (probed on #24 and #29), before posting and after a failed post.
  - Codex 4 and opencode 1 (blocking): the `git diff` test counted a merge of `main` as a fix. Done: fixed, `git log --first-parent --no-merges` over the branch's own commits (probed: the old test said ask, the new one doesn't).
  - Codex 5 (blocking, needs a run) and opencode 3 (minor): check 6 assumed Qodo reads `main`'s file. Done: fixed, this ticket's own PR shows which copy Qodo reads, with what to do in each case (check 6). The run is the build's.
  - Codex 6 (blocking): the post-merge check couldn't answer its own questions. Done: fixed, check 7 checks what's observable (summary, no review on open or push, one answer naming the head), and the question of which copy is read moved to check 6.
  - Codex 7 (blocking): only one failed observation had a disposition. Done: fixed, each one has (check 7 and "Tasks for the user").
  - Codex 8 (blocking): the runner's spec was missing from the map, and release-please's exemption was described as a skip of every bot. Evidence: `docs/features/0007-agent-runner.md:45`, `:192`. Done: fixed, both.
  - Codex 9 (blocking): the skill's check was by reading, with no scenarios. Done: answered in part: skill text can't run on its own, and the highest entry point is a real PR (checks 6 and 7, as `refine-ticket`'s own checks use the PR as evidence); check 2 is now `grep -c` of the exact strings, in the PR's body.
  - opencode 2 (blocking): the core mechanism was checked only after the merge. Done: fixed, by check 6 on this PR.
  - opencode 4 (minor): "every PR still gets a review" contradicted the skip path. Done: fixed, "is asked for".
  - opencode 5 (minor): "by reading". Done: fixed, as Codex 9.
  - opencode 6 (minor): "step 9.8" isn't a step name. Done: fixed, "step 9's last sub-step".
  - Dropped: 0.

- **Review round 2:** Codex (gpt-6.2-sol) and opencode (ollama-cloud/deepseek-v4-pro), blocking findings only.
  - Restatements: both match.
  - opencode: no blocking findings, with a list of what it checked; three borderline points it judged minor (other CI conclusions, check 6's reading, a manual review's marker), covered by the fixes below and by checks 6 and 7.
  - Codex 1 (blocking): "ready" passed with only `pr-title` reported. Evidence: `docs/devops.md`'s CI table. Done: fixed, all four jobs `COMPLETED SUCCESS`, with `gh pr view --json statusCheckRollup` (probed on #29: `gh` 2.46's `pr checks` has no `--json`).
  - Codex 2 (blocking): a resumed session couldn't tell which head a request was for, or which findings were handled. Done: fixed, the answer's marker names the reviewed commit, and the Delivery section, committed with each fix, says what was handled.
  - Codex 3 (blocking): a post still in flight, or two sessions, could ask twice. Done: fixed, only the claim's holder asks, and an uncertain post waits a minute and recounts, or goes to the user.
  - Codex 4 (blocking): an unrelated code commit after the review triggers the second request. Done: answered: any code change after the review is code Qodo hasn't seen, which is what the second request is for; the rule's wording says so.
  - Codex 5 (blocking): findings were read from the review comment only. Evidence: [docs/backlog/agent-review-rounds.md](https://github.com/JD-cookie/Test01/blob/b849d7efe8e751072a549f5b71aa09522f2d78c2/docs/backlog/agent-review-rounds.md) step 3. Done: fixed, "Qodo's findings" includes inline comments and review bodies.
  - Codex 6 (blocking): check 6 couldn't tell a slow review from the branch's copy. Done: fixed, check 6 records what's observed, with a disposition for each case, and what later evidence settles it.
  - Codex 7 (blocking): 0009's row didn't wait for this ticket, and its held design waits for a review after each push. Evidence: [docs/backlog/agent-review-rounds.md](https://github.com/JD-cookie/Test01/blob/b849d7efe8e751072a549f5b71aa09522f2d78c2/docs/backlog/agent-review-rounds.md) ("Wait for the review"). Done: fixed, its row is blocked by this ticket and says it's to be redesigned first.
  - Dropped: 0.

- **Review round 3:** Codex (gpt-6.2-sol) and opencode (ollama-cloud/deepseek-v4-pro), blocking findings only.
  - Restatements: both match.
  - Codex 1 (blocking): a resumed session skipped the user's decision on a skip or a notice. Done: fixed, a resumed session goes through the same step 3, and the user's decision is written in the Delivery section.
  - Codex 2 (blocking): the recount after an uncertain post could still post twice. Done: fixed, an uncertain post isn't retried: the user looks at the PR.
  - Codex 3 (blocking): a code push after the first review could merge with the second request unused. Done: fixed, step 5 checks again after every later push, before the PR goes back for the merge.
  - Codex 4 and opencode 2 (blocking): `--no-merges` dropped code written to resolve a merge conflict. Done: fixed, each first-parent merge's combined diff (`git diff-tree --cc`) counts too (probed: a conflict resolved with new text says ask; one resolved by keeping the branch's side doesn't), with check 3's cases.
  - Codex 5 (blocking): a late automatic review could pass for the request's answer. Done: fixed, check 7 observes in separate 30-minute windows before the request, and check 6 no longer concludes which copy was read.
  - Codex 6 (blocking): the runner could claim this ticket and can't do check 6. Evidence: `scripts/agent-run/build.md:5`. Done: fixed, "Who builds it" and a task for the user, as for tickets 0010 and 0011.
  - Codex 7 (blocking, needs a run): a review's `updated_at` might be null. Probed: Qodo's reviews on #10 and #29 have `submitted_at` and `updated_at: null`. Done: fixed, the field per endpoint.
  - opencode 1 (blocking): "ready" didn't require all four jobs to be listed. Done: fixed, exactly the four names, each `COMPLETED SUCCESS`.
  - Dropped: 0.

- **Review round 4:** Codex (gpt-6.2-sol) and opencode (ollama-cloud/deepseek-v4-pro), blocking findings only.
  - Restatements: both match.
  - opencode: no blocking findings, with a list of what it checked; two borderline points judged minor (a short sha in a marker, a duplicated job name in the rollup).
  - Codex 1 (blocking): check 7 couldn't tie a review to the request. Evidence: PR #29's review of 7db2c6c came 20 minutes after the push. Done: fixed, 45-minute windows checked at 10, 30, and 45, with Qodo's "busy working" comment as the sign of a review starting; and the wait for an answer checks once more at 60 minutes.
  - Codex 2 (blocking): "exactly four jobs" would block a PR that adds one, such as the planned `server-image` job ([docs/backlog/server-container-image.md](https://github.com/JD-cookie/Test01/blob/f81ed11dd91dc28b27fd8133c7722c991a3b22b9/docs/backlog/server-container-image.md)). Done: fixed, at least the four, and every listed job green.
  - Codex 3 (blocking): a merge of a topic branch that isn't on `main` brought code the test didn't see. Done: fixed, such a merge always counts (probed: a topic-branch merge says ask; the same merge once the topic is on `main` doesn't), with a case in check 3.
  - Codex 4 (blocking): a restart could post again after an uncertain post. Done: answered: GitHub creates the comment before `gh` returns, and a resumed session starts after the old one ended, so its count sees any post the old one made; written in "Failure modes".
  - Codex 5 (blocking): someone else's second request could lead to a third. Done: fixed, a recount right before every post, and someone else's second request is the second.
  - Codex 6 (blocking): the procedure asks again after any code change, while Q3's answer says after code fixes. Done: asked the user, who chose any code change after the review (Q3, restated, 2026-11-30); the procedure already said so.
  - Dropped: 0.

- **Review round 5:** Codex (gpt-6.2-sol) and opencode (ollama-cloud/deepseek-v4-pro), blocking findings only.
  - Restatements: both match.
  - Codex 1 and opencode 1, 2 (blocking): the implementation map and the backlog row still said "only after code fixes". Done: fixed, both say any code change after the review.
  - Codex 2 (blocking): a merged topic branch that changes only `docs/` said ask. Done: fixed, by the new test below.
  - Codex 3 (blocking, needs a run): a clean merge of `main` that edited other lines of a file the branch changed said ask. Probed: `diff-tree --cc` lists the file. Done: fixed, by the new test below.
  - After the round, with the user (2026-11-30): five rounds had blocking findings, so the user chose how to go on: simplify the test, then one more round. The test now compares the head with Git's own merge of the reviewed commit and the `main` the head contains, instead of walking commits and merges (probed: all ten cases of check 3; a conflict resolved by keeping the branch's side now asks, the safe way).
  - Codex 4 (blocking): a resumed session could skip the first review's findings when a second request was already posted. Done: fixed, every request whose answer isn't accounted for is handled, oldest first, and findings that can't be read back go to the user.
  - Codex 5 (blocking): a skip in the windows before the request wasn't a failure of check 7. Done: fixed, a review, a skip, or a "busy working" there all mean the automatic trigger still runs.
  - Dropped: 0.

- **Review round 6:** Codex (gpt-6.2-sol) and opencode (ollama-cloud/deepseek-v4-pro), blocking findings only, on the new test.
  - Restatements: both match.
  - opencode: checked the new test against check 3's cases and found it consistent; no other blocking findings.
  - Codex 1 (blocking, needs a run): two clean merges of `main`, the first bringing the branch's own change to a line and the second changing it again, make the test ask though the branch added no code. Probed: confirmed (exit 0). Done: answered: it asks once more than needed, never less, the same safe way as a conflict that keeps the branch's side; written in step 4, with a case in check 3.
  - Codex 2 and opencode 1 (blocking): check 2 still looked for the old `git log` test. Done: fixed, the `merge-tree` test.
  - Codex 3 (blocking): on resume, one review comment updated after both requests could pass for both answers. Done: fixed, one review answers one request, the latest before it; a first answer that's been replaced goes to the user.
  - Codex 4 (blocking): the first post used a count taken before CI finished. Done: fixed, a recount right before the first post too.
  - Codex 5 (blocking): step 5 checked again only while one request had been made, so a second posted by someone else wasn't handled. Done: fixed, step 5 handles every unaccounted answer first, then decides on a second request.
  - Dropped: 0.

- **Review round 7:** Codex (gpt-6.2-sol) and opencode (ollama-cloud/deepseek-v4-pro), blocking findings only, at the user's request after round 6.
  - Restatements: both match.
  - opencode: no blocking findings, with a list of what it checked (counting, answer matching, the test, the code it names); one borderline point judged minor (a skip's window), fixed below.
  - Codex 1 (blocking): step 2 could post with two requests already there, and a request posted at the same moment as the read wasn't handled. Done: fixed, step 2 posts only when there are none, and two requests at once are overlapping requests, which go to the user.
  - Codex 2 (blocking): a first answer that came after a second request passed for the second's. Done: fixed, each request has a window up to the next request, and a request whose window has no answer goes to the user ("Overlapping requests").
  - Codex 3 (blocking): skips, inline comments, and review bodies weren't bounded by the next request. Done: fixed, every result is matched by the same window.
  - Codex 4 (blocking): the answer needed "the head the request was made on", which a request by someone else doesn't record. Done: fixed, no head is needed: the marker names the reviewed commit.
  - Codex 5 (blocking): a review that came after the user decided about no answer could go unhandled. Done: fixed, the Delivery section lists each of Qodo's results by id and time, and step 5 runs before every handback, push or not.
  - Codex 6 (blocking, needs a run): a modify/delete conflict resolved by keeping the file left a tree equal to the head, so the test said don't ask. Probed: confirmed (exit 1). Done: fixed, a conflict asks, from `merge-tree`'s exit status; the commit is checked first, since `merge-tree` exits 1 for a missing one too (probed); twelve cases in check 3.
  - Dropped: 0.

- **Review round 8:** Codex (gpt-6.2-sol) and opencode (ollama-cloud/deepseek-v4-pro), blocking findings only. The user's stop rule (2026-11-30): approval next, unless it finds code merging unseen by Qodo or a request spent without anyone noticing.
  - Restatements: both match.
  - opencode: no blocking findings, with a list of what it checked; two minor points (Q1 named check 5 for check 7; check 7 still said "naming the head"). Done: fixed, both.
  - Codex 1 (blocking): step 5 handled only results, so a request with no answer yet (the user's second) could be handed back unwaited. Done: fixed, step 5 goes through every request, waits for an open one, and treats a closed empty window as overlapping. Against the stop rule: the request was the user's own, and the user merges, so it wasn't unnoticed; fixed anyway.
  - Codex 2 (blocking): a request posted between the count and the read could get a result recorded against the wrong request. Done: fixed, the count prints each request's id, and a result is recorded with its request's id, from a list read after the result.
  - Codex 3 (blocking): after the user's decision about no answer, step 5 could still post the second request, against Q6. Done: fixed, the builder posts nothing more after such a decision; a late answer's findings are still handled.
  - Codex 4 (blocking): no path for a third request (by someone else). Done: fixed, handled like any other, and the builder tells the user and posts nothing more.
  - Codex 5 (blocking): a request during check 6's or 7's observation would be misread. Done: fixed, such a window is inconclusive and observed again.
  - Dropped: 0.
  - Then: none of the findings showed code merging unseen or a request spent unnoticed, so by the user's rule the refinement went to approval with round 8's fixes unreviewed.
- **Approved by the user:** 2026-11-30

## Decisions made for this ticket

All answered by the user on 2026-11-29 ("Yes" to the recommended answers):
- **The trigger is in the repo** (Q1): `.pr_agent.toml`, versioned and reviewed in a PR, and above the portal in Qodo's precedence. No portal task, unless check 7 shows it isn't enough.
- **Ask when the PR is ready for Qodo** (Q2): our agents' findings handled, the branch up to date with `main`, and CI green on its head. So Qodo reviews what will merge.
- **One more, last review only when code changed after the review** (Q3, restated and answered on 2026-11-30): if code outside `docs/` changed since the reviewed commit, whether it fixes Qodo's findings or not (a CI fix, a change the user asked for), ask once more; never a third. A merge of `main` doesn't count. On PR #29, Qodo's second review found a high-severity bug in a fix; docs-only changes aren't worth a review. Limiting it to fixes would need someone to sort commits into fixes and not, and would let other code merge unseen while a request is left.
- **The runner's PRs are asked for by hand** (Q4), by the user, until ticket 0009 has the runner ask: that would need code, and Qodo's docs don't say whether it answers a bot's comment.
- **`refine-ticket`'s ready PRs don't ask Qodo** (Q5): they're docs-only, already reviewed by two agents, and Qodo has skipped every one as trivial.
- **A skip, a notice, or no answer goes to the user** (Q6), who decides; the agent doesn't ask again. This writes down the user's standing instruction.
- **Other PRs follow the same rule** (Q7): whoever opens the PR asks when it's ready, as `AGENTS.md` will say.

## Delivery and review

Built 2026-11-30 on the branch `0012-qodo-once-per-pr`, by Claude Code (claude-opus-5-5), in a session with the user. The claim was made by name, and `origin`'s claim commit ends with `Claimed-By: claude-00cb8987` (task 1).

**Changed from the version marked ready,** from our agents' review (below), decided in the build and written into the sections above:
- A request is a comment that starts with `/agentic_review`, alone or followed by white space, not only one whose whole body is the command: one with options or text after it costs a review too. The count also prints each request's author, and a request recorded in this section still counts if its comment was deleted or edited.
- A request from a login other than the user's goes to the user, who decides whether it counts toward the two.
- Qodo's review comment is a new answer only if its marker names a commit not already recorded as reviewed: Qodo edits the comment for a ticked checkbox, a dismissed finding, or its "Resolved" marks, which moves `updated_at` without a new review. This section records each answer's reviewed commit, and step 4 takes `r` from here.
- "Ready for Qodo" keeps each job's latest run on the head, keyed by workflow and job (`pr-title` reruns when the PR is edited, and `cancel-in-progress: true` cancels the run in progress), and reads a commit status as `COMPLETED <state>`.
- The test of "Ask once more" runs at the PR's head (someone else's push is brought in with `--ff-only` first, or goes to the user), and a conflict only in `docs/` no longer asks: the shared tables conflict often, and that would spend the last request on no code. A conflict in any other path still asks. Three new cases in check 3.
- Step 5 doesn't take a request the user already decided about to them again.
- The runner's PRs, in `docs/devops.md` and the runner's spec: ask once CI is green *and* the branch is up to date with `main`.

**The agents' review** (`main`'s `scripts/agent-review.sh`, exit 0, on 2eed48a): all five finished. Codex (gpt-6.2-sol) 5 findings, Claude Code 9, opencode glm-5.3 2, kimi-k3.1-pro 2, deepseek-v4-pro 1. Each was checked against the files, with a probe where it needed a run; all were kept and fixed:
- **An edit of an old review passes for a new answer** (Codex 1, Claude 5): fixed, as above.
- **Requests with options aren't counted** (Codex 2, Claude 4): fixed; the new filter probed on `"  /agentic_review --x"` (counted), `/agentic_reviewx` and `see /agentic_review` (not counted), and on PRs #24 and #29 (same results as before, plus the author).
- **A docs-only conflict spends the last request** (Codex 3): fixed; check 3's cases M and N.
- **A deleted request comment is undercounted** (Codex 4, kimi 2): fixed, recorded requests count.
- **Step 5 asked the user again about a decided request** (Codex 5): fixed.
- **Steps 4 and 5 tested the local `HEAD`, not the PR's** (Claude 1): fixed, the head check before the test.
- **A cancelled `pr-title` rerun, or a commit status, blocks "ready" for good** (Claude 2, 3): fixed; the new filter probed on PR #29 (the four jobs, `COMPLETED SUCCESS`) and on a sample with a cancelled run followed by a successful one (the successful one counts) and a pending status (`COMPLETED PENDING`, not green). Whether GitHub's rollup lists both runs wasn't seen on a real PR.
- **The record lacked the reviewed commit** (Claude 6): fixed, as above.
- **The runner's PRs lacked "up to date with `main`"** (Claude 7): fixed in `docs/devops.md` and `0007-agent-runner.md`.
- **"step 7" in `refine-ticket`'s sub-step 8 read as sub-step 7** (Claude 8): fixed, it names "Get an independent review".
- **The research link's permalink used `main`'s tip** (Claude 9): fixed, the newest commit that has the file (`4e64c45`), by the "Stable links" rule.
- **"No review naming the head"** in step 3 contradicted the answer's definition (glm 1): fixed, "no review".
- **"The first free `ready` ticket"** was wrong, 0004 comes first (glm 2): fixed, "a free `ready` ticket".
- **A stranger can spend both requests** (kimi 1): fixed, a request from another login goes to the user.
- **Backlog paths in this doc weren't permalinks** (deepseek 1): fixed, both design docs.

**Check 6, Qodo on this PR** (#31, opened 2026-11-30T22:12:04Z with `.pr_agent.toml` on its branch only; no request posted, and the request count printed nothing):
- 22:12:19Z: "Qodo is busy working" (comment 7293513645, deleted once the review was posted).
- 22:12:40Z: "PR Summary by Qodo" (comment 7293522672).
- 22:14:23Z: "Code Review by Qodo" (comment 7293566720), marker `f169289b4021308b5bd7ec8227b0f0df2b4a088e`, the head; with inline comment 4746268041 and review 6121544485 (22:14:24Z). No request on the PR: an automatic review.

So Qodo read `main`'s copy (no file there), not the branch's, and the portal's automatic trigger ran: the first case of check 6. The PR is handled as before this ticket (a review on each push), and the PR after this one merges is the first real test of the file (check 7).

**Qodo's review of f169289:** 2 bugs and 1 skill insight, all fixed:
- **Queued checks look green** (bug): a rerun still queued has no `startedAt`, so `max_by` picked the older successful run. Fixed: a run still queued or in progress wins over a job's finished runs. Probed: a successful `pr-title` with a queued rerun prints `PR title/pr-title QUEUED`, a cancelled run followed by a successful one prints the success, and PR #29 still prints its four jobs green.
- **Docs conflicts consume the last review** (bug): `merge-tree --name-only` quotes a path with special or non-ASCII characters (probed: `"docs/caf\303\251.md"`, `"docs/q\"x.md"`), so `^docs/` didn't match and a docs-only conflict asked. Fixed: the pattern is `^"?docs/`; a quoted path's opening `"docs/` means the path is under `docs/`, and quoting keeps one path per line. Check 3's case P.
- **The index row lacks its PR number** (skill insight): it's added once the PR is open, as `next-ticket` says; added now, #31.

Qodo's re-review, automatic on the push of b1fd6e7 (comment 7293566720 updated 22:21:47Z, marker `b1fd6e7caaabc8da1d8f7356c43886acda867d1f`): all three marked resolved, no new findings. On the same head, the CI rollup listed `PR title/pr-title COMPLETED CANCELLED` (started 22:21:36Z) beside `PR title/pr-title IN_PROGRESS` (22:21:51Z), after an edit of the PR's body: GitHub's rollup does list both runs, as the agents' review said (Claude 2), so keeping each job's latest or unfinished run is needed.

**Requests on this PR:** none; every Qodo review here was automatic (check 6).

**Rules, skills, and reviewers' context:** nothing to change in the rules. One suggestion for the user: after the merge, check 7 runs on the next PR, and if Qodo still reviews on open or on a push, the portal fallback ("Tasks for the user", task 3) applies.
