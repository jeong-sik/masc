### Upgrade notes

- Going back to an earlier version: it refuses the settings of a Keeper that
  have `mac_apps` in `[keeper.tools]`, so take that line out first. It also
  reports `.masc/config/lane-addons/mac-apps.toml`, which names a package that
  it does not carry. Deleting the file ends that.

### Added

- Keepers can use the apps of the Mac that masc runs on. The `mac-apps` Lane
  Add-on gives them `mac_windows`, `mac_look` and `mac_run`: one call does
  several steps in a window (click, fill, type, drag, choose from menus, wait),
  shows the window in between and at the end, and says what each step did. The
  app stays behind whatever is in front, or in the space that it is in, as when
  it fills the screen. It needs macOS 26, and the Accessibility
  and Screen & System Audio Recording permissions for the app that masc was
  started in. An install on a Mac declares the package, and no Keeper gets the
  tools before an admin turns `맥 앱 쓰기` on in its settings
  (`[keeper.tools] mac_apps = true`). See `docs/guides/mac-apps.md`.
- Every `mac_run` is approved before it starts, wherever the work came from and
  whatever the Keeper's approval settings say. The approval model reads it first
  and a person decides what it leaves open. Both read the names of the app and of
  what is pressed.
- `world.tools.callers` of an Add-on takes `"keeper_with_mac_apps"`: its tools go
  only to the Keepers with that setting, no other Keeper carries its Skills, and
  each call of a tool that is not in `read_tools` is approved. An Add-on worker can
  say what the numbers in such a call stand for, with a `lane_explain` tool.
- An Add-on tool can say that a picture is for the Keeper alone, with MCP's
  `annotations.audience`. The call still shows it, and the reply does not attach it.
- An argument that is wrong inside a list is named with its place in the list,
  as in `steps #3 text`, in the refusals of Add-on workers that masc carries.

### Known issues

- When masc is killed during a `mac_run`, the worker process of `mac-apps` can
  stay behind.
