### Fixed

- Usage & Cost counted a request whose provider reported no cost as $0.00 when it was not the last one of its turn. An hour with nothing but such requests now has no cost instead of a zero.

### Changed

- Usage & Cost draws no empty chart. While no model reports a cost, as with subscription accounts, one line says so, and the Keeper table leaves out its cost column.
- The Keeper table's 「비용 발생」 filter is gone. Sorting by cost puts the same Keepers first.
