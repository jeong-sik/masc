### Added

- The OCaml radio sender reserves one call per destination. It rechecks the recipient before sending and lets a live request interrupt a preparation on the same line. An interrupted preparation cannot be retried, but a receipt can still confirm its delivery. A retry keeps any story hint that may already have reached its recipient.
