### Added

- Keepers can use the apps of the Mac that masc runs on. The `mac-apps` Lane
  Add-on gives them `mac_windows`, `mac_look` and `mac_run`: one call does
  several steps in a window (click, fill, type, drag, choose from menus, wait),
  shows the window in between and at the end, and says what each step did. The
  app stays behind whatever is in front. It needs macOS 26, and the Accessibility
  and Screen & System Audio Recording permissions for the app that masc was
  started in. See `docs/guides/mac-apps.md`.
- An Add-on tool can say that a picture is for the Keeper alone, with MCP's
  `annotations.audience`. The call still shows it, and the reply does not attach it.
- An argument that is wrong inside a list is named with its place in the list,
  as in `steps #3 text`, in the refusals of Add-on workers that masc carries.
