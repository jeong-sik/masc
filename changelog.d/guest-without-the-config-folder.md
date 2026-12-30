### Fixed

- Docker containers and microVM guests no longer get the server's configuration folder. Nothing in a sandbox needs it. A command that read `/tmp/masc-runtime/.masc/config` no longer finds it, and the containers and guests from before the upgrade are replaced.
