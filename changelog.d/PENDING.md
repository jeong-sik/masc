### Changed

- `keeper_surface_read` now names the writer of a dashboard row: the chat
  history keeps the person the route verified (`dashboard_sender`), and the
  row's `writer` is `principal` for that person's own turn and
  `linked_person` for another. A dashboard row written before keeps none and
  still reads as `unknown`, as does one sent with a service credential.
  (#PENDING)
