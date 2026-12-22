(** One turn's human approval rules. The session, a writer's current
    standing and the resolved destination are host facts. No prompt text is
    parsed to recover them. *)
type t
type review

val create :
  config:Workspace.config ->
  config_root:string ->
  meta:Keeper_meta_contract.keeper_meta ->
  continuation:Keeper_continuation_channel.t option ->
  chat_writer:Keeper_chat_writer.t Lazy.t ->
  principal:Outside_text_writer.principal ->
  t

type decision = Run | Reject of string | Ask of review

val check :
  t ->
  identity_tool_index:Keeper_identity_tool_index.t ->
  tool_name:string ->
  input:Yojson.Safe.t ->
  decision
(** [Run] means the ordinary tool policy still decides the call. *)

val because : review -> string
val scope : review -> Yojson.Safe.t
val check_reviewer :
  review -> Outside_text_writer.identity -> Keeper_tool_approval_registry.reviewer_status

val accepts : review -> Outside_text_writer.identity -> bool
(** Recheck authority and the writer record. If the account log or app
    cannot be verified, leave the original question open. A changed target, an
    unrecorded session or any newly arrived writer requires a new decision. *)

val gate :
  review ->
  ?cycle_grant:Keeper_gate.cycle_grant ->
  causal_context:Keeper_gate.causal_context option ->
  on_deferred:(approval_id:string option -> unit) ->
  unit ->
  Agent_core.Hooks.hook_decision

val before_call :
  t -> identity_tool_index:Keeper_identity_tool_index.t ->
  on_review:(review -> Agent_core.Hooks.hook_decision) -> Agent_core.Hooks.hook
