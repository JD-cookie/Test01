# Built tickets

The history of the system: one doc per built ticket, moved here from `docs/backlog/` in the PR that built it, with how it was refined, what was built, and how it was checked. Each is frozen once its PR merges. What the system does now is in the spec docs (see [../README.md](../README.md)), whose Changes lists link back here. Tickets built before the backlog (0001 and 0002) have no doc here.

| # | Ticket | PR | Spec docs changed |
|---|---|---|---|
| 0003 | [A skill that gets a ticket ready to build](0003-refine-ticket-skill.md) | #10 | [0003-refine-ticket-skill.md](../features/0003-refine-ticket-skill.md), [docs/README.md](../README.md) |
| 0006 | [Keep the spec separate from the ticket history](0006-spec-and-tickets.md) | #18 | [docs/README.md](../README.md), [docs/devops.md](../devops.md), [0001-accounts.md](../features/0001-accounts.md), [0002-rate-limiting.md](../features/0002-rate-limiting.md), [0003-refine-ticket-skill.md](../features/0003-refine-ticket-skill.md) |
| 0007 | [A runner that builds a ready ticket into a PR](0007-agent-runner.md) | #20 | [0007-agent-runner.md](../features/0007-agent-runner.md), [docs/devops.md](../devops.md), [docs/README.md](../README.md) |
| 0008 | [Mark a blocked ticket `ready` before its blockers are built](0008-ready-before-blockers.md) | #22 | [0008-ticket-system.md](../features/0008-ticket-system.md), [0003-refine-ticket-skill.md](../features/0003-refine-ticket-skill.md), [0007-agent-runner.md](../features/0007-agent-runner.md), [docs/README.md](../README.md), [docs/devops.md](../devops.md) |
| 0011 | [Check the shell scripts with ShellCheck](0011-shellcheck.md) | #28 | [docs/devops.md](../devops.md), [0007-agent-runner.md](../features/0007-agent-runner.md), [0008-ticket-system.md](../features/0008-ticket-system.md) |
| 0010 | [Agent reviews of a PR on our subscriptions](0010-agent-pr-reviews.md) | #29 | [0010-agent-pr-reviews.md](../features/0010-agent-pr-reviews.md), [docs/README.md](../README.md), [docs/devops.md](../devops.md), [0008-ticket-system.md](../features/0008-ticket-system.md) |
| 0012 | [Ask Qodo once per PR](0012-qodo-once-per-pr.md) | #31 | [docs/devops.md](../devops.md), [0003-refine-ticket-skill.md](../features/0003-refine-ticket-skill.md), [0007-agent-runner.md](../features/0007-agent-runner.md), [0010-agent-pr-reviews.md](../features/0010-agent-pr-reviews.md) |
| 0013 | [The runner reviews its PRs with our agents](0013-agent-review-rounds.md) | #33 | [0007-agent-runner.md](../features/0007-agent-runner.md), [0010-agent-pr-reviews.md](../features/0010-agent-pr-reviews.md), [docs/devops.md](../devops.md), [docs/README.md](../README.md) |
| 0014 | [The runner asks Qodo to review its PRs](0014-agent-asks-qodo.md) | #36 | [0007-agent-runner.md](../features/0007-agent-runner.md), [docs/devops.md](../devops.md), [docs/README.md](../README.md) |
| 0015 | [Start the runner on a timer](0015-agent-timer.md) | #38 | [0007-agent-runner.md](../features/0007-agent-runner.md), [docs/devops.md](../devops.md), [docs/README.md](../README.md) |
| 0004 | [Delete expired session rows](0004-delete-expired-sessions.md) | #39 | [0001-accounts.md](../features/0001-accounts.md), [docs/devops.md](../devops.md) |
