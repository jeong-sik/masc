### Exempt

- Test-only: `test/masc_tui_v2/app/test_app.ml` `test_harness_followup_preserves_undrained_sample` (cmd_executor 24) now answers the first harnessHealth read with the GraphQL `data.harnessHealth` shape that `Wire_work.decode_harness_health` reads since #57836, instead of the old REST shape that failed to decode and left no first sample (#PRNUM).
