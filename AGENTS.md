# MASC Agent Instructions

## Required Contract

- Before planning or changing MASC, read `docs/constitution.xml` in full.
- System, developer, and explicit user instructions take precedence over `<execution_protocol>`, which does not relax safety, scope, destructive-action, or evidence-honesty rules.
- `main` is squash-only. Keep feature branches and stacks linear off `main`, and resolve conflicts by rebasing and pushing with `--force-with-lease` (never `git merge` into a feature or stack branch). When working with Native GitHub Stacks, follow `docs/guides/NATIVE-GITHUB-STACKS.md` and inspect REST `stack` metadata before judging a non-main `baseRefName`.
- Follow `docs/guides/WORKSPACE-STORAGE.md` when placing generated output. Proof (logs, measurements, screenshots) goes in the PR body and CI artifacts, not in the repository.
- Keep this file as a thin entrypoint. Do not duplicate the full constitution here.

## Keeper Runtime Boundary

- `docs/constitution.xml` is a product and development contract, not a Keeper runtime system prompt.
- The shared Keeper runtime prompt is `config/prompts/keeper.md`. Per-Keeper behavior also comes from `<base-path>/.masc/config/keepers/<name>.toml` `keeper.instructions`.
- Edit the contract and runtime prompts independently; changing one does not implicitly change the other.
- For PR requests, assignments and verdicts, follow `.agents/skills/masc-pr-patrol/SKILL.md`. Relay the question and its sources. An author's assignment describes that session's work. Attribute a direction to the operator only within the scope of their original decision.
- Ordinary PRs require current-head independent source review. A session that authored commits cannot approve its own PR. Release/Tag verdicts also require completed full CI for that head.
- Leave full builds and test suites to remote CI. On the operator's shared machine, a small check of the change, such as building one target or running the affected test file, is allowed when the host has capacity. Containers on that host share the same CPU with the server and Keepers. Local checks cannot replace independent review or Release/Tag CI.
