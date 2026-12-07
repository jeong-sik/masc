### Fixed

- `test_runtime_agent_streaming_capability` passes again: the completed-media cases now look up the generated media reference in Attachment_store, under its canonical `/api/v1/attachments/att_<sha256>` URL, instead of the legacy media directory token that #55194 retired. Seven cases had been failing with "generated media reference does not name stored bytes". This changes only the test (#PRNUM).
