### Changed

- The design board opens without waiting for the list of all plugins. While its worker runs, it no
  longer reads that list again whenever some plugin wrote something down.
- The operator's port of Lane Add-ons takes `installation_id` and `addon_id` in place of a worker's
  `instance_id` and `expected_incarnation`, for a page that need not know which worker runs.
