### Upgrade notes

- The hourly storage cleanup runs again. No server of the last versions
  started it. About a minute after the new version starts, it deletes build
  output untouched for a day in Apple guests, and workspace entries untouched
  for two days of the operator's Remote_ssh Keepers. To look first, set `builds = false` and `remote = false` under
  `[workspace_cleanup]` in `runtime.toml` before you start it.

### Changed

- The workspace cleanup keeps a git repository that has a change you did not
  commit or an untracked file. Before, such a repository went with its entry
  after two days without a change. A file outside every repository still goes,
  and files that `.gitignore` names, such as a local `.env`, do not keep a
  repository.
- A commit that only a local tag holds keeps its repository.
- A linked worktree is no longer kept because its main repository has a stash.
  Its branches and stashes stay in the main repository.
- Only the operator's Keepers are cleaned. A person's Keeper is left alone and
  counted in the log line of the pass.
- Remote_ssh workspaces are cleaned one after another.

### Fixed

- The workspace cleanup can tell which files are in use on the endpoint. It ran
  in a box that hides every other process, so it would have refused each time.
