### Added

- `sandbox.firecracker_worker_memory` sets the memory of the Linux worker that runs Firecracker guests on a Mac. It is on the Sandbox settings page and in `runtime.toml`. Linux keeps 1 GiB and the two guests split the rest, so `"4g"` gives each guest 1.5 GiB. An existing worker follows a value written there at the next run check, which turns the worker off and on and does not start while a guest is running, or when the server starts a stopped worker. Without a value, an existing worker keeps its size.

### Changed

- A newly set up Firecracker worker still has 3 GiB, and each of its guests now gets 1 GiB instead of 512 MiB.
