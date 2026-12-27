### Upgrade notes

- An app that reads the open pull requests over GraphQL asks each repository for them. `repositoryPulls.repositories` is gone, and each item of `repositories` has its own `pulls` and `slug` (its name on GitHub, which `PullRequest.repoSlug` used to repeat). `repositoryPulls` keeps `reader`, `keepers` and `repositoriesError`, which say how the server reads GitHub.
- `Repository.syncInterval` and `Repository.codebase` are gone from GraphQL. `Repository.updatedAt` is null, not `0`, for a row of `repositories.toml` that could not be read.
- Install the TUI together with the server. An older TUI cannot read the repository list of this one.

### Changed

- The dashboard and the TUI read the repositories and their open pull requests in one request.
- A pull request whose checks, review or merge state the dashboard has no wording for stays in the table with the server's own word. It used to be left out and counted as unreadable.

### Fixed

- The repository page of the dashboard keeps its list, and the repository that is open, when a later read fails.
- After a repository is registered again under the same id with another address, the dashboard and the TUI no longer show the open pull requests of the address before.
