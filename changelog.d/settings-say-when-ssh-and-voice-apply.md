### Fixed

- Settings: SSH servers, voice and the hosts a Keeper may reach say that a save applies at once. They are read again at each use, and the screen asked for a restart of the server. So did a service or a model order that somebody had named `server`, `pool` or another word the screen took for a part of the server.
- Settings: a saved Skill setting (the list Keepers are shown, where Skills are looked for, the read limit) applies to the next turn. Saving one from a settings screen left the running server on the old list until a restart, while the runtime.toml editor already applied it.
