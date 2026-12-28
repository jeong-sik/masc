### Added

- The OCaml radio store tracks unopened editor invitations for the life of a station connection. A new controller can replace a confirmed invitation once, after the store rechecks the draft, receipt and editor queue. The running worker does not yet use this option.
