### Added

- On macOS the server's `process_memory` log line also gives `footprint_mib`
  and `footprint_peak_mib`: the memory macOS charges to the server now, and
  the most since it started. `rss_mib` also counts memory that the server has
  freed and macOS has not taken back yet.
