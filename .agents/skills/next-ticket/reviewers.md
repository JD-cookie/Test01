# Agent reviewers of a PR, and how they did

The `next-ticket` skill (step 3) runs `scripts/agent-review.sh` before each PR opens, and the agent that checks the findings adds rows here. Over several PRs, the table shows which reviewers find what the others miss, and whether one adds nothing. The spec is `docs/features/0010-agent-pr-reviews.md`.

## How to fill it in

One row per reviewer per run, written once after the last attempt for a PR, in one commit before the PR opens. The runner's review rounds are the exception: a round's rows go in the first commit that fixes a finding after its run (that round's, or a later round's of the same PR), and stay in the round's `Agent round N` comment until then; a run retried after exit 1 gets its own rows, so two runs on one head are two sets of rows with the same Date, PR, and Head. (The `attempt` in the round's `reviewers.json` is only for the runner's checks, and isn't a column.)

- **Which runs get rows:** a run that exited 0 gets each reviewer's status and, for those that finished, its counts. One that exited 1 (none finished) gets each reviewer's status only. One that exited 6 after starting the reviewers gets each reviewer's status only, marked `superseded`, since its findings are about an older head (the run after it counts). Exits 2, 3, 5, and 7 started no reviewer, and get no rows, and neither does exit 4, which stops for the user, nor an exit 6 before any reviewer started.
- **PR:** its number, or the branch's name before the PR exists.
- **Head:** the reviewed head sha from the run's summary (the first 7 characters), from before any fixes.
- **Reviewer** and **Model:** as the summary lists them.
- **Status:** `finished`, `failed (exit N)`, `timed out`, or `superseded`, as the summary says.
- **Kept:** findings that were fixed, or turned into a question for the user.
- **Answered:** findings checked and left as they are, with the reason.
- **Dropped:** findings with no evidence, or evidence that doesn't show what they claim.
- **Only this one:** kept findings no other reviewer in the run made. A finding that two reviewers made counts once under each of them, and in neither's "only this one".

A reviewer that didn't finish gets its status and no counts (leave them empty).

## Results

| Date | PR | Head | Reviewer | Model | Status | Kept | Answered | Dropped | Only this one |
|---|---|---|---|---|---|---|---|---|---|
| 2026-11-29 | 0010-agent-pr-reviews | 567aa33 | codex | gpt-6.2-sol | finished | 5 | 0 | 0 | 4 |
| 2026-11-29 | 0010-agent-pr-reviews | 567aa33 | claude | default | finished | 9 | 1 | 0 | 4 |
| 2026-11-29 | 0010-agent-pr-reviews | 567aa33 | opencode-glm-5.3 | ollama-cloud/glm-5.3 | finished | 7 | 0 | 0 | 3 |
| 2026-11-29 | 0010-agent-pr-reviews | 567aa33 | opencode-kimi-k3.1-pro | ollama-cloud/kimi-k3.1-pro | finished | 2 | 0 | 0 | 2 |
| 2026-11-29 | 0010-agent-pr-reviews | 567aa33 | opencode-deepseek-v4-pro | ollama-cloud/deepseek-v4-pro | finished | 2 | 0 | 1 | 1 |
| 2026-11-30 | 0012-qodo-once-per-pr | 2eed48a | codex | gpt-6.2-sol | finished | 5 | 0 | 0 | 2 |
| 2026-11-30 | 0012-qodo-once-per-pr | 2eed48a | claude | default | finished | 9 | 0 | 0 | 7 |
| 2026-11-30 | 0012-qodo-once-per-pr | 2eed48a | opencode-glm-5.3 | ollama-cloud/glm-5.3 | finished | 2 | 0 | 0 | 2 |
| 2026-11-30 | 0012-qodo-once-per-pr | 2eed48a | opencode-kimi-k3.1-pro | ollama-cloud/kimi-k3.1-pro | finished | 2 | 0 | 0 | 1 |
| 2026-11-30 | 0012-qodo-once-per-pr | 2eed48a | opencode-deepseek-v4-pro | ollama-cloud/deepseek-v4-pro | finished | 1 | 0 | 0 | 1 |
| 2026-12-01 | 0013-agent-review-rounds | 4fcd71e | codex | gpt-6.1-sol | finished | 3 | 0 | 0 | 1 |
| 2026-12-01 | 0013-agent-review-rounds | 4fcd71e | claude | default | finished | 3 | 3 | 0 | 1 |
| 2026-12-01 | 0013-agent-review-rounds | 4fcd71e | opencode-glm-5.3 | ollama-cloud/glm-5.3 | finished | 1 | 1 | 1 | 1 |
| 2026-12-01 | 0013-agent-review-rounds | 4fcd71e | opencode-kimi-k3.1-pro | ollama-cloud/kimi-k3.1-pro | finished | 3 | 0 | 0 | 3 |
| 2026-12-01 | 0013-agent-review-rounds | 4fcd71e | opencode-deepseek-v4-pro | ollama-cloud/deepseek-v4-pro | finished | 0 | 1 | 0 | 0 |
| 2026-12-03 | 0014-agent-asks-qodo | 19629fd | codex | gpt-6.1-sol | finished | 0 | 0 | 0 | 0 |
| 2026-12-03 | 0014-agent-asks-qodo | 19629fd | claude | default | finished | 6 | 3 | 0 | 3 |
| 2026-12-03 | 0014-agent-asks-qodo | 19629fd | opencode-glm-5.3 | ollama-cloud/glm-5.3 | finished | 4 | 0 | 0 | 2 |
| 2026-12-03 | 0014-agent-asks-qodo | 19629fd | opencode-kimi-k3.1-pro | ollama-cloud/kimi-k3.1-pro | finished | 3 | 1 | 0 | 0 |
| 2026-12-03 | 0014-agent-asks-qodo | 19629fd | opencode-deepseek-v4-pro | ollama-cloud/deepseek-v4-pro | finished | 1 | 0 | 0 | 0 |
| 2026-12-04 | 0015-agent-timer | a481708 | codex | gpt-6.1-sol | finished | 0 | 0 | 0 | 0 |
| 2026-12-04 | 0015-agent-timer | a481708 | claude | default | finished | 8 | 0 | 0 | 8 |
| 2026-12-04 | 0015-agent-timer | a481708 | opencode-glm-5.3 | ollama-cloud/glm-5.3 | failed (exit 1) | - | - | - | - |
| 2026-12-04 | 0015-agent-timer | a481708 | opencode-kimi-k3.1-pro | ollama-cloud/kimi-k3.1-pro | failed (exit 1) | - | - | - | - |
| 2026-12-04 | 0015-agent-timer | a481708 | opencode-deepseek-v4-pro | ollama-cloud/deepseek-v4-pro | failed (exit 1) | - | - | - | - |
| 2026-12-04 | 39 | f1b3d8f | codex | gpt-6.1-sol | finished | 0 | 0 | 0 | 0 |
| 2026-12-04 | 39 | f1b3d8f | claude | default | finished | 1 | 6 | 1 | 1 |
| 2026-12-04 | 39 | f1b3d8f | opencode-glm-5.3 | ollama-cloud/glm-5.3 | failed (exit 1) | - | - | - | - |
| 2026-12-04 | 39 | f1b3d8f | opencode-kimi-k3.1-pro | ollama-cloud/kimi-k3.1-pro | failed (exit 1) | - | - | - | - |
| 2026-12-04 | 39 | f1b3d8f | opencode-deepseek-v4-pro | ollama-cloud/deepseek-v4-pro | failed (exit 1) | - | - | - | - |
| 2026-12-04 | 39 | 8c86093 | codex | gpt-6.1-sol | finished | 0 | 0 | 0 | 0 |
| 2026-12-04 | 39 | 8c86093 | claude | default | finished | 3 | 3 | 0 | 3 |
| 2026-12-04 | 39 | 8c86093 | opencode-glm-5.3 | ollama-cloud/glm-5.3 | failed (exit 1) | - | - | - | - |
| 2026-12-04 | 39 | 8c86093 | opencode-kimi-k3.1-pro | ollama-cloud/kimi-k3.1-pro | failed (exit 1) | - | - | - | - |
| 2026-12-04 | 39 | 8c86093 | opencode-deepseek-v4-pro | ollama-cloud/deepseek-v4-pro | failed (exit 1) | - | - | - | - |
| 2026-12-04 | 39 | ec9f903 | codex | gpt-6.2-sol | finished | 1 | 0 | 0 | 1 |
| 2026-12-04 | 39 | ec9f903 | claude | default | finished | 0 | 8 | 0 | 0 |
| 2026-12-04 | 39 | ec9f903 | opencode-glm-5.3 | ollama-cloud/glm-5.3 | failed (exit 1) | - | - | - | - |
| 2026-12-04 | 39 | ec9f903 | opencode-kimi-k3.1-pro | ollama-cloud/kimi-k3.1-pro | failed (exit 1) | - | - | - | - |
| 2026-12-04 | 39 | ec9f903 | opencode-deepseek-v4-pro | ollama-cloud/deepseek-v4-pro | failed (exit 1) | - | - | - | - |
