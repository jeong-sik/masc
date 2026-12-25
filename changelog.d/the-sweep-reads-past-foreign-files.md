### Fixed

- The daily scan for unreferenced tool results, and the offline
  `tool-blob-maintenance` and `media-reading-maintenance` commands, no longer
  end at a file that a person saved by hand in `wire-capture/` or
  `tool_calls/`. Every stored result whose digest appears in such a file stays
  referenced, and the server log and the `tool-blob-maintenance` report name
  the file. A saved file that is not text, or one that names a result over
  32 MiB, still ends them, and nothing is counted as unreferenced.
- A verification request whose stored evidence body cannot be decoded ends the
  scan for unreferenced tool results with an error that names the file. The
  scan used to pass over it and count the body as unreferenced.

### Documentation

- The Slack RFC says that files received from Slack stay after their
  conversation is deleted. It used to name a deletion that nothing runs.
