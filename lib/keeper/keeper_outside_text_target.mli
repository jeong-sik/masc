(** Resolve the effect before asking for human review, with the same
    translated arguments and continuation the handler will receive. *)
type destination
type t = private { kind : Outside_text_laws.effect_kind; destination : destination }
val fixed : Outside_text_laws.effect_kind -> t
val private_destination : t -> Yojson.Safe.t option
(** Only for binding a review. A question may carry private route data. *)
val still_applies : t -> t option -> bool
(** Both the effect and its resolved destination must still match. *)

val resolve :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  continuation:Keeper_continuation_channel.t option ->
  descriptor:Keeper_tool_descriptor.t ->
  args:Yojson.Safe.t ->
  (t, string) result
(** A rejected request preserves the handler error. This check does not submit a
    Gate request, record an ask, contact a connector or authorize execution. *)

val place :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  continuation:Keeper_continuation_channel.t option ->
  tool_name:string ->
  input:Yojson.Safe.t ->
  t ->
  Keeper_call_destination.look
(** Where the call leaves its words, for the judge of its review. [tool_name] and
    [input] are the call's own. A call that its handler refuses has none. *)
