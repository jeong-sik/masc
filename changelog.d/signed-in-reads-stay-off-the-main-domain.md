### Performance

- Thirteen GraphQL reads with large answers, such as prompts, model settings, connectors, presets and the task loop, are read and filled on a worker. Other Keepers and screens no longer wait while the answer is built.
- A signed-in GET no longer decodes and rebuilds its whole query to drop a token from it. TUI requests that carry a long GraphQL document in the address are lighter on the main domain.
