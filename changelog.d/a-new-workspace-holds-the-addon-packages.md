### Fixed

- `masc init` and `masc setup` write the Add-on packages this masc carries into the workspace. A workspace made after the installation had none, so the Dashboard offered no built-in package to register until `masc carried-addon-setup` was run by hand. A package that cannot be written is named and does not stop the command.
