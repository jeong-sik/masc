### Changed

- Grep's declaration names `cwd`, which its handler already read to resolve a relative `path`. Callers now see it in the schema, and a later closed schema keeps accepting it.
