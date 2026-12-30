### Upgrade notes

- Only if you ran `masc-browser` from a build of `main` before this change: run
  `masc-browser quit` before you install. The new program cannot end a browser
  that the older one started, and it does not read the task spaces that one
  saved. Sign-ins stay. No release has had the older one.

### Changed

- MASC's own browser (`masc-browser`) works a page with the public SDK of ego
  lite in place of Playwright. Playwright listened to the console of every page,
  which a site can notice; the SDK does not. Clicks, waits, locators and events
  are now those of ego lite. In a window a paste goes through the clipboard. On
  macOS what was in yours is put back afterwards, as ego lite does. On Linux the
  pasted content stays in the clipboard of that screen.
