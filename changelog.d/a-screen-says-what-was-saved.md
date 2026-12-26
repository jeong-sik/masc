### Fixed

- Deleting a Skill (`DELETE /api/v1/skills/editor`) says in `audit_status` when its audit row may be missing, as creating and saving do. It answered as if the row had been written.
- The dashboard says when a Skill was saved but is not live yet, with the server's reason and what to do. It said "saved" in green, while Keepers went on without the new text. When another writer had changed the file in between, the next save there also replaced that text without a word.
