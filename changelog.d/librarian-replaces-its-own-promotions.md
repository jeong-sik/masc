### Upgrade notes

- Going back to an earlier version: it cannot read a Memory journal line whose
  promotion has `replaces`. When that line is the last one, that Keeper's
  Librarian stops with `log_unreadable`. When it is an earlier one, what the
  line removed is missing from the Keeper's memory history.
- A Librarian question that shows Memory has one more line, `shared:`. On one
  live workspace it added about 6 KB for the median Keeper and 37 KB for the
  largest.

### Fixed

- A Keeper's Librarian now sees what it already shared to World Memory, and
  replaces it when the Keeper's own memory was corrected. It used to add a
  reworded copy beside the earlier one. A replacement keeps the scope of what
  it replaces.
