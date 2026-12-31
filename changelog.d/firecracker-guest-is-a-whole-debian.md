### Changed

- A managed Firecracker VM runs a whole minimal Debian with curl, git, Python
  and ripgrep. The image used to hold a hand-picked list of programs and
  libraries, so scripts and downloaded programs failed on whatever the list had
  missed. The official Node.js build did not start, for one. An update that
  changes the image downloads Debian packages and takes a few minutes. A worker
  that is already set up gets the new image when you update its service and
  guest on the Sandboxes page.
