### Fixed

- masc_schedule_create and masc_schedule_update refuse until_github_run and
  until_github_checks when the server has no GitHub token to read them with,
  and name the missing setting, instead of accepting the wait and waking the
  Keeper at the next pass.
- A turn that fails on several runtime candidates now says how many failed and
  why, grouped by cause, before the error the turn ended on.
- masc_keeper_status answers with everything it could read when a row of the
  approval audit cannot be read, and gives the reason in
  approval_audit_unavailable, instead of failing.
- keeper_voice_speak reports chat_error with the reason when its message could
  not be written to the chat, instead of answering as if the message had
  arrived.
- A key written twice in runtime.toml is answered as an error that names the
  key by the model settings, Fusion and voice readers, so a running server
  keeps the last egress rules that parsed instead of dropping a policy
  Keeper's connections.
