### Changed

- `masc_agent_timeline` reads the activity events from the newest row back and stops when it has its answer, instead of loading every stored day. It says how many stored rows it could not read, and answers with an error when the activity store does not open. The `include_board` argument, which did nothing, is gone.
