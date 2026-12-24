(** [keeper_surface_read]: the Keeper's own conversations, Discord or Slack. *)

val handle_surface_read_with_outcome
  :  config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> continuation_channel:Keeper_continuation_channel.t option
  -> principal:Outside_text_writer.principal
  -> args:Yojson.Safe.t
  -> Keeper_tool_execution.t
(** A Slack read from a Slack turn requires the original registration in
    [continuation_channel] at each request and before returning the result.
    [principal] is whom the turn works for: a Slack thread read marks each
    message with its writer's standing to it ({!Outside_text_writer}). A
    refusal is a failed outcome whose class comes from its error code
    ({!Tool_args.failure_class_of_error_code}); a lane label the caller can
    correct is a [Policy_rejection]. Local pages use the chat store's physical
    cursor and apply the existing row limit before reading. Invalid/stale
    cursors and unreadable rows fail without publishing a next-page cursor. *)
