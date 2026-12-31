### Added

- The Sandboxes page has a **VM internet** switch for the managed Firecracker
  workspace. One press opens the internet to every VM of the pool, and another
  closes it and ends open connections, both at once and without a restart.
  `curl`, `git` and package managers work. Addresses of this Mac and of private
  networks stay blocked. It is off until you turn it on. A worker that is
  already set up needs its service updated once from the same page.

### Changed

- The terminal of a managed Firecracker VM can open network sockets, so a local
  server started there works, and it no longer lists folders outside those a
  Keeper's command can read.
- The VM image of the managed Firecracker workspace has git's https transport,
  the public certificate authorities and the C++ runtime libraries that
  downloaded programs such as Node.js need.
- Updating the Linux worker of the managed workspace leaves a VM image that you
  named in its settings. Only an image that MASC made follows the build.

### Upgrade notes

- Turn the **VM internet** switch off before you go back to an earlier MASC. That
  version refuses the setting, and removing the line by hand leaves the VMs open.
  The Firecracker guide has the command that closes them.
