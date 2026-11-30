# Qodo Software Factory Challenge: finish checklist

Challenge posts by [filiphric](https://github.com/filiphric) in the [Qodo hackathon discussions](https://github.com/orgs/qodo-hackathon/discussions). Discussion replies are excluded from this checklist; use your own `JD-cookie` replies as evidence when completing each item. Summaries below are concise interpretations of the daily prompts.

## Daily challenges

- [ ] **Day 1 — First delivery:** [Your factory’s first delivery](https://github.com/orgs/qodo-hackathon/discussions/2) — Use an agent to deliver a small, concrete code change and show its PR.
- [ ] **Day 2 — Factory rules:** [Your factory, your rules](https://github.com/orgs/qodo-hackathon/discussions/4) — Define repository guidance and operating rules that shape agent work.
- [ ] **Day 3 — Backlog:** [Connect your factory to the backlog](https://github.com/orgs/qodo-hackathon/discussions/5) — Connect ticket selection and claiming to the agent workflow.
- [ ] **Day 4 — Automation:** [Automate your factory’s first job](https://github.com/orgs/qodo-hackathon/discussions/6) — Automate a repeatable task from request through implementation/PR.
- [ ] **Day 5 — Improvement:** [Make your factory self-improve](https://github.com/orgs/qodo-hackathon/discussions/7) — Use feedback or review findings to improve the factory itself.
- [ ] **Day 6 — Codebase context:** [Ask your codebase before you build](https://github.com/orgs/qodo-hackathon/discussions/8) — Demonstrate repository-aware answers/research before coding.
- [ ] **Day 7 — Feedback loop:** [Close the feedback loop](https://github.com/orgs/qodo-hackathon/discussions/9) — Feed review or CI outcomes back into the next iteration.
- [ ] **Day 8 — Pre-commit review:** [Review before you commit](https://github.com/orgs/qodo-hackathon/discussions/10) — Run an automated review before changes are committed.
- [ ] **Day 9 — Quality gates:** [Set up quality gates](https://github.com/orgs/qodo-hackathon/discussions/11) — Make required checks block low-quality changes from advancing.
- [ ] **Day 10 — Verification:** [Factory with verification](https://github.com/orgs/qodo-hackathon/discussions/12) — Require concrete tests or other verification for agent output.
- [ ] **Day 11 — Reviewer:** [Make the reviewer yours](https://github.com/orgs/qodo-hackathon/discussions/13) — Customize the code reviewer to your project’s rules and priorities.
- [ ] **Day 12 — Context:** [Give your factory the full picture](https://github.com/orgs/qodo-hackathon/discussions/14) — Supply agents/reviewers with relevant project context.
- [ ] **Day 13 — Skill:** [Teach your factory a new skill](https://github.com/orgs/qodo-hackathon/discussions/15) — Add a reusable skill that improves a factory task.
- [ ] **Day 14 — Workflow:** [Turn your quality gate into a workflow](https://github.com/orgs/qodo-hackathon/discussions/16) — Run quality checks as an automated workflow.
- [ ] **Day 15 — Demo:** [Show your factory](https://github.com/orgs/qodo-hackathon/discussions/17) — Present the system and how its parts work together.
- [ ] **Day 16 — Security scan:** [Scan your repo with Arnica](https://github.com/orgs/qodo-hackathon/discussions/18) — Run a repository security/secrets scan and report findings.
- [ ] **Day 17 — Decisions:** [What did your agent decide?](https://github.com/orgs/qodo-hackathon/discussions/19) — Make agent decisions visible and explain where human judgment intervened.
- [ ] **Day 18 — Failed build:** [Turn a red build into useful feedback](https://github.com/orgs/qodo-hackathon/discussions/20) — Show a failing build, diagnosis, useful feedback, and recovery.
- [ ] **Day 19 — Learning:** [What is your factory learning?](https://github.com/orgs/qodo-hackathon/discussions/21) — Show how accumulated PR/review data informs improvements.
- [ ] **Day 20 — Monitoring:** [Monitor your factory’s output](https://github.com/orgs/qodo-hackathon/discussions/22) — Monitor one real deployed capability on a schedule; capture a passing run and controlled failure alert.

## Finish and submit

- [ ] **Final 3 days:** [Finalize your software factory](https://github.com/orgs/qodo-hackathon/discussions/23) — Run one fresh ticket end to end, validate setup from a clean checkout, and submit the repo, explanation, run evidence, and any manual intervention by **midnight Pacific, December 2, 2026**.

## Fastest completion plan

Twenty-eight PRs is already substantial delivery evidence. The likely bottleneck is packaging proof for the prompts, so stop expanding the product and assemble a small evidence bundle around what already exists.

1. **Inventory existing evidence (30–45 minutes).** Map each day to an existing PR, workflow run, doc, screenshot, or your existing `JD-cookie` discussion reply. Mark complete only where the post has the required evidence. Don't reopen implementation work merely to create another PR.
2. **Prioritize final submission requirements first.** Pick a tiny, safe ticket; run the existing agent runner through implementation, checks, and Qodo review; save the ticket and PR links, CI result, and note any intervention/blocker. The final post explicitly accepts a blocker if documented honestly.
3. **Prove clean setup.** Use a fresh checkout or fresh agent session, follow README setup, run the project check, and patch missing setup instructions. Capture the commands and result.
4. **Close only high-value evidence gaps.** Combine related unfinished prompts in one focused run where appropriate: use a small ticket to demonstrate backlog → agent → tests/quality gate → Qodo review → PR. For Day 20, if a reachable deployment already exists, add one scheduled meaningful synthetic check and capture one scheduled pass plus one controlled failure notification; if not, state the precise blocker rather than building/deploying a new service under deadline.
5. **Submit one evidence-rich reply.** Include repository URL/access, what the factory does, what the challenge improved, the fresh ticket, reviewed PR/check evidence, where you stepped in, clean setup outcome, and links to earlier submissions. Redact credentials and confirm judge access.

Suggested timebox: 45 minutes inventory, 90 minutes fresh run, 45 minutes setup rehearsal, 60 minutes filling the most important remaining proof gaps, 30 minutes final reply and access check. If time is tighter, do the fresh run, clean setup, and final submission before optional challenge gaps.

## Evidence inventory (checked November 30, 2026)

I checked all 23 challenge threads for top-level comments and replies by `JD-cookie`, and compared them with the visible PR history in `JD-cookie/Test01`. **Discussion submissions found: Days 1, 2, and 3.** There are no `JD-cookie` submissions on Days 4–20 or on the final submission thread yet. The PR mapping below is a likely evidence match, not a claim that every prompt's requested proof is complete.

| Day | Existing project evidence | Discussion submission | Assessment / fastest follow-up |
|---|---|---|---|
| 1 | [PR #1](https://github.com/JD-cookie/Test01/pull/1), rate limiting, with Qodo review | [Posted](https://github.com/qodo-hackathon/software-factory-hackathon/discussions/2#discussioncomment-19574436) | Submitted. |
| 2 | [AGENTS.md](https://github.com/JD-cookie/Test01/blob/main/AGENTS.md), with a concrete rule grounded in Qodo's race finding | [Posted](https://github.com/qodo-hackathon/software-factory-hackathon/discussions/4#discussioncomment-19597239) | Submitted. |
| 3 | [Backlog/ticket workflow PR #7](https://github.com/JD-cookie/Test01/pull/7), [ticket refinement PR #10](https://github.com/JD-cookie/Test01/pull/10), [runner PR #20](https://github.com/JD-cookie/Test01/pull/20) | [Posted](https://github.com/qodo-hackathon/software-factory-hackathon/discussions/5#discussioncomment-19663122) | Submitted; ticket/PR links could be refreshed to a representative current ticket and runner. |
| 4 | [Agent runner PR #20](https://github.com/JD-cookie/Test01/pull/20) and [agent review PR #29](https://github.com/JD-cookie/Test01/pull/29) | Not found | Strongly likely complete. Post a concise run-through with an actual runner-generated PR and its check/review evidence. |
| 5 | [Grilling skill/backlog PR #8](https://github.com/JD-cookie/Test01/pull/8), [refine-ticket skill PR #10](https://github.com/JD-cookie/Test01/pull/10), follow-up review rules in [PR #14](https://github.com/JD-cookie/Test01/pull/14) | Not found | Strongly likely complete. Explain how reviewer feedback changed the skill/process and link a concrete before/after. |
| 6 | Repository context in [AGENTS.md](https://github.com/JD-cookie/Test01/blob/main/AGENTS.md) and project specs | Not found | Likely complete. Add an example of an agent using repo context before a change; the current PR titles don't prove the interaction. |
| 7 | [Agent runner PR #20](https://github.com/JD-cookie/Test01/pull/20), [agent review PR #29](https://github.com/JD-cookie/Test01/pull/29) | Not found | Likely complete. Show one feedback item flowing into a fix/re-run, with links to the review and resulting commit. |
| 8 | [Husky/pre-commit checks PR #2](https://github.com/JD-cookie/Test01/pull/2); [pre-PR agent review PR #29](https://github.com/JD-cookie/Test01/pull/29) | Not found | Strongly likely complete. Cite an actual review/check before commit or PR creation. |
| 9 | [CI and release workflow PR #3](https://github.com/JD-cookie/Test01/pull/3), [PR-title gate PR #6](https://github.com/JD-cookie/Test01/pull/6), [ShellCheck PR #28](https://github.com/JD-cookie/Test01/pull/28) | Not found | Strongly likely complete. Link a passing required check and state what it prevents. |
| 10 | Project test/check commands and CI; [rate-limit tests in PR #1](https://github.com/JD-cookie/Test01/pull/1) | Not found | Likely complete. Capture the exact verification run/result for a representative agent PR. |
| 11 | Qodo reviews are evidenced in Days 1–3 and PR history | Not found | Unclear. Confirm any project-specific Qodo configuration or reviewer rules; if customized, post the config and an example finding. |
| 12 | Detailed project rules/specs in [AGENTS.md](https://github.com/JD-cookie/Test01/blob/main/AGENTS.md), `docs/`, and ticket definitions | Not found | Likely complete. Demonstrate which context changed an agent/reviewer decision. |
| 13 | [Grilling skill PR #8](https://github.com/JD-cookie/Test01/pull/8), [refine-ticket skill PR #10](https://github.com/JD-cookie/Test01/pull/10), [next-ticket skill/runner PR #20](https://github.com/JD-cookie/Test01/pull/20) | Not found | Strongly likely complete. Link the skill and show its invocation/output. |
| 14 | [CI workflow PR #3](https://github.com/JD-cookie/Test01/pull/3), expanded by subsequent checks including [PR #28](https://github.com/JD-cookie/Test01/pull/28) | Not found | Strongly likely complete. Share the workflow and a successful run. |
| 15 | The repo, automation, docs, and [final three-day prompt](https://github.com/orgs/qodo-hackathon/discussions/23) | Not found | Evidence is not a substitute for a short show-and-tell. Reuse the final walkthrough; no new feature needed. |
| 16 | No Arnica scan evidence identified in local PR titles/history | Not found | Likely gap. Check whether the repository was scanned; post a redacted result, or be explicit if account/tool access blocked it. |
| 17 | [Agent runner PR #20](https://github.com/JD-cookie/Test01/pull/20) and the repo's ticket approval/claim rules | Not found | Likely complete in design, but needs a concrete trace of one agent decision and where you intervened. |
| 18 | [CI](https://github.com/JD-cookie/Test01/blob/main/.github/workflows/ci.yml) and the test/check setup | Not found | Unproven from PR list. Find a real failed run and explain diagnosis/recovery; don't manufacture a red build if no safe example exists. |
| 19 | No Qodo Analytics evidence identified in PR titles or current challenge replies | Not found | Likely gap. Check Analytics for trends across your PRs and capture a screenshot/observation; if unavailable, report that limitation. |
| 20 | No synthetic monitoring evidence identified in this repo's PR history | Not found | Likely gap and possibly deployment-blocked. Confirm whether the app/API is reachable; only build a scheduled meaningful check if it is. Otherwise report the exact blocker. |
| Final | [28 merged/open/closed PR records](https://github.com/JD-cookie/Test01/pulls?q=is%3Apr+author%3AJD-cookie), project setup docs, and runner PR #20 | Not found | Still needs the fresh ticket run, clean-checkout setup evidence, and final submission reply. Existing PR count is not a replacement for these specific proof points. |

**Caveat:** GitHub discussion comments establish whether a submission reply exists; repository PR titles and files establish implementation clues. For Days 11, 16, 18, 19, and 20 especially, confirm the actual config, run, or account-level evidence before marking complete. The quickest catch-up is to post concise evidence for likely-complete Days 4–14 and 17, then spend implementation time only on confirmed gaps and the final run/setup requirements.
