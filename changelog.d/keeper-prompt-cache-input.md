### Fixed

- Received Prompts shows the cache read share of input tokens and distinguishes a partial hit from 100%. The selected turn separates the last request from the client's resolved session increment or turn total when available.
- Retrying a Keeper turn no longer displaces older turns from the prompt capture list. The memory summary follows the captured first round even while block text loads.
