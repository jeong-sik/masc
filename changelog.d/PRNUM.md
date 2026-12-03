### Fixed

- `masc_dos_screen` with no DOS machine loaded and nothing saved answers with
  the plain refusal again, without a JSON `data` envelope. Since #54417 the
  frame path attached the `core` field (and, with `include_ints`, the INT
  trail) to that refusal (#PRNUM).
- The `test_dos_tools` case "a pass is refused when the credentials do not
  list" makes one credential record unreadable instead of replacing the whole
  agents directory with a file, which the credential transaction now refuses
  before the pass gate runs (#PRNUM).
