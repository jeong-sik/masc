### Added

- The Sandboxes page has a **VM internet** switch for the managed Firecracker
  workspace. One press opens the internet to every VM of the pool, and another
  closes it, from the next command on and without a restart. `curl`, `git` and
  package managers work. Addresses of this Mac and of private networks stay
  blocked. It is off until you turn it on. A worker that is already set up needs
  its service updated once from the same page.

### Changed

- The terminal of a managed Firecracker VM runs with the same access as the
  Keeper's own commands. It can open network sockets, so a local server started
  there works, and it no longer lists folders outside those a command can read.
- The VM image of the managed Firecracker workspace has git's https transport,
  the public certificate authorities and the C++ runtime libraries that
  downloaded programs such as Node.js need.
