### Fixed

- A Docker Keeper that runs a command in a directory that does not exist now
  gets a refusal naming the directories that are there. Before, its turn ended
  with an unknown outcome.
- `masc voice-local-setup --model` no longer replaces a speech recognition
  endpoint named `whisper-local` that uses another provider: it says that the
  name is taken and writes nothing.
- Image generation now goes on with the next account when a client could not
  start, was not signed in or refused before it began; a host that may already
  have drawn still ends the attempt. Image reading follows the same rule.
- Speech and transcription requests now last as long as the endpoint's
  `timeout_seconds` or `[voice_bridge] http_request_timeout_sec` allows,
  instead of always ending after 30 seconds. The terminal UI waits for the
  transcript until the server answers or the person cancels.
- Audio declared with parameters, such as `audio/ogg; codecs=opus`, reaches
  transcription with the right file ending instead of `.bin`. A recording
  declared as `audio/m4a` is named `.m4a` on the voice route instead of
  `.webm`.
