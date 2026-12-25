### Upgrade notes

- Publish the radio package only after the server is 0.91.0 or later. An older server refuses a
  package that names `read_tools`.

### Fixed

- A Keeper is no longer asked about before it only looks at the station. The radio package now
  names its five tools that only read. Tools that speak, queue or edit are asked about as before.
