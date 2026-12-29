### Fixed

- A worker can receive a ready host result behind 64 pages of waiting requests.
  The host remembers where it stopped and gives actions and observations a turn
  before continuing a large listing.
