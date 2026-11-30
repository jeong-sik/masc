#!/usr/bin/env bash
# Sourced by the two CI steps that call `opam install`:
# scripts/opam-pin-external-deps.sh --install and
# .github/actions/install-ocaml-deps/install.sh.
#
# A switch restored from the cache was built on a runner that had its system
# packages. When a fresh runner lacks a conf-* package's depexts, opam marks
# that conf package for a rebuild and fetches them from the apt mirror on
# every run; the run fails whenever the mirror does not answer (issue
# #51372). A job that only type-checks uses none of them: it sets
# MASC_SYSTEM_PACKAGES_ON_RESTORED_SWITCH=skip,
# and its steps first ask opam to build what the lock changed without
# looking for system packages (--no-depexts). When that install fails, the
# step installs them as it does everywhere else.
#
# opam records in the switch the packages it was told not to look for, so
# this is only for a run that restores the cache and never saves it:
# setup-ocaml-toolchain sets MASC_OPAM_SWITCH_RESTORE_ONLY=true then.
opam_may_skip_system_packages() {
  [ "${MASC_SYSTEM_PACKAGES_ON_RESTORED_SWITCH:-install}" = "skip" ] \
    && [ "${MASC_OPAM_SWITCH_RESTORE_ONLY:-}" = "true" ]
}
