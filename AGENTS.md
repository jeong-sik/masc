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
- Ordinary PRs require current-head independent source review (the session that authored commits does not approve its own PR); Release/Tag verdicts additionally require completed full CI for that head. Leave builds, type checks, and tests to CI; do not run them on the operator's machine, where the server and the Keepers wait for the same processors.
