### Added

- A Keeper on an SSH machine can now see which registered endpoint is a Firecracker VM. `keeper_lane_status` gives each endpoint a `kind`, and the `endpoint` argument of `Execute` says when a VM suits the call. Naming the endpoint starts that Keeper's own VM for the call. Keepers in Docker or a microVM still cannot name another endpoint.
