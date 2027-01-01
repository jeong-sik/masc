### Changed

- On a Mac, `scripts/install-local-build.sh` and `scripts/remote-ssh/build-shim.sh`
  build the guest exec shim in Apple Container, so installing from source no
  longer needs Docker there. The VM that prepares the builder image uses
  `[sandbox] microvm_dns`. Linux still builds it in Docker.
