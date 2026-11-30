# Ask Qodo once per PR

Status: **designed**. When the user marks it `ready`, it gets a number and this doc is renamed `NNNN-qodo-once-per-pr.md`. In the PR that builds it, it moves to `docs/tickets/` (ticket 0006's layout).

From [the research on cheaper reviews](review-tools-research.md), item 3. It was blocked by ticket 0010, "Agent reviews of a PR on our subscriptions", which is built ([docs/features/0010-agent-pr-reviews.md](../features/0010-agent-pr-reviews.md)).

## Summary

**Today:** Qodo reviews a PR when it opens and again on every push ("Review every push", on by default). Each fix pushed for one of its findings starts another review, so the PRs with the most rounds cost the most: PR #22 was reviewed 9 times, and PR #29 (ticket 0010) about 7. Qodo is paid now, and the pace of PRs will grow as the runner takes over. Ticket 0010 added a review by our own agents before the PR opens, on the subscriptions already paid for, so most obvious problems are found before Qodo sees the PR.

**Wanted:** Qodo reviews a PR only when asked, with a `/agentic_review` comment, and the agent that builds a ticket asks once, at the end: after our agents' review is checked and its findings fixed, and CI is green. Qodo's findings get one round of fixes, and Qodo is asked one more, last time only when those fixes changed code outside `docs/` (Q3). So a PR gets one Qodo review, or two at most, instead of one per push.

It's for the user: the same Qodo review on each PR, for a fraction of the reviews.

**What doesn't change:** every PR that changes code still gets a Qodo review, and every finding is still fixed or answered (`AGENTS.md`). Our agents' review (`next-ticket` step 3) and CI are as they are. Qodo's PR summary (`/agentic_describe`) stays automatic. release-please's PRs still get no review (Qodo skips bots' PRs).

### Out of scope

- The runner asking Qodo, and its fix rounds: ticket 0009's redesign (PR #24, held open), which builds on this. Until then, the user asks for the runner's PRs by hand (Q4).
- Reviewing Qodo's fixes with our agents again: also 0009's.
- Changing what Qodo reviews (`override_effort`, the "judged trivial" skip): the research advises against forcing a depth.
- Qodo's PR summary trigger.

## Concepts

- **Asking Qodo:** a PR comment whose text is exactly `/agentic_review`. Qodo answers it "regardless of your Code review trigger setting" ([use Qodo in PRs](https://docs.qodo.ai/code-review/use-qodo-in-prs)).
- **Ready for Qodo:** a PR whose branch has had our agents' review (with its findings fixed or answered), is up to date with `main`, and whose CI checks have all passed on its head.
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

Not stated in the docs, and so checked on a real PR after this one merges (check 5): which branch's `.pr_agent.toml` Qodo reads (the PR's or `main`'s), and whether a manual review covers the whole PR and updates the existing "Code Review by Qodo" comment, as push reviews do today.

### In `next-ticket`

Step 4, "Take it through review", gets a new first part, **Ask Qodo once**:
1. When the PR is ready for Qodo (see Concepts), post one comment, exactly `/agentic_review` (`gh pr comment <n> --body /agentic_review`). Not before: Qodo then reviews what will merge, once.
2. Check the PR as now (10 minutes, then 30), and read Qodo's whole summary comment.
3. **A skip or a notice:** don't ask again. Tell the user, with the comment, and wait for their answer: a PR that changes code with no Qodo review is the user's call (Q6).
4. **Findings:** fix or answer each, as now, in new commits.
5. **Ask once more, only if the fixes changed code:** if the commits since Qodo's review change any file outside `docs/` (`git diff --quiet <the reviewed head> HEAD -- . ':!docs/'` exits 1), and CI is green again, post `/agentic_review` one more time, and fix or answer its findings. That's the last: never a third. Its new findings are fixed or answered, and their fixes aren't reviewed by Qodo again. If the fixes changed only `docs/`, don't ask.
6. **No findings:** go on to the Delivery and review section, as now.

"The reviewed head" is the PR's head when the `/agentic_review` comment was posted; the skill notes it (`gh pr view <n> --json headRefOid`) when it posts.

The rest of step 4 stays: keeping the branch up to date, the Delivery and review section, and the user merging.

### Other PRs

- **The user's own PRs, and PRs not built with `next-ticket`:** whoever opens the PR posts `/agentic_review` once it's ready for Qodo (Q7), with the same second-and-last rule. `AGENTS.md`'s "Working in this repo" says so.
- **`refine-ticket`'s ready PRs** (docs only): nobody asks Qodo (Q5). Two independent agents reviewed the doc in the refinement, and Qodo skipped every one so far as "judged trivial" (#24, #26, #27). `refine-ticket` step 9.8 says so; the user can still ask by hand.
- **The runner's PRs:** the user posts `/agentic_review` when looking at one, until ticket 0009 has the runner ask (Q4). `docs/devops.md`'s "The runner" says so.
- **release-please's PRs:** unchanged: Qodo doesn't review bots' PRs, and nobody asks.

## Security and configuration

- **Who can trigger a review:** anyone who can comment on the PR. Qodo's docs don't say whether it limits who may trigger it by comment (the repo is public). A stranger's `/agentic_review` would cost a review, not change anything. Known gap.
- **The setting is in the repo:** a branch can change `.pr_agent.toml`, for example to turn automatic reviews back on. That costs reviews, not safety, and shows in the PR's diff. Which branch's copy Qodo reads is check 5.
- **Failure modes:** Qodo down or out of credits: a skip or a notice, and the user decides (as today). A forgotten `/agentic_review`: the PR has no review; the skill's step and the Delivery section (which names Qodo's review) make it visible. Qodo not answering a `/agentic_review` at all (no review, no skip, no notice) after the two checks (10 and 30 minutes): tell the user, as for a notice.
- **Rules:** rule 3, the docs (`docs/devops.md` and the `next-ticket` skill); `AGENTS.md`'s "PRs get a Qodo review" changes to say how. Rules 1, 2, 4, and 5 don't apply (no limits, no server, no versions, no workflow).

## Tasks for the user

None before the merge: the trigger is in the repo (Q1). Only if check 5 shows that Qodo still reviews on its own after the merge: in the Qodo portal, Workflow tab → "Code review trigger" → "Manual only", and "Review every push" off. The builder checks it on the PR after that.

## Implementation map

- `.pr_agent.toml` (new): the trigger.
- `.agents/skills/next-ticket/SKILL.md`: step 4's new first part.
- `AGENTS.md`: "Working in this repo", how a PR gets its Qodo review.
- `.agents/skills/refine-ticket/SKILL.md`: step 9.8, a ready PR doesn't ask Qodo. Its spec, `docs/features/0003-refine-ticket-skill.md`, says the same, with a Changes line.
- `docs/devops.md`: a "Code review" section: our agents' review before the PR, then Qodo once, by comment, and a second, last time only after code fixes; what a skip or a notice means; and "The runner"'s "After the PR" bullet: post `/agentic_review`. With a Changes line.
- `docs/features/0010-agent-pr-reviews.md`: its "What it doesn't do" line, "Qodo still reviews every PR", says Qodo is asked once, at the end. With a Changes line.

## Acceptance checks

1. **The file:** `.pr_agent.toml` at the repo root is valid TOML (`python3 -c 'import tomllib; tomllib.load(open(".pr_agent.toml","rb"))'` exits 0) and holds the two keys above.
2. **The skill:** `next-ticket`'s step 4 starts with "Ask Qodo once", with the conditions for "ready for Qodo", the exact comment, what to do on a skip, a notice, no answer, findings, and none, and the second-and-last rule with its exact `git diff` test. `refine-ticket` step 9.8 says a ready PR doesn't ask Qodo. By reading.
3. **The docs:** `AGENTS.md`, `docs/devops.md`, and the 0003 and 0010 specs say the same thing: one `/agentic_review` per PR when it's ready, a second, last one only after code fixes, none on ready PRs. By reading.
4. **The second-and-last test:** in a scratch clone, with a commit touching only `docs/x.md` after a "reviewed head", `git diff --quiet <head> HEAD -- . ':!docs/'` exits 0; with one touching `scripts/x.sh`, it exits 1. The command and both exits go in the PR's body.
5. **A real PR, after this one merges** (the next PR the user or an agent opens, recorded in that PR's ticket doc or in `STATUS.md`): opening it brings Qodo's summary but no review; a push brings no review; one `/agentic_review` comment brings one review of the whole PR. If it doesn't (Qodo reads the PR's branch, or "Review every push" still fires), the user sets the portal's trigger as in the tasks, and the finding goes to `STATUS.md`.
6. **This PR:** `npm run check` passes and CI is green. Qodo reviews it as it does today (the new file isn't on `main` yet).

## Decisions made for this ticket

All answered by the user on 2026-11-29 ("Yes" to the recommended answers):
- **The trigger is in the repo** (Q1): `.pr_agent.toml`, versioned and reviewed in a PR, and above the portal in Qodo's precedence. No portal task, unless check 5 shows it isn't enough.
- **Ask when the PR is ready for Qodo** (Q2): our agents' findings handled, the branch up to date with `main`, and CI green on its head. So Qodo reviews what will merge.
- **One more, last review only after code fixes** (Q3): if the fixes for Qodo's findings change files outside `docs/`, ask once more; never a third. On PR #29, Qodo's second review found a high-severity bug in a fix; docs-only fixes aren't worth a review.
- **The runner's PRs are asked for by hand** (Q4), by the user, until ticket 0009 has the runner ask: that would need code, and Qodo's docs don't say whether it answers a bot's comment.
- **`refine-ticket`'s ready PRs don't ask Qodo** (Q5): they're docs-only, already reviewed by two agents, and Qodo has skipped every one as trivial.
- **A skip, a notice, or no answer goes to the user** (Q6), who decides; the agent doesn't ask again. This writes down the user's standing instruction.
- **Other PRs follow the same rule** (Q7): whoever opens the PR asks when it's ready, as `AGENTS.md` will say.
