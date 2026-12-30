### Fixed

- An Apple Container Keeper with `network_mode = "policy"` no longer reaches host services that listen on all interfaces. Its guest has no network and one mounted socket, which leads to the Keeper's own proxy.

### Upgrade notes

- MASC no longer creates or removes `masc-egress-policy-*` networks. After the upgraded server has replaced the running `policy` guests, delete the ones that remain: list them with `container network list` and remove each with `container network delete <name>`.
