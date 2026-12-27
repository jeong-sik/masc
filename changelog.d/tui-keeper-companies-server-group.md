### Fixed

- TUI Fleet, Spend, and Palette now group Keepers strictly by the server `group` field (falling back to `Other` when absent or blank), matching the Dashboard. Removed the dash-prefix count heuristic that spontaneously grouped two ungrouped Keepers sharing a name prefix into a synthetic company.
