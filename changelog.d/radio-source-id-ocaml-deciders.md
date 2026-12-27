### Fixed

- Include the bundled OCaml radio decider sources (`bin/masc_radio_decide.ml`, `bin/masc_radio_recording.ml`) and their transitive Dune libraries in `scripts/lib/radio-source-id.sh`, fail closed to `None` in `--ocaml` builds whenever shipped radio inputs or decider build rules have uncommitted changes, embed that source ID in both decider binaries via `--source-id` (`masc.radio_source`), and verify each staged decider binary against HEAD's radio source ID in `scripts/install-radio.py` so stale or dirty decider binaries cannot be published as `radio_version = "same"`.
