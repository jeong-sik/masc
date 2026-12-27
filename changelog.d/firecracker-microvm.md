### Added

- Linux Keepers can select `microvm_backend = "firecracker"` to boot a local KVM guest from an imported kernel and root disk. Commands and file I/O use vsock. Each Keeper has a persistent ext4 work disk. Networking is off by default and requires a dedicated TAP for `inherit`.
