# Ask Qodo once per PR

Status: **designed**. When the user marks it `ready`, it gets a number and this doc is renamed `NNNN-qodo-once-per-pr.md`. In the PR that builds it, it moves to `docs/tickets/` (ticket 0006's layout).

From [the research on cheaper reviews](review-tools-research.md), item 3. It was blocked by ticket 0010, "Agent reviews of a PR on our subscriptions", which is built ([docs/features/0010-agent-pr-reviews.md](../features/0010-agent-pr-reviews.md)).

## Summary

**Today:** Qodo reviews a PR when it opens and again on every push ("Review every push", on by default). Each fix pushed for one of its findings starts another review, so the PRs with the most rounds cost the most: PR #22 was reviewed 9 times, and PR #29 (ticket 0010) about 7. Qodo is paid now, and the pace of PRs will grow as the runner takes over. Ticket 0010 added a review by our own agents before the PR opens, on the subscriptions already paid for, so most obvious problems are found before Qodo sees the PR.

**Wanted:** Qodo reviews a PR only when asked, with a `/agentic_review` comment, and the agent that builds a ticket asks once, at the end: after our agents' review is checked and its findings fixed, and CI is green. Qodo's findings get one round of fixes, and Qodo is asked one more, last time only when those fixes changed code outside `docs/` (Q3). So a PR gets one Qodo review, or two at most, instead of one per push.

It's for the user: the same Qodo review on each PR, for a fraction of the reviews.

**What doesn't change:** every PR that changes code is still asked for a Qodo review, and every finding is still fixed or answered (`AGENTS.md`); when Qodo declines (a skip or a notice), the user decides, as today. Our agents' review (`next-ticket` step 3) and CI are as they are. Qodo's PR summary (`/agentic_describe`) stays automatic. release-please's PRs still get no review: Qodo is set to skip that App's PRs (its exclusion list, "Setup" task 3 in `docs/features/0007-agent-runner.md`), and nobody asks.

### Out of scope

- The runner asking Qodo, and its fix rounds: ticket 0009's redesign (PR #24, held open), which builds on this. Until then, the user asks for the runner's PRs by hand (Q4).
- Reviewing Qodo's fixes with our agents again: also 0009's.
- Changing what Qodo reviews (`override_effort`, the "judged trivial" skip): the research advises against forcing a depth.
- Qodo's PR summary trigger.

## Concepts

- **Asking Qodo:** a PR comment whose text is exactly `/agentic_review`. Qodo answers it "regardless of your Code review trigger setting" ([use Qodo in PRs](https://docs.qodo.ai/code-review/use-qodo-in-prs)).
- **A request:** an issue comment on the PR, by anyone, whose body is `/agentic_review` once leading and trailing white space is trimmed. The number of requests so far is counted from the PR itself, not remembered, so a session that resumes, or a post whose result was lost, can't ask twice:

  ```sh
  gh api --paginate "repos/JD-cookie/Test01/issues/<n>/comments?per_page=100" \
    --jq '.[] | select(.body | gsub("^\\s+|\\s+$"; "") == "/agentic_review") | .created_at'
  ```

  One line per request. A PR gets at most two (the second only as "Ask once more" says).
- **Qodo's findings,** for one answer: its review comment's numbered findings (read whole, with their "Resolved" and "New" marks), its inline review comments (`pulls/<n>/comments`), and the bodies of its reviews (`pulls/<n>/reviews`), all by `qodo-code-review[bot]` and newer than the request, as ticket 0009's design collects them (`docs/backlog/agent-review-rounds.md`, step 3). "No findings" means none in any of the three.
- **Qodo's answer to a request:** Qodo's issue comment (by `qodo-code-review[bot]`) whose body contains `<h3>Code Review by Qodo</h3>` and the marker `<!-- https://github.com/JD-cookie/Test01/commit/<sha> -->`, for the head the request was made on, and that was updated after the request (`updated_at`). That's the review, with the commit it reviewed. Its other comment, `<h3>PR Summary by Qodo</h3>`, names a commit too and isn't an answer (both as ticket 0009's design records, `docs/backlog/agent-review-rounds.md`, "Wait for the review"). A skip or a notice (below) after the request is an answer too.
- **Ready for Qodo:** CI is done and green on the PR's head: `gh pr view <n> --json headRefOid,statusCheckRollup --jq '.statusCheckRollup[] | "\(.name) \(.status) \(.conclusion)"'` lists each of this repo's four jobs, `server`, `app`, `scripts` (`.github/workflows/ci.yml`), and `pr-title` (`pr-title.yml`), and every line it prints is `COMPLETED SUCCESS` (`gh` 2.46's `pr checks` has no `--json`; probed on PR #29, 2026-11-29). A job that hasn't reported yet means CI isn't done, and so does one still `IN_PROGRESS` or `QUEUED`; any other conclusion (`FAILURE`, `CANCELLED`, `SKIPPED`) means it isn't green; the branch is up to date with `main` (`git merge-base --is-ancestor origin/main HEAD` after `git fetch origin`), and, for a PR built with `next-ticket`, step 3's agent review is done: it exited 0 and its findings are fixed or answered, or it failed twice and the PR's body says so (step 3's rule), or it was 3 (nothing to review). For other PRs, see "Other PRs".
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
1. **Count the requests so far** (see Concepts). None: go on. One or two already, as when a session resumes: don't post. Take the latest request; its answer is Qodo's review comment updated after it (or a skip or a notice after it), and the commit it reviewed is in that comment's marker, so no note of the head is needed. If there's no answer yet, go to 3 and wait. If there is, its findings are handled when the ticket doc's Delivery and review section, committed with each fix, says what was done about each; handle the rest, then go to 4.
2. **When the PR is ready for Qodo,** note its head (`gh pr view <n> --json headRefOid --jq .headRefOid`, which must equal `git rev-parse HEAD`), and post one comment, exactly `/agentic_review` (`gh pr comment <n> --body /agentic_review`). If the command fails, or its result is lost, the comment may have been posted anyway: wait a minute, count again, and post only if the count is still the same as before. If it can't be told (the count fails), tell the user, and don't post. Push nothing until Qodo answers: a push would change the head under the review.
3. **Wait for Qodo's answer to it,** checking the PR as now (10 minutes, then 30), and read Qodo's findings (see Concepts). Then:
   - **A skip or a notice:** don't ask again. Tell the user, with the comment, and wait for their answer: a PR that changes code with no Qodo review is the user's call (Q6).
   - **No answer** after the 30-minute check (no review naming the head, no skip, no notice): tell the user, as for a notice. Don't ask again.
   - **A review naming another commit than the noted head** (someone pushed anyway): it counts as the request's answer. Handle its findings; the commits after it are covered only by "Ask once more".
   - **Findings:** fix or answer each, as now, in new commits.
   - **No findings:** go on to the Delivery and review section, as now.
4. **Ask once more, only if code changed after the review,** and only after the first request: if the branch's own commits since the reviewed commit change any file outside `docs/`, whether they fix Qodo's findings or not (a CI fix, a later change: code Qodo hasn't seen), ask again as in 2, when the PR is ready for Qodo again, and handle the answer as in 3. That's the last: never a third request. The second review's findings are fixed or answered, and their fixes aren't reviewed by Qodo again. "The branch's own commits" leaves out a merge of `main` and the commits it brings, which were reviewed in their own PRs:

   ```sh
   git log --first-parent --no-merges --format= --name-only <reviewed sha>..HEAD -- . ':!docs/' | grep -q .
   ```

   It succeeds (exit 0) when there's a change to ask about. Probed 2026-11-29 in a scratch repo: after the reviewed commit, a merge of a `main` that added a script, then a fix commit to `docs/x.md`: exit 1 (don't ask; a plain `git diff <reviewed> HEAD -- . ':!docs/'` would have said ask); then a fix commit to `a.txt`: exit 0 (ask).

"The reviewed commit" is the one Qodo's answer names in its marker. The rest of step 4 stays: keeping the branch up to date, the Delivery and review section (which says how many requests were made, and what each answer was), and the user merging.

### Other PRs

- **The user's own PRs, and PRs not built with `next-ticket`:** whoever opens the PR asks once it's ready for Qodo (Q7): CI green on its head and the branch up to date with `main`. Running our agents' review first (`docs/devops.md`, "Agent reviews before a PR") is recommended, not required. The same second-and-last rule holds. `AGENTS.md`'s "Working in this repo" says so.
- **`refine-ticket`'s ready PRs** (docs only): nobody asks Qodo (Q5). Two independent agents reviewed the doc in the refinement, and Qodo skipped every one so far as "judged trivial" (#24, #26, #27). `refine-ticket`'s step 9, its last sub-step ("Take it through review"), says so; the user can still ask by hand.
- **The runner's PRs:** the user asks, when looking at one, once its CI is green (Q4), until ticket 0009 has the runner ask. `docs/devops.md`'s "The runner" and the runner's spec, `docs/features/0007-agent-runner.md` ("User-facing behavior", step 3), say so.
- **release-please's PRs:** unchanged: Qodo is set to skip that App's PRs, and nobody asks.

## Security and configuration

- **Who can trigger a review:** anyone who can comment on the PR. Qodo's docs don't say whether it limits who may trigger it by comment (the repo is public). A stranger's `/agentic_review` would cost a review, not change anything. Known gap.
- **The setting is in the repo:** a branch can change `.pr_agent.toml`, for example to turn automatic reviews back on. That costs reviews, not safety, and shows in the PR's diff. Which branch's copy Qodo reads is check 6.
- **Failure modes:** Qodo down or out of credits: a skip or a notice, and the user decides (as today). A forgotten request: the PR has no review; the Delivery section, which says how many requests were made, makes it visible. No answer after the 30-minute check: the user is told, and nobody asks again. A post whose result was lost: the count of requests, read from the PR, keeps it from being posted twice.
- **Rules:** rule 3, the spec docs in the implementation map, each with a Changes line; `AGENTS.md`'s "PRs get a Qodo review" changes to say how. Rules 1, 2, 4, and 5 don't apply (no limits, no server, no versions, no workflow).

## Tasks for the user

None before the merge: the trigger is in the repo (Q1). After it, only if check 7 shows that Qodo still reviews a PR on its own (on open or on a push): in the Qodo portal, Workflow tab → "Code review trigger" → "Manual only", and "Review every push" off. The builder of the next PR checks it there, as check 7 says, and writes the result in `STATUS.md`.

## Implementation map

- `.pr_agent.toml` (new): the trigger.
- `.agents/skills/next-ticket/SKILL.md`: step 4's new first part, "Ask Qodo once".
- `AGENTS.md`: "Working in this repo", how a PR gets its Qodo review.
- `.agents/skills/refine-ticket/SKILL.md`: step 9's last sub-step, a ready PR doesn't ask Qodo. Its spec, `docs/features/0003-refine-ticket-skill.md`, says the same, with a Changes line.
- `docs/devops.md`: a "Code review" section (our agents' review before the PR, then Qodo once, by comment, and a second, last time only after code fixes; what a skip, a notice, or no answer means), and "The runner"'s "After the PR" bullet (the user asks). With a Changes line.
- `docs/features/0007-agent-runner.md`: "User-facing behavior", step 3 ("Take it through Qodo's review as for any PR") says the user asks, once its CI is green, until 0009. With a Changes line.
- `docs/features/0010-agent-pr-reviews.md`: its "What it doesn't do" line, "Qodo still reviews every PR", says Qodo is asked once, after this review. With a Changes line.

## Acceptance checks

1. **The file:** `.pr_agent.toml` at the repo root is valid TOML with the two keys: `python3 -c 'import tomllib; c = tomllib.load(open(".pr_agent.toml", "rb"))["github_app"]; assert c == {"pr_commands": ["/agentic_describe"], "handle_push_trigger": False}, c'` exits 0, in the PR's body.
2. **The skill and the docs say it:** `grep -c` in the PR's body shows each of these: `next-ticket`'s step 4 has "Ask Qodo once", the request-count command, `gh pr comment <n> --body /agentic_review`, the marker `<!-- https://github.com/JD-cookie/Test01/commit/`, and the `git log --first-parent --no-merges` test; `refine-ticket`'s step 9 says a ready PR doesn't ask Qodo; `AGENTS.md`, `docs/devops.md`, and the 0003, 0007, and 0010 specs each mention `/agentic_review`. (Skill text can't run on its own; checks 6 and 7 are its runs on real PRs.)
3. **The second-and-last test:** in a scratch repo, the `git log --first-parent --no-merges … -- . ':!docs/' | grep -q .` test of "Ask once more" exits 1 after a merge of a `main` that adds a script plus a fix to `docs/x.md`, and 0 after a further fix to a file outside `docs/`. The commands and both exits go in the PR's body.
4. **The request count and the marker:** the count command prints nothing on PR #29 (no `/agentic_review` comment) and one line on PR #24 (the user's one request; probed 2026-11-29). PR #29's "Code Review by Qodo" comment holds the marker `<!-- https://github.com/JD-cookie/Test01/commit/7db2c6c… -->` for its last head (probed). Read-only `gh api` calls, in the PR's body.
5. **This PR, CI:** `npm run check` passes and every CI job is green.
6. **This PR, Qodo:** the file is on its branch only. The builder doesn't ask at first, and records what Qodo does, with comment ids and times, in the ticket doc's Delivery and review section:
   - **A review (or a skip) without a request,** before the 30-minute check: Qodo read `main`'s copy (which has no file, so the portal's automatic trigger ran). Handle it as today. The post-merge PR (check 7) is then the first real test of the file.
   - **Only a "PR Summary by Qodo" at the 30-minute check:** most likely the branch's copy turned the review off, but a slow review looks the same. The builder then asks once, by the new step 4, and records whether an automatic review still arrives later (by the merge): if one does, it was a slow review of `main`'s copy, and the request's answer was a second review.
   - **Nothing from Qodo at all** at the 30-minute check, not even the summary: tell the user, with the PR's comments, before going on (the summary is automatic either way, so its absence means Qodo isn't running on the repo).
7. **The next PR, after this one merges** (built with `next-ticket`, or the user's), recorded in its own ticket doc or in `STATUS.md`: opening it brings Qodo's summary and no review; a push before the request brings no review; one request brings one answer naming the head it was made on. Each result that differs gets a line in `STATUS.md` and goes to the user: a review on open or on a push is fixed by the portal task above, then checked again on the PR after; no answer to the request, or no summary, is a finding for the user, with the comments, and no portal change.

## Readiness review

Refined 2026-11-29 by Claude Code (claude-opus-5-5).

- **Goal, restated:** Qodo reviews every push today, so the PRs with the most fix rounds cost the most. Turn its automatic review off in the repo, and have whoever opens a PR ask for one review with a `/agentic_review` comment once it's ready (our agents' review done, CI green), with one more, last request only after code fixes.
- **Is it needed:** not built: no `.pr_agent.toml` and no `/agentic_review` anywhere in the repo, the skills, or the scripts (`grep -rn`). Overlaps: ticket 0009's redesign (PR #24, held open) builds on it; it doesn't repeat it. Not dropped before (the backlog's history). Its blocker, 0010, is built.
- **Definition of Ready:** 1 pass (today's and the wanted behavior, and what doesn't change). 2 pass. 3 pass (out-of-scope list; the runner's part is 0009's). 4 pass (one config file, two skill steps, docs). 5 pass after rounds 1 and 2 (the exact file, comment, count command, marker, CI predicate, and test). 6 pass (no task before the merge; the portal fallback, with when and how it's checked). 7 pass after round 1 (checks 1 to 7, the last two on real PRs). 8 pass (rule 3). 9 pass (who can ask, failures, known gaps). 10 pass: Q1 to Q7 answered on 2026-11-29.
- **Questions and answers** (2026-11-29, the user's "Yes" to each recommendation): Q1 the trigger in `.pr_agent.toml` → yes. Q2 ask when ready for Qodo → yes. Q3 one more, last request only after code fixes → yes, (b). Q4 the runner's PRs asked for by the user, by hand, until 0009 → yes. Q5 ready PRs don't ask → yes. Q6 a skip or a notice goes to the user → yes. Q7 other PRs, whoever opens it asks → yes.
- **Review round 1:** Codex (gpt-6.2-sol) and opencode (ollama-cloud/deepseek-v4-pro).
  - Restatements: both match.
  - Codex 1 (blocking): "ready for Qodo" required our agents' review, which `next-ticket` lets fail twice and the runner skips. Done: fixed, the readiness rule per kind of PR (Concepts, "Other PRs").
  - Codex 2 (blocking): "the reviewed head" was the head when asked, and a stale review or skip could pass for an answer. Evidence: `docs/backlog/agent-review-rounds.md` ("Wait for the review"). Done: fixed, Qodo's answer is its review comment with the commit marker, updated after the request; no push while waiting; a review of another commit counts as the answer.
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
  - Codex 5 (blocking): findings were read from the review comment only. Evidence: `docs/backlog/agent-review-rounds.md` step 3. Done: fixed, "Qodo's findings" includes inline comments and review bodies.
  - Codex 6 (blocking): check 6 couldn't tell a slow review from the branch's copy. Done: fixed, check 6 records what's observed, with a disposition for each case, and what later evidence settles it.
  - Codex 7 (blocking): 0009's row didn't wait for this ticket, and its held design waits for a review after each push. Evidence: `docs/backlog/agent-review-rounds.md` ("Wait for the review"). Done: fixed, its row is blocked by this ticket and says it's to be redesigned first.
  - Dropped: 0.

## Decisions made for this ticket

All answered by the user on 2026-11-29 ("Yes" to the recommended answers):
- **The trigger is in the repo** (Q1): `.pr_agent.toml`, versioned and reviewed in a PR, and above the portal in Qodo's precedence. No portal task, unless check 5 shows it isn't enough.
- **Ask when the PR is ready for Qodo** (Q2): our agents' findings handled, the branch up to date with `main`, and CI green on its head. So Qodo reviews what will merge.
- **One more, last review only after code fixes** (Q3): if the fixes for Qodo's findings change files outside `docs/`, ask once more; never a third. On PR #29, Qodo's second review found a high-severity bug in a fix; docs-only fixes aren't worth a review.
- **The runner's PRs are asked for by hand** (Q4), by the user, until ticket 0009 has the runner ask: that would need code, and Qodo's docs don't say whether it answers a bot's comment.
- **`refine-ticket`'s ready PRs don't ask Qodo** (Q5): they're docs-only, already reviewed by two agents, and Qodo has skipped every one as trivial.
- **A skip, a notice, or no answer goes to the user** (Q6), who decides; the agent doesn't ask again. This writes down the user's standing instruction.
- **Other PRs follow the same rule** (Q7): whoever opens the PR asks when it's ready, as `AGENTS.md` will say.
