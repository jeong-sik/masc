### Upgrade notes

- Once an invitation or an allowlist entry names a permission set, or an Admin has attached a set to a Member who had one, a server of 0.92.0 or older refuses `<base>/.masc/auth/authz.jsonl` and does not start.

### Added

- An invitation of a Member and an allowlist entry can name a permission set. The person has it from their first request on. A set could only be put on somebody who had already joined with the whole Member role.

### Changed

- An Admin puts another permission set on a Member with one request. The person does not get the whole role in between.
- A permission set that an open invitation or an allowlist entry names cannot be deleted. The answer lists them.
