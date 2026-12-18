### Upgrade notes

- Chat history rows now keep two fields an older build does not know:
  `sender_workspace_id` on Slack rows (#60528) and `dashboard_sender` on
  dashboard rows. A build older than this release refuses such a row, and a
  Keeper whose history holds one then refuses every later delivery. Roll back
  only to a build that has both fields. (#PENDING)

### Changed

- `keeper_surface_read` now names the writer of a dashboard row: the chat
  history keeps the person the route verified (`dashboard_sender`), and the
  row's `writer` is `principal` for that person's own turn and
  `linked_person` for another. A dashboard row written before keeps none and
  still reads as `unknown`, as does one sent with a service credential.
  A stored value that is not a user id, or one on a line that is not an
  owner's, is reported; the fail-closed reads of that Keeper's history (the
  dashboard history page among them) refuse it, as they refuse an unknown
  `speaker_authority`, and the other reads keep the line without it.
  (#PENDING)
