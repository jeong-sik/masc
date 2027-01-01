### Changed

- `scripts/install-local-build.sh` checks before the build that Apple Container
  (Mac) or Docker (Linux) is running when the workspace's guest exec shim has to
  be rebuilt. It used to stop only after the build. The source install guide
  says how to update an installed masc and what to do when an install stops.
