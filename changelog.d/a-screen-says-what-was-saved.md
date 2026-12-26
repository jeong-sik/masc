### Fixed

- Deleting a Skill (`DELETE /api/v1/skills/editor`) says in `audit_status` when its audit row may be missing, as creating and saving do. It answered as if the row had been written.
