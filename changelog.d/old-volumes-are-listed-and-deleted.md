### Added

- The operator tool `masc_sandbox_old_volumes` lists the Apple container volumes that Keepers of a workspace no longer start on, with their size, the workspaces named on them and what keeps each from being deleted. It deletes only the volumes named in `delete`, and judges each again right before. A volume that names no workspace, or one that has not left, is kept. A workspace whose folder is missing also keeps its volume, until the operator names it in `gone_workspace`.

### Changed

- Removing a Keeper now also writes on its older Apple work volume (`masc-keeper-work-<name>`) that this workspace left it, when the workspace was named there.
