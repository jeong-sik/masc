### Fixed

- Codex, Claude Code and ACP now record dispatch when the client starts
  writing a turn prompt. A setup failure cannot claim a dispatch and a
  later local refusal cannot erase an earlier write. An interrupted write
  still protects the turn from an unsafe replay.
- ACP records prompt delivery and the carried input only after writing
  the complete line. Its activity log distinguishes client startup,
  a write in progress and a sent request.
