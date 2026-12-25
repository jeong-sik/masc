### Fixed

- Server shutdown ends the ACP host of a running turn (Vibe, Muse, Kimi, agy) at once, as it already did for Claude Code and Codex. The host used to keep its five-second grace, which took half of the ten seconds a stop has.
