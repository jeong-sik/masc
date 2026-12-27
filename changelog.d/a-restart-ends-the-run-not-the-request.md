### Fixed

- A server restart no longer fails the request that a Keeper was answering. The next start puts the
  request back where it stood in the Keeper's queue and runs it again, whether the server was
  stopped or died. An Agent API call that was still open goes on from its last checkpoint. Every
  other run starts again from the message, also one of Claude Code, Codex or another official
  client. The Keeper is told that an earlier run was cut off and that what it did stays done.
- A request still fails at a restart when somebody had stopped its run, when nobody knows what one
  of its tools did outside MASC, when the run had taken a person's answer that nothing else holds,
  or when the chat already holds something in the place of its answer. Its line in the chat says so.
