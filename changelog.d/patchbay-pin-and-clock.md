### Fixed

- Patchbay rechecks the pinned Keeper when reading another recipient. It keeps an already measured wait if older history cannot be read and flags clock reversals at the edge of the first page. A fresh Fork view can recover if the server changed before its first live update.
