### Changed

- Load primary and companion executable definitions from `scripts/release-companions.json` in `scripts/install-local-build.sh` instead of hardcoding companion build targets and install lists, and verify parity across `scripts/install.sh` and `scripts/install-local-build.sh` in CI (`scripts/tests/test_install_companions_ssot.py` and `test/test_release_companion_consistency.py`).
