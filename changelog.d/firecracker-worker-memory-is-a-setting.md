### Added

- `sandbox.firecracker_worker_memory` sets the memory of the Linux worker that runs Firecracker guests on a Mac. It is on the Sandbox settings page and in `runtime.toml`. Linux keeps 1 GiB and the two guests split the rest, so `"4g"` gives each guest 1.5 GiB. An existing worker follows a value written there at the next run check, or when the server starts a stopped worker. The run check does not start while a guest is running. It closes the workspace service and turns the worker off and on, and new requests to that pool fail meanwhile. If the Mac cannot give the size, the worker stays off with the size it had: write a smaller value or remove the line, and run the check again. Without a value, an existing worker keeps its size.

### Changed

- The run check starts the workspace service of a managed Firecracker worker when it is stopped.
- A newly set up Firecracker worker still has 3 GiB, and each of its guests now gets 1 GiB instead of 512 MiB.

### Fixed

- A Keeper on a Linux host with Firecracker and `network_mode = "policy"` boots again. The launcher refused the new name of the server's private proxy socket.

### Upgrade notes

- Remove `sandbox.firecracker_worker_memory` from `runtime.toml` before going back to an earlier build, which refuses a key it does not know.
