# masc Roadmap

> Updated: 2026-12-15

A planning view, not a release promise. The operating model behind it
(labels, priority, pull-request and release rules) is
[docs/PRODUCT-OPERATING-PLAN.md](docs/PRODUCT-OPERATING-PLAN.md).

## Scope

`masc` is a harness for running several coding agents against one repository.

| Level | Surface | Meaning |
|---|---|---|
| Front door | The TUI and the MCP workspace | What a user meets first, and what a release must not break |
| Supporting | Keepers, sandboxes, the Gate | Advanced paths; behaviour depends on runtime and configuration |
| Maintained | Dashboard | Kept building, type-checked, and truthful. Proposal A+ renewal is tracked in #54554. |
| Deferred | Extraction, cluster mode, broad architecture cleanup | Visible, not scheduled |

## Release train

The cut date holds and scope varies.

The cut order for each train is: freeze, `release/v0.y.0`, version bump and
changelog assembly, release candidate (`v0.y.0-rc*`), an independent release
approval bound to the exact head SHA and completed full Release/Tag CI run,
tag, and publish check.

## Version train 0.84–0.87 (confirmed 2026-12-15)

One minor per week. `0.y.0` opens one promise; `0.y.z` stabilizes it. The
date holds; items that miss the gate move to the next tag and `main` keeps
merging. Only the next band is fixed per version; later bands carry direction
and end conditions only.

| Version | Date | Promise | GitHub milestone |
|---|---|---|---|
| 0.84.0 | 2026-12-18 | A Keeper works through the Slack, Google, and Atlassian accounts it has connected, choosing the account per call (#59460, #59466, #59472, #59492) | 0.84.0 (#19) |
| 0.85.0 | 2026-12-25 | A turn does not lose its tools or spin on provider refusal (#59455, #58306, #58097) | 0.85.0 (#20) |
| 0.86.0 | 2027-01-01 | Shutdown and restart do not stall the Keeper (#49684, #57004, #59302, #57721) | 0.86.0 (#21) |
| 0.87.0 | 2027-01-08 | Elicitation, Tasks polling, and lazy skill loading work from an external MCP client (#55793), and a Keeper that published a Skill can re-read its own body to fix it | 0.87.0 (#22) |

Radio (#58769) and music (#55266, #55251) ride a train when ready; they do
not delay a cut.

## Where the backlog comes from

Every issue carries a `masc-triage` block, and its `impact` axis ranks the
backlog: `breaks-continuity`, then `breaks-collab`, `blinds-operator`,
`degrades`, `internal`. `must-do: true` marks what breaks the product promise
now.

The live list is
[open `must-do` issues](https://github.com/jeong-sik/masc/issues?q=is%3Aissue+is%3Aopen+label%3Amust-do).
This file names groups and examples from it; the query is the source.

## Now

Open `must-do` issues, grouped. Numbers are issues.

- **Sandbox truth.** #33492 (the microvm adapter cannot express
  drop-all-capabilities and read-only rootfs on `msb`).
- **Operator visibility.** #32747 (a Gate record shows the pre-routing command).
- **Verification.** #31629 (launcher provenance for verifier-grade proof).

## Next

- TUI: make every operator action reachable without the dashboard. Tool,
  memory, and repository inspection remain part of that work.
- Dashboard: the November 24 Proposal A+ retirement removes the IDE shell and
  the top-level Lab diagnostics surface, along with the browser's Office
  converters and diagram engines. Runtime Tools, Knowledge Memory, and Infra
  Repos are planned in the same Native Stack. The renewal scope is tracked in
  #54554.
- microVM backends beyond `apple_container`: `microsandbox` boot,
  `nerdctl_kata` measured on a Linux host, `network_mode = "policy"` on more
  than one backend.
- Auth and API contract for non-local operation.
- Verifier and delegation: turn-budget reliability, and the runtime and model
  visible in proof.
- Read-only diagnosis bundles for operators.

## Later

- Extraction and package separation: `masc-games`, the kitchen-sink breakup,
  large module decomposition.
- Deep Eio and architecture cleanup: less global mutable state,
  actor and message-passing conversions, interface and error-pipeline
  refactors.
- Distribution and platform work: cluster mode, a chaos framework.

## Release lane rules

- The active line is pre-1.0: `0.y.0` opens a user-visible train and `0.y.z`
  stabilizes it.
- `1.0.0` does not open until the TUI, the MCP workspace, and release truth
  hold without caveats.
- `v2.*` tags are audit history only.
- No `0.y.0` tag while that train's entry-condition issues remain open. The
  milestone is the list, not the label: an issue blocks the tag when it sits on
  that train's GitHub milestone. The label states the risk; putting the issue
  on that milestone is the separate act that makes it block. Other `must-do`
  issues do not block a tag; they stay ordered by `impact/*` in the backlog.
- `0.y.z` tags are date-fixed and scope-variable: the cut date holds and
  whatever has not passed the gates moves to the next tag.
- No tag while version truth is broken across `dune-project`, `masc.opam`,
  and `CHANGELOG.md`.
- The backlog is ordered by `impact/*`.

## References

- [CHANGELOG.md](CHANGELOG.md), release by release
- [docs/PRODUCT-OPERATING-PLAN.md](docs/PRODUCT-OPERATING-PLAN.md)
- [docs/spec/SPEC-INDEX.md](docs/spec/SPEC-INDEX.md)
