### Added

- Firecracker Keepers can select `network_mode = "policy"` at creation or in settings. An authenticated CONNECT proxy over vsock checks the Keeper's allowlist on each request. The guest has only loopback. Upgrade the server, dashboard and terminal together. Both editors need the server's `policy_backends` list to offer network choices.
- In `inherit` mode, another Keeper using the same Firecracker store must release its TAP before a guest can take it over.
