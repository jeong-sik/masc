### Added

- A public radio receiver started with `--packages <base>/.masc/packages/.<installation>.published` replaces itself with the published one when a publish changes its code. It first checks that the new receiver loads, then takes over in the same process without refusing a connection.
