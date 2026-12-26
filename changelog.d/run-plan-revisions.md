### Fixed

- Each task plan update now has a revision that another Keeper can read with
  `masc_run_get`. A failed write to the run record can no longer make the
  tool return plan text that differs from the selected record.
