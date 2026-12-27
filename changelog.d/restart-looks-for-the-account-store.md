### Fixed

- `masc restart` leaves the running server in place when it does not find the install record or the external store through its `XDG_CONFIG_HOME` and `HOME`, and names the folder it looked in. It used to stop the server first, and the new one did not start.
