### Changed

- The `clientId` of a browser task space and the `tabId` of a page in it stay the
  same when MASC or the space's worker starts again. They were new after every
  restart, so a Keeper that went on with the ones it had was refused with
  `selected_client_disconnected`. They change when the space is made anew, when
  ego lite starts again, and when the folder of MASC's own browser is made anew.
- `adopt_tab` needs `expectedUrl`, the URL the tab was observed at, and answers
  the tab's new `tabId`. So does `release_tab`. A tab that no agent manages still
  has a number of one connection only.

### Fixed

- A browser command that came in the moment a space was listed ended the new
  connection ("received input before attachment"). A space is now listed only
  once its worker serves it.
- `selected_client_disconnected` told a Keeper to look for its space among the
  connections, where it is not after a restart. It now says how the space is
  connected again: `BrowserTabs` without `clientId` for a Keeper's own space,
  `open_space` with its name for a space opened that way, and `take_over` with
  `lane=live` and no `clientId` for a space the operator declared.

### Removed

- `pageLabel` of `adopt_tab`. The browser names the page, and the number in that
  name is its `tabId`.

### Upgrade notes

- Run `masc-browser quit` once after the upgrade if connections to MASC's own
  browser fail. A browser that an earlier version started cannot say which spaces
  its numbers mean. It ends by itself at the next connection, unless another
  script is connected to it or a person has a tab in it. Sign-ins and spaces are
  kept.
- Resolve pending approvals of Codex and ACP Keepers that use browser tools before
  upgrading: the browser tool definitions changed, so their waiting conversations
  start over.
