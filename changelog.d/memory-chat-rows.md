### Changed

- A Keeper reply can show which OpenAI Chat Completions or GLM Chat
  message carried an archived memory. A split tool result links back to
  each of its messages. Older replies without positions stay readable.
  The default reply format and Anthropic Messages rows are unchanged.
- OCaml callers reading `Request_wire_observer.observation.message_rows` or
  `Complete_common.serialized_http_request.message_rows` now match
  `Some (Grouped rows)`, `Some (Chat rows)` or `None`. The opt-in reply
  reader accepts a `chat` object alongside the existing array format.
