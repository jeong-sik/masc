### Changed

- Schedules: a finished schedule is stored in `.masc/schedules-finished.json`. `.masc/schedules.json` holds only the schedules that can still run, so each step of an occurrence writes those alone. The first write moves what has already finished. An earlier build started on the same workspace does not show the finished schedules that moved.
