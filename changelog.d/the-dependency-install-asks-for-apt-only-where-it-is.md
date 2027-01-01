### Fixed

- `scripts/opam-pin-external-deps.sh --install` no longer stops at a `sudo` password prompt on a Mac. It refreshed the apt package index on every machine; now it does so only where `apt-get` exists.
