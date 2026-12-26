### Fixed

- When a link names a missing patch, Rack reports opening the first
  patch only when it actually falls back to it. An unfinished approval
  rule still opens on its own saved patch. If that patch was removed,
  Rack opens the linked patch without carrying over the unfinished rule.
