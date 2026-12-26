### Changed

- Judge a Keeper file in the settings editor by the check that loads it. A file that leaves `name` to its file name can be edited, and a `name` with spaces around it is refused.
- `/health?full=1` reports an unknown Keeper setting once, in `keeper_config_errors`. `keeper_config_unknown_key_count` and `keeper_config_unknown_keys` are gone.
