### Fixed

- `scripts/install-local-build.sh` updates the builtin Skills of the workspace. Only the release installer did, so after a local install Keepers went on reading the Skills of an earlier build until someone ran `masc init --skills-only`. A Skill edited since its installation is still kept.
