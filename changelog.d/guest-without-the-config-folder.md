### Fixed

- Docker containers and microVM guests no longer get the server's configuration folder. Nothing in a sandbox needs it. A command that read `/tmp/masc-runtime/.masc/config` no longer finds it. A Keeper gets a new container, or a new microVM guest, the next time it runs a command in its sandbox. The old microVM guest stays until then. An old Docker container stays after that too, with the folder still mounted: remove it with `masc_keeper_sandbox_stop` and `container_kind` `all`. That removes the new containers as well, and the next command makes them again.
