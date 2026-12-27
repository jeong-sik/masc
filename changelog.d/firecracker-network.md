### Added

- Firecracker Keepers can select `network_mode = "policy"` at creation or in settings. The guest has no network interface beyond loopback. An authenticated CONNECT proxy over vsock checks the Keeper's allowlist on each request. Only `inherit` needs a dedicated TAP.
