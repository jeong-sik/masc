### Fixed

- An Apple container Keeper whose removal stopped before the Keeper was gone keeps its work volume. It used to be taken for a new Keeper of that name: its next boot put its own volume on the list of leftovers and started it empty on another one.
