### Upgrade notes

- A workspace that attached a permission set to a person, or revised one, does not start once after this upgrade, because its external store has no answer for those records. `masc auth status` says so and prints `masc auth recover --accept-head HASH`, which accepts the log. A workspace that never did starts as before.
- Once a set was attached or revised with this build, an earlier build does not start on the workspace. Going back needs a copy of `<base-path>/.masc` and `~/.config/masc/authz-stores/` from before.

### Fixed

- Putting an old `.masc` in place no longer gives a Member back what a permission set took away. Attaching or revising a set is now also written to the store outside the workspace.
