### Added

- The chat toolbar has a "코드 · 변경" button that opens the panel with a
  Keeper's code and changed files. It was reachable only after opening Debug.
  On a phone it is in the display menu. `⌘.` now always means Debug.

### Fixed

- The list of work folders beside a conversation lines up again. Its rows took
  their styles from the Files tab, which that panel does not load.

### Changed

- The changed files list groups work folders by where they are, and shows the
  name first with the branch below it. Checkouts in dot folders such as `.opam`
  are behind one row that says how many there are.
