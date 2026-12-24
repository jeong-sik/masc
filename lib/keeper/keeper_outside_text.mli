(** One turn's approval rules for outside text. The session, a writer's current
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
  asked_for:(Keeper_approval_origin.t -> Outside_text_writer.principal) ->
  t
(** [principal] is whom this turn works for. [asked_for] is whom an earlier
    question was asked for ({!Keeper_turn_principal.of_question}). Only
    {!gate} asks it, for an approval this turn holds. *)

type decision = Run | Reject of string | Ask of review

val check :
  ?before_review:(unit -> (unit, string) result) ->
  ?approval_requested:bool ->
  t ->
  identity_tool_index:Keeper_identity_tool_index.t ->
  tool_name:string ->
  input:Yojson.Safe.t ->
  decision
(** [Run] means the ordinary tool policy still decides the call.
    [before_review] may wait once for a selected outgoing effect whose
    original Slack app is being verified. If verification overlapped turn
    setup, match the saved route to the writer admitted at turn start.
    Capture that concrete sender before calculating the review scope.
    [approval_requested] captures a Slack review when ordinary policy has
    already asked for a decision even if no Patchbay rule selected it.
    A call that must ask while the accounts cannot be read is [Reject]:
    whose words the question is about cannot be told. *)

val answerer : review -> Outside_text_laws.answerer
(** Who may answer. [Asks_judge] when the Gate mode lets the Auto Judge
    review, no guest opened the turn and every Slack account in the session
    could be read, else [Asks_person]. Text a guest wrote earlier does not
    change who answers.
    [No_question] marks a question ordinary policy asked, which a person
    answers. *)

val because : review -> string
val approval_reason : review -> ordinary:string -> string
val slack_owner_registration : review -> string option
(** The private owner binding from the same snapshot as the original sender. *)
val scope : review -> Yojson.Safe.t
val check_reviewer :
  review -> Outside_text_writer.identity -> Keeper_tool_approval_registry.reviewer_status

val accepts : review -> Outside_text_writer.identity -> bool
(** Read authority and the writer record again. A changed target, an
    unrecorded session or a newly arrived writer whose words can ask requires
    a new decision. A manager who spoke since does not. *)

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
