### Fixed

- Usage & Cost counted a request whose provider reported no cost as $0.00 when it was not the last one of its turn. A model now has no cost for a stretch of the chart with such a request in it, also where another request in that stretch did report one, so the total of a model that reports its cost only sometimes can be lower than before. The screen says that the real cost can be higher.

### Changed

- Usage & Cost draws no empty chart. While no cost can be added up, as with subscription accounts, one line says so, and the Keeper table leaves out its cost column.
- The Keeper table's 「비용 발생」 filter is gone. Sorting by cost puts the same Keepers first.
