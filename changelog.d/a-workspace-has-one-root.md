### Upgrade notes

- `masc_start` takes no `path` any more, and a call that sends one is refused.
  Take `path=` out of the instructions you give your agents. The workspace is
  the one the server was started with, and the answer names it.
- A command that works on an existing workspace refuses a `--base-path` folder
  that is not there, with exit code 124. A script that let `masc login` or
  `masc mcp-config` make the folder has to make it first, with `masc init` or
  `mkdir`.
- `install.sh --uninstall --purge-data` also deletes what masc keeps for that
  workspace in `~/.config/masc`: its install record, its authorization store
  and the folders of its Keepers' official clients, with the files Keepers have
  there. Run it as the user, and with the `XDG_CONFIG_HOME`, that the server ran
  with, while the workspace folder still exists. API keys saved in setup stay.
  It removes nothing when the path has a blank at either end, a newline in it, or
  a `..` that leads elsewhere because of a link: masc would read such a path as
  another folder.
- `masc-checkpoint-purge` and `masc-candle-grant` without `--base` use the
  workspace of the current folder before the recorded default, and stop when
  there is neither. `--base` is the folder as written, no longer the root of the
  Git repository around it. A script that runs them inside one workspace for
  another has to name it. Both print the workspace they used, as
  `workspace: <path>`.
- `masc-exec-ssh-bootstrap` without `--base-path` finds the workspace as every
  masc command does, and stops when there is none. It also stops when the
  workspace it was given has no `runtime.toml`.
- The deployment gate refuses a folder without `.masc/config` on every run. Pass
  `--allow-empty-workspace` for a workspace that is new on purpose.
- The cleanup commands of `masc-deployment-preflight-helper` are refused for the
  `.masc` folder of a workspace while its server runs, as they are for the
  workspace itself. Stop the server first.
- On macOS, a workspace that was first started under a path beginning with
  `/System/Volumes/Data/` is refused at start, because masc now goes by the
  short name of the same folder. You have one if
  `grep -l /System/Volumes/Data ~/.config/masc/authz-install-*.json` shows a
  file. The refusal says which path to write as the `base_path` of that file and
  what to rename the file to. The authorization store stays where it is. Its
  Keepers start with new folders for their official clients and with new microVM
  work volumes, because those are named after the path too. The old ones are kept.

### Fixed

- A new workspace starts again in a folder whose data was removed with
  `--purge-data`. The install record that stayed behind made it look like an
  older copy, and neither `masc login` nor `masc start` accepted it.
- `install.sh` no longer takes an option for the value of the one before it.
  `--uninstall --base-path --dry-run` uninstalled for real. Write a folder whose
  name begins with `-` as `./-name`.
- One workspace folder is one workspace however it is written: through a link,
  as its `.masc` folder, or on macOS under `/System/Volumes/Data`. Some commands
  took these for another place. `masc stop` said that nothing was running, and
  `vision-kept-maintenance` could delete images that Keepers still use.
- `masc login`, `masc mcp-config` and `masc workspace-connection --save` no
  longer make a folder from a mistyped name. The first two started a new
  installation there and reported success.
- `masc-checkpoint-purge` started inside a workspace no longer rewrites the
  conversation of a Keeper with the same name in the default workspace.
- `masc-tui` starts a server only for a workspace it found, and says why when it
  found none. It took the current folder instead, which would have become a new
  workspace.
- `masc_start` no longer answers that it works in the folder it was given while
  the task goes into the workspace of the server.
- The deployment gate no longer passes a wrong folder on its second run, and it
  follows a link to a workspace.
- `masc-exec-ssh-bootstrap` no longer prepares an endpoint that only the default
  workspace declares when another workspace is named.

### Changed

- The offline screen of `masc-tui` shows why the server could not be started
  until a server answers. Without a workspace, its log goes to the system's
  temporary folder.
- `masc voice-verify` without a workspace reads the voice settings of the
  current folder only.
