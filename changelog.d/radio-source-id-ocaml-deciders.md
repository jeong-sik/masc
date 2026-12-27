### Fixed

- Include the bundled OCaml radio decider sources (`bin/masc_radio_decide.ml`, `bin/masc_radio_recording.ml`) and their transitive Dune libraries in `scripts/lib/radio-source-id.sh` so decider-only changes invalidate the radio source ID instead of reporting `radio_version = "same"` on a stale published package.
