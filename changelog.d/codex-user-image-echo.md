### Fixed

- A Keeper can receive the answer to a Codex turn when the inline images
  repeated in a user message fill the ordinary 8 MiB line buffer. The extra
  space covers only the images sent on that turn. Replies and tool requests
  keep their existing limit.
