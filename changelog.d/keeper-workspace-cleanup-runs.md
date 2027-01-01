### Upgrade notes

- **Files in the workspace of a Remote_ssh Keeper can be deleted for good.** The
  hourly storage cleanup runs again, about a minute after the new version
  starts. No server of the last versions started it. In the workspaces of the
  operator's Remote_ssh Keepers it deletes files and folders outside every git
  repository that did not change for two days. Reading a file does not keep it.
  An old folder inside a folder that changed within two days goes too, unless
  the outer folder is a git repository or a Dune project. What a live process
  uses stays.
- Before you start the new version, move the files that you want to keep out of
  those workspaces, or set `remote = false` under `[workspace_cleanup]` in
  `runtime.toml`. That turns the cleanup of these workspaces off and lists
  nothing. To see what would go, run the report in
  `docs/guides/KEEPER-VM-BUILD-CLEANUP.md` on the endpoint, then turn it on.
- A git repository that did not change for two days goes as well, unless it
  has a stash, a change that was not committed, an untracked file or a commit
  that its remote does not have. Files that `.gitignore` names go with it, such
  as a local `.env`. An entry whose name starts with a dot stays.
- The same cleanup deletes Dune build output untouched for a day in Apple
  guests. `builds = false` turns that off.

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
