### Added

- **The Models screen shows what an Add-on needs a model for before it has one.** An Add-on such as the quiz asks
  models to write or grade something, and until now each of these jobs was listed only once its table was in
  `runtime.toml`. Without the table the job waited and no screen said why. While the Add-on is on, such a job is now
  among the internal jobs in the dashboard and in the terminal. Choose a model for it there, or have it follow the
  default order, and the table is written.
