# The runner asks Qodo to review its PRs

Status: built (2026-12-02), as ticket 0014, by Claude Code (claude-opus-5-5) in a session with the user (claim `a9140e23`, `claude-00cb8987`).

**Spec docs changed:** [0007-agent-runner.md](../features/0007-agent-runner.md) (the Qodo step, the records, and the review step's steps 2, 4, 5, and 10, edited in place), [docs/devops.md](../devops.md) ("The runner" and "Code review"), [docs/README.md](../README.md) (the runner's row).

This is part 3 of the runner:
1. [A runner that builds a ready ticket into a PR](../features/0007-agent-runner.md), ticket 0007: the runner, run by hand. Built.
2. [The runner reviews its PRs with our agents](0013-agent-review-rounds.md), ticket 0013: the review step. Built. **Blocks this one.**
3. **This one:** the runner asks Qodo for its review, by ticket 0012's rules.
4. [Start the runner on a timer](https://github.com/JD-cookie/Test01/blob/6930ade0db9fed03101245377fe3c79690e7bdcf/docs/backlog/agent-timer.md): blocked by all three.

Terms, records, and steps are the runner's spec's ([0007-agent-runner.md](../features/0007-agent-runner.md): "Concepts", "The runner's records", "Review step"). A request, Qodo's answer, the second request, and the test for it are ticket 0012's ("Code review" in [docs/devops.md](../devops.md), and `next-ticket` step 4, "Ask Qodo once"). This doc only adds to them, and changes the spec in place.

## Summary

Today, when a round changes nothing and CI is green, the runner comments `Ready for review by the user.` The user then merges `main` into the branch if it's behind, and asks Qodo with a `/agentic_review` comment. The runner holds its pushes while that request is pending, for up to 60 minutes, and its next round handles Qodo's findings like the owner's comments.

This part has the runner ask instead, as its App, by 0012's rules: once, when the PR is ready for Qodo, and a second, last time only if code outside `docs/` changed after Qodo's review. It records each answer in a comment of its own, since Qodo rewrites its review comment later. `Ready for review by the user.` moves to the end: it's posted once Qodo's review has been handled, or Qodo didn't review, and says which.

It's for the user, who then gets each runner PR reviewed by our agents and by Qodo without asking; and for the timer (part 4), which runs the runner with nobody at the keyboard.

What doesn't change: 0012's rules (at most two requests per PR, the second only after code outside `docs/` changed, never a third), the hold on pushes while a request is pending, how a round collects and handles Qodo's findings, the round prompts, sessions asking with `next-ticket`, and the user merges.

### Out of scope

- The timer (part 4).
- Qodo on PRs that aren't the runner's: sessions ask by `next-ticket` step 4, as before.
- Counting other logins' requests (Q5): they're logged, as today.
- Resolving or dismissing findings in Qodo's own tools (the `qodo` CLI): a round answers on the PR, as today.
- Keeping a PR up to date with `main` after `Ready for review by the user.`: as today, the user merges it as it is or merges `main` first.

## Concepts

- **Counted request:** a request (0012's: an issue comment whose body, after any leading white space, starts with `/agentic_review`, alone or followed by white space) by the repo owner or by the App, on the PR now, or named by a Qodo record (so a request deleted after it was recorded still counts, at the time its record gives). Other logins' requests aren't counted (Q5).
- **Qodo record:** a comment the runner posts once the newest counted request is no longer pending (step 2, or the hold before a push), saying what Qodo did with it, with the marker `qodo=<request id> at=<the request's created_at> head=<sha> result=<review|skip|none> answer=<comment id>`. `head` is the PR's head when the request was made (the `after` of the newest push entry in the branch's activity list at or before the request's `created_at`, as step 2 already finds it), or `null` if there's none. `answer` is Qodo's comment that answered it, or `null`. One record per request: a run that finds one for the request posts none.
- **The reviewed commit:** the `head` of a record whose `result` is `review`. It's taken from the record, never from Qodo's comment: Qodo rewrites its review comment's commit marker on every push, without a request (on PR #33, the push of b38525e at 10:02:32Z, and its review comment, 7306946128, edited at 10:02:53Z to name b38525e, with the same three findings; again at the merge, 06:48:50Z, edited 06:49:15Z), so the live marker names the newest head, not what Qodo reviewed when asked.
- **Ready for Qodo:** CI done and green on the head (step 2's rule); the head agent-reviewed, and nothing new for a round (step 4); and the branch up to date with `main` (`git merge-base --is-ancestor origin/main HEAD`, after a fetch). These are 0012's conditions, with "our agents' review done" meaning the rounds have nothing left.

## User-facing behavior

The runner's spec, "User-facing behavior", item 4 becomes:

4. When a round changes nothing and CI is green, the runner asks Qodo for its review, with a `/agentic_review` comment from `jd-cookie-agent[bot]`, once the branch is up to date with `main` (if it's behind, one more round merges `main` first). Qodo's answer is recorded in a comment (`Qodo reviewed <sha> …`, `Qodo skipped …`, or `Qodo didn't answer … within 60 minutes.`), and its findings go to the next round. If code outside `docs/` changes after Qodo's review, it asks a second, last time once the rounds are done again. Then it comments `Ready for review by the user.`, with a line on Qodo's review. If Qodo skipped, posted a notice, or didn't answer within 60 minutes, the runner doesn't ask again, and that line says so: merging without Qodo's review is the user's call. A request the user posts counts as one of the two; one from anyone else isn't counted and doesn't hold the runner. After any counted request, the runner pushes nothing until Qodo answers, for up to 60 minutes.

Item 3's round count: "the count of 5 starts again when `needs-help` is removed" becomes "… when `needs-help` is removed, and at each counted request" (Q3).

## Processing

Changes to the runner's spec, "Review step", and "The runner's records". Every other step stays as it is.

### The runner's records

Add two records to the list:
- **A Qodo record** (see "Concepts"): `qodo=<request id> at=<time> head=<sha|null> result=<review|skip|none> answer=<id|null>`. Its text, with `<request>` the request's link (`https://github.com/<owner>/<repo>/pull/<n>#issuecomment-<id>`), `<answer>` the answer's link, and `<sha>` the full sha:
  - `review`: `Qodo reviewed <sha> for the request <request>: <answer>.`
  - `skip`: `Qodo didn't review <sha> for the request <request>: it skipped or posted a notice, <answer>.` (`<sha>` is `head`, or `the PR` if `head` is `null`.)
  - `none`: `Qodo didn't answer the request <request> within 60 minutes.`
- `Ready for review by the user.` keeps its marker `ready=<sha>`, once per head commit, and gets a Qodo line (see "The Qodo step").

The App's request itself has no marker: its body is exactly `/agentic_review`, as 0012 posts it, so Qodo reads it as a plain request. The runner finds its own requests like any request, from the PR's comments.

### Steps 1 and 2: record the newest request once it settles

Every read that finds no request pending looks at the newest counted request on the PR (by `created_at`, then id), and if there is one and no Qodo record names it, posts its record before anything else. A record names its request by id, so a request is recorded once, however many reads find it; a request posted and settled during a round, after step 2's read, is recorded by the hold before the round's push.

**A recorded request is settled for good.** Step 2's pending rule (`qodo_pending`, and so the hold) treats a request that a Qodo record names as not pending, whatever Qodo's comment says now. Without that, a request recorded before a push would look pending again once Qodo rewrote its marker to the pushed head, and hold the runner until its 60 minutes ran out. That's in step 2, right after it finds no request pending (CI is waited for first, as today), and in the hold before every push (`hold_if_pending`: step 1's push, a stop's, and a round's), after it finds none pending and before the push: Qodo rewrites its review comment's marker on a push (see "Concepts"), so the answer has to be recorded before the run's own push moves it. Its `result`, from the same read that found no request pending:
1. **`skip`,** if a skip or a notice by Qodo (step 2's: a comment of its own) was created at or after the request's `created_at`: `answer` is the earliest such comment.
2. **`review`,** if Qodo's review comment, with `updated_at` at or after the request's `created_at`, has the marker naming `head` (step 2's rule for a result): `answer` is that comment. Settled or not: a request no longer pending with such a comment either settled by it, or ran out its 60 minutes while Qodo kept editing it.
3. **`none`,** otherwise (60 minutes with no result, or `head` is `null`), with `answer` `null`.

If the post fails, the run exits 1 without pushing, and the next run tries again. A request that's pending gets no record yet: step 2, or the hold, exits, as today. Only the newest counted request gets a record: an older one with none (two requests before Qodo answered the first, 0013's known gap) is still counted, and nothing else.

### Steps 4 and 10: the Qodo step replaces "post Ready"

Today, where step 4 finds no reason for a round, and where step 10 finds that the round changed nothing, the run posts `Ready for review by the user.` if CI is green. Now step 4 runs **the Qodo step** (below) there instead, when CI is green. Red CI still stops for help, as today.

Step 4 gets one more reason for a round: **the branch is behind `main` and the Qodo step would ask next.** So when no other reason holds and CI is green, step 4 runs the Qodo step's decision first (its parts 1 to 3, which post nothing), and if the decision is "ask" and `origin/main` isn't an ancestor of the head, a round runs: its step 6 merges `main`, its step 7 runs the review run on the merged head (it isn't agent-reviewed), and it pushes the merge (Q2). The next run waits for CI on that head, finds it agent-reviewed, and asks. Otherwise step 4 carries out the decision.

In step 10, when the round changed nothing and CI is green, the run logs `round N changed nothing: the next run decides` and exits, posting nothing more. A round can take an hour, and comments can come during it (Qodo adds a finding in a second pass, the owner comments): the next run's step 3 collects what came after this round's `cutoff`, and its step 4 either runs a round for it or, with nothing new, runs the Qodo step on a read that has seen everything. Red CI, and CI not done or changed during the round, stay as they are.

### Step 5: the round count starts again at each counted request

Count the `Agent round N started` comments created at or after the newest of: the newest `unlabeled` event for `needs-help`, and the time of the newest counted request (its `created_at` on the PR, or its record's `at` for one deleted since) (Q3). N is that count plus one, so the first round after a request is round 1 again. A request by another login doesn't reset it. The limit stays `ROUND_LIMIT` (5). So a PR goes at most 5 rounds before the first request, 5 after it, and 5 after the second, before it stops for help; the owner can reset it again by removing `needs-help`, as today.

### The Qodo step

1. **Settled.** The Qodo step uses step 2's read, the one step 3 collected from, plus the record step 2 posted in this run, if it posted one (as GitHub's answer to the post returned it): step 2 found no request pending, and recorded the newest counted request if it had no record. So a skip or a `none`, which starts no round, is decided on in the same run.
2. **Count** the counted requests: those on the PR by the owner or the App, plus those named by a Qodo record and no longer on the PR. Log each other login's request, as step 2 does.
3. **Decide:**
   - **None:** ask.
   - **One, whose record is `review`:** run the second-request test (below) with the record's `head`. Exit 0 (code outside `docs/` changed after the review): ask. Exit 1: ready. Exit 2 (the test failed: a fetch, or the reviewed commit isn't in the clone): stop for help, "Couldn't tell whether code changed after Qodo's review of <sha>.", with the test's output.
   - **One, whose record is `skip` or `none`:** ready (Q4). Never asked again.
   - **Two or more:** ready. Never a third request (`QODO_REQUESTS`, 2).
4. **Ask:**
   - `git fetch`. If `origin/main` isn't an ancestor of `HEAD`, that's step 4's round reason above.
   - With a new token, read the PR again: if it isn't open, is a draft, has `needs-help`, or its head isn't the clone's `HEAD`, exit: the next run decides on the PR as it is.
   - Count again, from a new read of the comments, right before posting. If the count changed (someone asked meanwhile), exit: the next run's step 2 waits for that request.
   - Post one comment, with the body exactly `/agentic_review`: `gh api -X POST repos/<owner>/<repo>/issues/<n>/comments -f body=/agentic_review`. Log `asked Qodo to review <sha>: request <id>`, and exit. If the call fails, exit 1: the next run counts the requests from the PR again, so a request that was posted anyway, and only its answer was lost, is counted, and one that wasn't is posted again.
   - The next runs hold while it's pending (step 2), record Qodo's answer, and collect its findings for a round (step 3: Qodo's review comment, updated after the cutoff). A skip or a notice isn't collected, so no round runs for it, and the next Qodo step finds the record and posts ready.
5. **Ready:** post `Ready for review by the user.`, once per head commit, as today, followed by a blank line and one Qodo line, from the newest counted request's record:
   - `review`, and the second-request test exits 1, with one request or more: `Qodo reviewed <sha> (<answer>), and the rounds since have handled its findings.`
   - `review`, with two or more requests, and the test exits 0: `Qodo's last review was of <sha> (<answer>). Code outside docs/ changed after it, and Qodo isn't asked a third time.`
   - `review`, and the test exits 2: `Qodo's last review was of <sha> (<answer>).` Here the test only picks the line: with two or more requests, step 3 decided "ready" without it, and nothing more is asked, so a failed test doesn't stop for help. With one request, step 3 already ran it, and a failure stopped there.
   - `skip`: `Qodo didn't review: it skipped or posted a notice for the request <request> (<answer>). Merging without Qodo's review is your call.`
   - `none`: `Qodo didn't answer the request <request> within 60 minutes. Merging without Qodo's review is your call.`

   A late answer, after a `none` record, is still collected by step 3 like any edit of Qodo's review comment, and handled in a round; its record stays `none`, so no second request follows it.

### The second-request test

0012's test, as `next-ticket` step 4 has it, run by the runner in its clone at the PR's head (step 0 checked it out, and the Qodo step runs only in step 4, before any merge), with `r` the record's `head`: `git cat-file -e "$r^{commit}"`, then `base=$(git merge-base HEAD origin/main)`, `git merge-tree --write-tree --no-messages --name-only "$r" "$base"` (exit 0 or 1, or the test fails), a conflict in any path outside `docs/` (quoted or not) asks, and otherwise `git diff --quiet "$tree" HEAD -- . ':!docs/'` decides: a difference asks (exit 0), none doesn't (exit 1), and any other failure is exit 2. What a merge of `main` brings doesn't count: it was reviewed in its own PRs. Git 2.38 or later, which `check` already needs for 0010's script.

## Security and configuration

- **Who can trigger it:** the runner, as the App, posts at most two requests per PR. Anyone can post a request on the public repo: other logins' requests cost the user a Qodo review, but don't hold the runner, don't reset its count, and don't count toward the two (Q5); the log names each.
- **Cost:** each request is one review from the user's Qodo account. The runner asks at most twice per PR, as 0012 allows a session.
- **Failure modes:**
  - Qodo doesn't answer (down, or busy for an hour): the request's 60 minutes run out, the record says `none`, and the PR is marked ready with that line. No request is posted again.
  - Qodo skips (a docs-only PR is "judged trivial") or posts a notice (billing, paused reviews): the record says `skip`, and the same.
  - A request post or a record post whose answer was lost: the next run counts from the PR (a request), or finds the record (a record) before posting again.
  - The second-request test can't run: stop for help, as above.
  - GitHub can't be reached: exit 1, as everywhere in the runner.
- **The project's rules:**
  - Rule 1 (count before you check): a request is the attempt, and the comment on the PR is its record: the runner counts the requests from the PR, under the run's lock, with a read right before it posts, and posts only while fewer than two are counted. Rounds are counted on GitHub before they run, as today. GitHub has no way to post a comment only if no other came first, so a request the owner posts in the seconds between the runner's last count and its post isn't seen: with none before, that makes two, and no more follow; with one before, three (see "Known gaps").
  - Rule 2: the records are PR comments, as today; no state in the process.
  - Rule 3: the runner's spec, `docs/devops.md`, and the `next-ticket` skill's note change in the same PR.
  - Rules 4 and 5: no versions, and no workflow changes.
- **No new settings.** One constant at the top of `agent-run.sh`: `QODO_REQUESTS=2`.
- **Known gaps:**
  - A user push while a request is pending makes Qodo rewrite its review comment's marker to the new head (see "Concepts"), so the answer to the request may no longer name the head it was asked about: its record can then say `none` though Qodo reviewed. The user pushing during Qodo's review is rare; the runner itself holds its pushes.
  - A request deleted before it's recorded isn't counted, and one deleted while pending is withdrawn (0013's rule). Only the owner and the App can delete them.
  - Two requests before Qodo answers the first (the owner and the App in the same moments): only the newest gets a record. Both count, so no third follows.
  - The owner's request posted in the seconds between the runner's last count and its own second request makes three requests: the runner never posts at two or more, but can't stop the owner's. The owner asking by hand while the runner works the PR is the owner's choice, and it shows on the PR.
  - Qodo's review of the first request isn't checked to name every commit since: like 0012, the test compares trees, so a fix Qodo didn't see is code outside `docs/` that changed, and asks.

## Tasks for the user

None. Qodo's "Allow GitHub bot reviews" (the runner's spec, "Setup", step 3) is already on: Qodo answered a request the App posted on PR #32 (0013's Readiness review, Q4's probe, 2026-12-01).

## Implementation map

- `scripts/agent-run.sh`: `QODO_REQUESTS`; in `JQ_LIB`, the counted requests and the Qodo record; a function that posts the record (step 2, and `hold_if_pending` before each push); the Qodo step (decide, ask, ready) where step 4 calls `post_ready` today; `finish_round`'s green, nothing-changed path exits instead of calling `post_ready`; the second-request test; `post_ready` with the Qodo line; step 5's count with the request's time.
- `scripts/test/agent-run.test.sh`: the checks below, with the gh stub's comment lists; every existing case that expects `Ready for review by the user.` (in checks 11, 13, and 14: the test's `posted 'Ready for review by the user.'` lines) gets a settled request and its record first, or now expects the request; a case where the round's own run posted it now expects it from the next run. And every existing case whose request is no longer pending now also gets its Qodo record: check 10's "a request 61 minutes old: nothing posted about Qodo" (`scripts/test/agent-run.test.sh`, the `grep -qi qodo` line) now expects the `none` record instead, and any count of the runner's comments in checks 10 to 14 counts the record too.
- `docs/features/0007-agent-runner.md`: edited in place: the status line ("parts 1, 2, and 3 of 4"), "Summary", "Out of scope", "User-facing behavior" items 3 and 4, "The runner's records", the review step's steps 2, 4, 5, and 10, a new section "The Qodo step" with the test, "Security and configuration", the acceptance checks below as 16 to 20, the existing checks 10 (the 61-minute request: the `none` record instead of "posts nothing about Qodo"), 11, 13, and 14 (where they expect `Ready for review by the user.`), step 2's "the runner neither posts about Qodo nor merges" (it now posts the record), and a Changes line.
- `docs/devops.md`: "The runner" (the review rounds, and "After `Ready for review by the user.`": the user now merges or closes; Qodo was asked) and "Code review", with a Changes line: "Who asks" (the runner asks for its own PRs, from "The runner"); "One review, or two at most" (for the runner's PRs, the reviewed commit is the one its Qodo record names, since Qodo rewrites its review comment's marker on every push; a session takes it from the ticket doc, as `next-ticket` step 4 says); "When Qodo doesn't review" (the runner says so in its Ready comment); and "Known gaps" (on the runner's PRs, another login's request isn't counted and doesn't hold the runner).
- `.agents/skills/next-ticket/SKILL.md`, step 4's note: the runner asks on its own PRs, so a session doesn't.
- `AGENTS.md`'s table: the runner's row ("… then takes the PR through review rounds with our agent reviewers, CI, and Qodo").
- `docs/README.md`: the runner's row, "parts 1 to 3 of 4".
- `docs/backlog/agent-timer.md`: its list of parts says part 3 is built. (Its row's "Blocked by" names this row's title, which leaves the backlog when this is built.)

## Acceptance checks

In `scripts/test/agent-run.test.sh`, against the gh stub and the bare `origin`, as checks 10 to 14 are, each printing `ok N` for the runner spec's check N. "Settled" is Qodo's review comment from the PR #32 fixture with its marker set to the head at the request's time, `updated_at` 11 minutes ago, and no "busy working" comment.

1. **Asking** (check 16 in the runner's spec, `ok 16`):
   - With CI green on an agent-reviewed head, nothing new, no request, and the branch up to date with `main`: a run posts exactly one comment, as the App, whose body is exactly `/agentic_review`, and posts no `Ready for review by the user.` A second run, with the request 5 minutes old and no answer, posts nothing, pushes nothing, and runs no round.
   - The same, with `origin/main` one commit ahead of the head: the run posts no request, runs a round (the log names the reason `behind main`), calls the review stub on the merged head, and pushes the merge. The next run, with CI green on the merged head, posts the request.
   - The same as the first, after a round whose agent stub changes nothing (step 10's path): the round's run posts `Agent round 1` and nothing more (no request, no Ready), and logs `changed nothing: the next run decides`; the next run posts the request. With Qodo's review comment edited during that round (a second pass with a new finding, `updated_at` after the round's `cutoff`), the next run runs a round with it instead, and posts no request and no Ready.
   - With only a request by another login (`stranger`), 5 minutes old: the run logs it, isn't held, and posts its own request.
   - With the gh stub failing the request's POST: the run exits 1; with the comment then on the PR (the post went through, its answer lost), the next run posts nothing more.
   - With an owner's request appearing between the count and the re-count (a stub hook): the run posts nothing and exits 0.
2. **Records** (check 17, `ok 17`):
   - The App's request, settled: the next run posts `Qodo reviewed <head> for the request …`, with the marker's `result` `review`, `head` the head at the request, and `answer` the review comment's id; a run after it posts no second record. The next run's round prompt has Qodo's review comment.
   - A skip comment ("judged trivial") after the request: the record says `skip`, no round runs for it, and the same run posts `Ready for review by the user.` with the skip line; no second request, even after a code change and a later round.
   - No answer, with the request 61 minutes old: the record says `none`, and the Ready line says Qodo didn't answer within 60 minutes. No second request.
   - After a `review` record of commit A, Qodo's review comment edited to name a later head B (its self-edit on push): the record still names A, and the second-request test runs with A.
   - A held push (step 1: a report whose push waited for the request), with the request then settled: the run posts the record, with `result` `review` and `head` the request's head, before it pushes (the gh stub's call log has the record's POST before the `git push`). The same for a stop's held push. The next run, with Qodo's review comment then edited to name the pushed head, isn't held: the record settled the request, and the run collects the comment and runs a round. And within one run: with no request at step 2's read, and an owner's request posted and settled while the round's agent stub runs (a stub hook), the run posts the record before the round's push.
   - The App's request deleted after its record: still counted; with one more counted request, no third is posted. Its record's `at` is the request's `created_at`, and step 5 counts rounds from it.
3. **The second request** (check 18, `ok 18`), each with one `review` record of commit A and CI green on an agent-reviewed head B, up to date with `main`:
   - B changes `scripts/x.sh` after A: the run posts a second `/agentic_review`. After its answer, its record, and a round that changes nothing, the run posts `Ready for review by the user.`, and never a third request, even after another code change (then with the "Code outside docs/ changed after it" line).
   - B changes only `docs/x.md` after A: no request; `Ready for review by the user.` with the `Qodo reviewed A` line.
   - B is A with a merge of `main`, whose commit changes `server/x.ts`: no request (a merge of `main` doesn't count).
   - A and the `main` that B contains conflict in `scripts/x.sh` (B resolved it): a second request.
   - The record's `head` missing from the clone: the run stops for help with "Couldn't tell whether code changed after Qodo's review of A."
4. **The round count** (check 19, `ok 19`): with 5 `Agent round N started` comments before the owner's request, and the request settled with a finding, the next run runs a round, numbered 1, not `needs-help`. With 5 rounds started after the request, the next run stops for help ("The review still has findings after 5 rounds."). The same 5 before a request by `stranger` stops for help.
5. **Ready** (check 20, `ok 20`): with one `review` record and nothing new, `Ready for review by the user.` is posted once per head, with the `Qodo reviewed` line, and a later run on the same head posts nothing.
6. `npm run check` exits 0 locally and in CI, and the diff updates the runner's spec (checks 16 to 20 there, and the changed 10, 11, 13, 14), `docs/devops.md`, the `next-ticket` note, `AGENTS.md`'s row, and `docs/README.md`'s row.

There's no real request in this ticket's checks: a request costs a Qodo review, the App's request was probed on PR #32 (Q4 of 0013), and the timer's real run (part 4's check 3) is the first whole run, with Qodo, on a real PR.

## Readiness review

Refined 2026-12-01/02 by Claude Code (claude-opus-5-5).

- **Goal, restated:** the runner's PRs reach the user only after both reviews, our agents' and Qodo's, without the user having to ask Qodo. Today the runner stops at "ready" after the agents' rounds, and the user asks Qodo by hand. The smallest change: when the rounds are done, the runner posts `/agentic_review` itself under 0012's rules (once, a second time only after code changed), writes down what Qodo did with each request, and posts "ready" only after that.
- **Is it needed:** not built: `scripts/agent-run.sh` posts no request (its only use of `/agentic_review` is `is_request`, which reads them), and the runner's spec, "Out of scope", says the user asks until part 3. Looked in `docs/features/`, `docs/tickets/` (0012 and 0013 leave it to this row), the backlog, and open PRs (none). No overlap: `next-ticket` step 4 asks for sessions' PRs, not the runner's; the timer (part 4) is blocked by this row. Never dropped. After the user stopped the Qodo hackathon (2026-12-01), they confirmed Qodo stays the PR reviewer, so the work is still wanted.
- **Definition of Ready:**
  1. Pass: "Summary" says the current behavior, the wanted one, who it's for, and what doesn't change.
  2. Pass: see "Is it needed".
  3. Pass: "Out of scope" lists the nearby work (the timer, other PRs, other logins' requests, Qodo's tools, keeping up with `main` after ready).
  4. Pass: one script (`scripts/agent-run.sh`), its test, and docs; one area (dev tooling), one behavior change.
  5. Pass: every comment's exact text, the record's fields, the constant, the steps changed, and the test; the files named exist, and the blocking item (0013) is built.
  6. Pass: no task for the user; the one setting it relies on (Qodo's bot reviews) was shown on in Q4's probe.
  7. Pass: five scripted checks with their setups, outcomes, and the test file that runs them; the real run is part 4's check 3, and why.
  8. Pass: rule 1 (requests counted from the PR, under the lock, right before posting), rule 2 (records on GitHub), rule 3 (the docs listed in the map); rules 4 and 5 don't apply.
  9. Pass: who can trigger it, Qodo down or skipping, lost posts, the test failing, and the known gaps.
  10. Pass: Q1 to Q6 answered (below).
- **Questions and answers** (2026-12-02, the user's "yes to all"): Q1, ready after Qodo → yes; Q2, behind `main` → one more round, then ask → yes; Q3, the round count starts again at each counted request → yes; Q4, no Qodo review → ready with a line, no `needs-help` → yes; Q5, other logins' requests not counted → yes; Q6, a Qodo record per request → yes. Before them (2026-12-01): Qodo stays the reviewer, and 0004 keeps waiting for the timer's real run → yes.
- **Review round 1** (2026-12-02): Codex (gpt-6.1-sol) and opencode (ollama-cloud/deepseek-v4-pro).
  - Restatements: both match (the user, and unattended runs; the runner asks Qodo itself by 0012's rules, records the answers, and posts ready after).
  - Codex 1 (blocking): step 1's held push can be made before the answer is recorded, and Qodo then rewrites its marker, so a later record says `none`. Evidence: `scripts/agent-run.sh:1368` (`hold_if_pending`, then `push_round`), and this doc's own PR #33 fact. Done: fixed, the hold before every push records the answer first (steps 1 and 2; check 17).
  - Codex 2 (blocking): the Qodo step after a round that changed nothing could see Qodo's or the owner's comments that came during the round, which no round handled, and still say the findings were handled. Evidence: `scripts/agent-run.sh:1562` (`collect "$since"` before the round), `:1053` (a finished round's cutoff releases a request). Done: fixed, step 10's nothing-changed path exits, and only step 4 runs the Qodo step, on the read step 3 collected from (check 16).
  - Codex 3, opencode 2 (blocking): a deleted request still counts, but its record had no time for step 5's reset. Evidence: this doc's record fields and step 5. Done: fixed, the record has `at` (check 17).
  - Codex 4 (blocking): the owner posting in the seconds between the runner's last count and its second request makes three, against "never a third". Evidence: the Qodo step's "Count again" and "Post", and rule 1's sentence. Done: fixed the claim: GitHub can't post conditionally, so it's a known gap (the runner never posts at two; the owner's own request is theirs).
  - Codex 5 (minor, kept: it changes the build): `docs/devops.md`'s "Code review" still takes the reviewed commit from the live marker and counts strangers' requests. Evidence: `docs/devops.md:345`, `:347`. Done: the map lists those bullets.
  - opencode 1 (blocking): check 11 also expects `Ready for review by the user.`, and check 10 doesn't. Evidence: `scripts/test/agent-run.test.sh:1869` (`markers: then Ready`, in check 11), and no such line in 1427–1717 (check 10). Done: fixed the map and check 6.
  - opencode 3 (minor): the second-request test's exit 2 stops for help in "Decide" but only picks a line in "Ready". Done: the doc says why (with two requests nothing more is asked).
  - Dropped: 0.
- **Review round 2** (2026-12-02): Codex (gpt-6.1-sol) and opencode (ollama-cloud/deepseek-v4-pro), blocking findings only. Both checked round 1's fixes.
  - Restatements: both match.
  - Codex 1 (blocking): recording only "the first time" a run finds no request pending misses a request posted and settled during a round, so the round's push could come before its record. Evidence: this doc's "Steps 1 and 2" sentence, and `scripts/agent-run.sh:1817` (`hold_if_pending`, then `push_round`). Done: fixed, every read that finds none pending records the newest unrecorded request, once per request id (check 17).
  - opencode 1 (blocking): check 10's "a request 61 minutes old: nothing posted about Qodo" now fails, since the run posts the `none` record. Evidence: `scripts/test/agent-run.test.sh:1568` (`grep -qi qodo` on the App's comments). Done: fixed, the map and check 6 name check 10's case, step 2's sentence in the spec, and counts of the runner's comments.
  - Dropped: 0.
- **Review round 3** (2026-12-02): Codex (gpt-6.1-sol) and opencode (ollama-cloud/deepseek-v4-pro). Both checked round 2's fixes.
  - Restatements: both match.
  - Codex 1 (blocking): a request recorded before a held push looks pending again once Qodo rewrites its marker to the pushed head, since step 2's rule needs the live marker to name the request's head. Evidence: `scripts/agent-run.sh:1053` (a cutoff after the request is the only other release), `:1057`–`:1063`. Done: fixed, a recorded request is settled for good (check 17's next run).
  - opencode 2 (blocking): the Qodo step uses step 2's read, which doesn't have the record step 2 then posted, so a skip or `none` decided in the same run has no record to read. Done: fixed, the Qodo step uses that read plus the record posted in the run (check 17).
  - Dropped: 1. opencode 1 claimed the second-request test misses code changes on a branch behind `main`, since `git merge-base HEAD origin/main` would be `HEAD`. It's `HEAD` only when the branch has no commit of its own; otherwise it's the newest `main` commit the head contains, as 0012 intends. Probed (a scratch repo: A, then B changing `server/x.ts`, with `main` one commit ahead): `HEAD` isn't an ancestor of `main`, the base is the old `main` commit, and the diff finds the change (the test asks). Behind `main` with no code change, "ready" is right: 0013 lets a ready PR be behind `main`.
- **Review round 4** (2026-12-02): Codex (gpt-6.1-sol) and opencode (ollama-cloud/deepseek-v4-pro). Both checked rounds 1 to 3's fixes, and found no blocking findings, so the review stops here.
  - Restatements: both match.
  - opencode, two minor (kept, fixed): the record in step 2 was placed "before CI's wait", but `scripts/agent-run.sh:1308` waits for CI first, then checks the request; and the `Qodo reviewed` line didn't say it also applies with two requests. Done: both reworded.
  - Dropped: 0.
- **Approved by the user:** 2026-12-02.

## Decisions made for this ticket

- **Qodo stays the PR reviewer, and this part is built** (the user, 2026-12-01, after stopping the Qodo hackathon): `AGENTS.md` still asks for a Qodo review on every PR. Ticket 0004 still waits for the timer's real run.
- **Q1, `Ready for review by the user.` comes after Qodo** (2026-12-02): "ready" should mean ready for the user to merge, so it waits until Qodo's review is handled, or Qodo didn't review.
- **Q2, behind `main` when the next step is a request: one more round** (2026-12-02): 0012 asks only on an up-to-date branch. A round reuses the merge, the agents' review, CI, and the push, at the cost of one review run (up to 15 minutes). Merging without a round would need a new rule for when a merge-only head counts as agent-reviewed.
- **Q3, the round count starts again at each counted request** (2026-12-02): with 5 in all, almost every PR where Qodo finds something would stop with `needs-help` (about 3 agent rounds, then one per Qodo answer, and one to review its fixes). At most 2 requests from the runner keep it bounded: 15 rounds.
- **Q4, no Qodo review is the user's call, without `needs-help`** (2026-12-02): a skip, a notice, or no answer within 60 minutes isn't asked again (0012), and there's nothing to fix by hand, so the runner says so in the Ready comment instead of stopping.
- **Q5, other logins' requests aren't counted** (2026-12-02): 0013 already doesn't wait for them; counting them would let anyone on the public repo use up the PR's two requests, and stopping for each would let them stop the runner.
- **Q6, a Qodo record per request** (2026-12-02): Qodo rewrites its review comment's commit marker on every push (PR #33), so what it reviewed, and whether it answered within the hour, must be written down when the answer comes. A visible comment also tells the user, as 0012 asks.

## Delivery and review

Built 2026-12-02 on the branch `0014-agent-asks-qodo`, by Claude Code (claude-opus-5-5), in a session with the user. The claim was made by name (`scripts/ticket.sh claim 0014-agent-asks-qodo claude-00cb8987`, claim `a9140e23`), in a worktree of its own, so the user's uncommitted files in the main checkout stayed untouched.

**Changed from the version marked ready,** decided in the build and written into the runner's spec:
- The request is posted like every other comment of the runner's (`gh api -X POST …/issues/<n>/comments --input <file>`, the body exactly `/agentic_review`), not with `-f body=`: one way to post keeps the tests' `gh` stub small.
- In "Ask", the head is checked against `origin/<branch>` after a fetch, not the PR's `head.sha`, as every other check of the head in the review step does.
- The record is added to the run's read of the comments as posted (its id from GitHub's answer, its time the read's), not taken from GitHub's whole answer.
- From our agents' review (below): in a record, a review of the head the request asked about wins over a skip or a notice (the order in "Steps 1 and 2" above had the skip first); "Ask" checks again that the branch is up to date with `main` after its own fetch; step 5's stop says so when the only reason for the round is that the branch is behind `main`; and once `Ready for review by the user.` names the head, the Qodo step doesn't run the test again.
- "Git 2.38 or later, which `check` already needs for 0010's script" above is wrong: neither `check` nor 0010's script checks Git's version, and 0010's script doesn't use `merge-tree`. With an older Git, the test exits 2, and the run stops for help with its output (the runner's spec says so).
- Check 18's conflict case conflicts in `src/file.txt`, the file the tests' build commit changes, not `scripts/x.sh`.
- The existing cases that expected `Ready for review by the user.` from the round's own run now expect the request from the next run (checks 11, 13, and 14), or get a request already answered first (check 13's abandoned commit, and check 14's "main moved on"), so they still test what they did. The stop's held push in check 13 also checks that the record comes before the push.

**Acceptance checks:**
1. to 5. Pass: `ok 16` to `ok 20` in `scripts/test/agent-run.test.sh` (2026-12-02), with the changed checks 10, 11, 13, and 14 (`ok 10` to `ok 14`).
6. `npm run check` exits 0 in the builder's worktree on 33c5853 (2026-12-03, 20 min 47 s; the scripts suite is most of it), and the pre-commit hook ran the scripts suite on both commits. CI on the PR's head: see the PR.

**The agents' review** (`main`'s `scripts/agent-review.sh`, exit 0, on 19629fd): all five finished. Codex (gpt-6.1-sol) 0 findings, Claude Code 9, opencode glm-5.3 4, kimi-k3.1-pro 4, deepseek-v4-pro 1. 18 findings: 14 kept (9 fixes), 4 answered, 0 dropped:
- **A skip or a notice outranked Qodo's review in a record** (Claude 3, kimi 1): kept. A "judged trivial" reply to another login's request, or a billing notice, after Qodo's review of the asked head would make the record `skip`, and stop the second request. Fixed: the review wins; a case in check 17.
- **"Ask" didn't check `main` again after its own fetch** (Claude 6, kimi 2): kept. `main` moving in the seconds between step 4's fetch and the ask's would ask on a branch behind it, against ticket 0012. Fixed: the ask exits, and the next run merges `main` in a round; a case in check 16 (the PR read now comes before the fetch, so the test's hook can move `main` there).
- **Five rounds, then a round only to merge `main`, stopped with "still has findings"** (Claude 1): kept, as a wrong message. The round counts, as every round does (rule 1, and Q3's 5 per request), but the stop now says the branch is behind `main` and Qodo is asked after a round merges it; a case in check 16.
- **A failed count again read as "someone asked meanwhile"** (Claude 7): kept. `fail` inside `$( )` in a test only left the subshell. Fixed: the count goes to a variable first.
- **The test ran on every run after Ready** (Claude 8): kept. Fixed: the Qodo step returns first when Ready names the head.
- **`docs/README.md` had no Changes line for 0014** (glm 1, kimi 4): kept, added.
- **"Git 2.38, which `check` already needs"** (glm 3): kept: the claim was wrong. Corrected above and in the spec.
- **The test file's header** didn't name checks 16 to 20 (glm 4): kept, fixed.
- **The Delivery and review section was unfinished** (Claude 9, glm 2, deepseek 1): kept: filled in here before the PR.
- **A user push before the record makes it `none`** (Claude 2): answered: the design's known gap (a user push while a request is pending); the runner holds its own pushes.
- **Ready's Qodo line can go stale on the same head** (Claude 4): answered: Ready is once per head, as before; a later answer on the same head is recorded in its own comment, and handled in a round.
- **Requests on PRs open before this change** (Claude 5): answered: no runner PR is open, and none has been (the runner's first real run is part 4's).
- **An owner comment between step 3's read and the ask** (kimi 3): answered: it isn't lost: the next run's step 3 collects it (it's after the cutoff), and runs a round once the request settles. The window is seconds, as with the request count.

**Qodo's review** (`next-ticket` step 4):
- **Request 1:** 7366848897, 2026-12-03T03:42:27Z, by JD-cookie, on edc87d1 (CI green, up to date with `main`, our agents' review done). Qodo's "busy working" comment (7366852389, 03:42Z) was deleted when it answered.
- **Its answer:** review comment 7366913540, 03:46:05Z, marker edc87d1 (the reviewed commit). 3 findings, all kept and fixed:
  1. **The test ran again on every run after Ready** (bug): `qodo_decide` ran it before anything checked Ready, so a failed test would stop a PR already marked ready; the agents' review fix covered only `qodo_ready`. Fixed: once Ready names the head, step 4 exits before the Qodo step; check 20 checks that no test ran.
  2. **A failed fetch in the test stopped the PR for help** (bug): it exited 2. Fixed: the fetch comes before the test and fails the run (exit 1), so the next run tries again; exit 2 is for the test itself.
  3. **Another login's skip ended the wait on a counted request:** a skip after a later request by any login answers that request (ticket 0012's windows), not the counted one. Fixed: a skip or a notice settles a request, and is its record's result, only before the next request on the PR; a case in check 17. The review comment's rule is unchanged: its marker names the head the request asked about.
- **Between the two requests:** Qodo edited 7366913540 on its own at 04:53:18Z, after the push of a124794, to mark all 3 findings resolved and to name a124794 in its marker, with no request (the self-edit this ticket records from PR #33). Not an answer: request 1 was already answered.
- **Request 2, the last:** 7368273190, 2026-12-03T05:00:26Z, by JD-cookie, on a124794 (CI green, up to date with `main`; the second-request test against edc87d1 exited 0: code outside `docs/` changed). A "busy working" comment (7368278030) came first.
- **Its answer:** 7366913540 edited at 05:03:48Z, marker a124794 (the reviewed commit), with one new finding, kept and fixed:
  1. **A skip in the same second as a later request was left out of the window** (bug): `window_end` returned only the next request's time, so with the owner's request, Qodo's skip, and a stranger's request in one second, the skip didn't count, and the request would end as `none`. Fixed: the window's end and the skip are compared as `[created_at, id]` (comment ids grow with time); a case in check 17, which fails on the code before the fix.
- **Not reviewed by Qodo:** that last fix (scripts and its test), since a third request is never made.
