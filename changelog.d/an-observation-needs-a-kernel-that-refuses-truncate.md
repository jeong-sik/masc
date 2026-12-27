### Fixed

- A command that only observes no longer runs on a sandbox endpoint whose Linux
  kernel is older than 6.2. Such a kernel lets a program empty a file through
  the box that refuses writes. The shim there stops offering `observe`, and the
  request goes through the usual review. An SSH endpoint gets this when its shim
  is replaced.
