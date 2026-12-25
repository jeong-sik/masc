### Added

- The dashboard's Sandboxes tab and the TUI's sandbox summary show how many Apple container volumes the Keepers of a workspace left, and how much disk they take. The server reads them with its periodic volume report: shortly after it starts and then every six hours. A volume of the older name is not counted while the Keeper has not started, because it may still start on it. `masc_sandbox_old_volumes` says which of them can be deleted.
