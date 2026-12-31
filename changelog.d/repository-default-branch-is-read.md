### Upgrade notes

- Repositories in a settings file saved by an earlier server are refused,
  because they carry `default_branch`. Save the settings again from the
  upgraded server.
- `POST` and `PUT /api/v1/repositories` ignore `default_branch`, and the
  registration forms no longer ask for it. It is `null` in the answers and in
  GraphQL (`Repository.defaultBranch`) where the checkout does not record it,
  and `is_default` of its branches is then `null` too.
- An earlier server cannot read a repository whose default branch is not
  known: its row in `repositories.toml` has no `default_branch`. Before you go
  back to one, add the branch to those rows.

### Fixed

- The default branch of a registered repository is read from its checkout. A
  repository found by a scan, or registered by its address alone, was listed
  with `main` whatever its default branch was, and was compared with `main` or
  not kept up to date. Branches listed wrongly are corrected when the server
  starts.
- **Changed files** in a Keeper's **Files** tab lists what was committed also
  where the Keeper's checkout does not record its default branch, if a
  registered repository with the same address does.
