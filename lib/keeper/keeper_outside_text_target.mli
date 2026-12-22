(** Resolve the effect before asking for human review, with the same
    translated arguments and continuation the handler will receive. *)
val kind :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  continuation:Keeper_continuation_channel.t option ->
  descriptor:Keeper_tool_descriptor.t ->
  args:Yojson.Safe.t ->
  (Outside_text_laws.effect_kind, string) result
(** A rejected request preserves the handler error. This check does not submit a
    Gate request, record an ask, contact a connector or authorize execution. *)
