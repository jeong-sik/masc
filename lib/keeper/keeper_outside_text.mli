(** One turn's approval rules for outside text. The session, a writer's current
    standing and the resolved destination are host facts. No prompt text is
    parsed to recover them. *)
type t
type review

val create :
  config:Workspace.config ->
  config_root:string ->
  meta:Keeper_meta_contract.keeper_meta ->
  stimuli:Keeper_event_queue.stimulus list ->
  continuation:Keeper_continuation_channel.t option ->
  chat_writer:Keeper_chat_writer.t Lazy.t ->
  principal:Outside_text_writer.principal ->
  asked_for:(Keeper_approval_origin.t -> Outside_text_writer.principal) ->
  t
(** [stimuli] are the rows that opened this turn, empty for a direct message.
    [principal] is whom this turn works for. [asked_for] is whom an earlier
    question was asked for ({!Keeper_turn_principal.of_question}). Only
    {!gate} asks it, for an approval this turn holds. *)

type decision = Run | Reject of string | Ask of review

val prepare_for_tools : ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> t -> t
(** If a previously admitted Slack guest encountered an app reconnect,
    wait within the existing hello deadline and verify the original
    registration before deciding which tools to expose. *)

val reply_only : t -> bool
(** An explicit channel mention opens only the guest answer path. A
    guest whose original invitation cannot be verified gets no tools
    either. Check before building MASC and native tool surfaces. *)

val tool_name : review -> string
(** The tool of the call, by the name the model called. *)

val effect_kind : review -> Outside_text_laws.effect_kind
(** What the host files the call as. [Writes_outside] is also what it files a tool as
    whose effect it does not know. *)

val check :
  ?before_review:(unit -> (unit, string) result) ->
  ?approval_requested:bool ->
  t ->
  identity_tool_index:Keeper_identity_tool_index.t ->
  tool_name:string ->
  input:Yojson.Safe.t ->
  decision
(** [Run] means the ordinary tool policy still decides the call.
    A direct Slack request must retain its original sender and registration
    even when no rule selects the call. On a batch made entirely of owner
    schedules with a proven original registration, a Slack result address
    does not bind an unselected call. A schedule missing that registration
    must be recreated, even if the same account is linked now.
    The address still authorizes neither a post nor an approval on its own.
    [before_review] may wait once
    while the app is being verified. After waiting, read the rules and
    resolve the target again before checking the saved route.
    [approval_requested] captures a Slack review when ordinary policy has
    already asked for a decision even if no Patchbay rule selected it.
    A call that must ask while the accounts cannot be read is [Reject]:
    whose words the question is about cannot be told. *)

val shown_input :
  base_path:string -> keeper_name:string -> identity_tool_index:Keeper_identity_tool_index.t ->
  tool_name:string -> input:Yojson.Safe.t -> (Yojson.Safe.t, string) result
(** The arguments of a call for whoever answers it. A stored file that the call
    publishes stands there as {!Keeper_artifact_publish.shown} writes it, and
    one that it hands to an Add-on as {!Lane_addon_stored_file.shown} does.
    [Error] says why the call could not have that file: nobody is asked about
    it. Every other call is shown as it was sent. *)

val answerer : review -> Outside_text_laws.answerer
(** Who may answer. [Asks_judge] when the Gate mode lets the Auto Judge
    review and no guest opened the turn, else [Asks_person]. Text a guest
    wrote earlier, or a Slack account that could not be read, does not change
    who answers.
    [No_question] marks a question ordinary policy asked, which a person
    answers. *)

val is_every_call : review -> bool
(** Whether each call of this tool waits for an answer, whatever the rules of the
    Keeper and the chat's approval mode say
    ({!Lane_addon_tool_export.is_always_reviewed}). *)

val shown : review -> Yojson.Safe.t
(** What whoever answers reads of the call: {!shown_input} of its arguments, or
    for a tool {!is_every_call} holds, what its worker says they stand for
    ({!Keeper_lane_addon_runtime.explain}). *)

val because : review -> string
val approval_reason : review -> ordinary:string -> string
val slack_owner_registration : review -> string option
(** The private owner binding from the same snapshot as the original sender. *)
val scope : review -> Yojson.Safe.t
(** What an answer holds for besides the tool and its arguments: the session,
    its writers and the route, and for a tool {!is_every_call} holds, what is
    {!shown} of the call. *)

val check_reviewer :
  review -> Outside_text_writer.identity -> Keeper_tool_approval_registry.reviewer_status

val accepts : review -> Outside_text_writer.identity -> bool
(** Read authority and the writer record again. A changed target, an
    unrecorded session or a newly arrived writer whose words can ask requires
    a new decision. A manager who spoke since does not. *)

type review_handler =
  live:Agent_core.Hooks.tool_approval_prompt option -> review -> Agent_core.Hooks.hook_decision
(** A live prompt is an option only for a new question. An applicable
    one-shot decision from the resumed operation takes precedence. *)

val gate :
  review ->
  ?live:Agent_core.Hooks.tool_approval_prompt ->
  ?cycle_grants:Keeper_gate.cycle_grant list ->
  causal_context:Keeper_gate.causal_context option ->
  on_deferred:(approval_id:string option -> unit) ->
  unit ->
  Agent_core.Hooks.hook_decision

val before_call :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  t -> identity_tool_index:Keeper_identity_tool_index.t ->
  on_review:(review -> Agent_core.Hooks.hook_decision) -> Agent_core.Hooks.hook
(** With a clock, a host tool may wait for a Slack hello once, within the
    existing app verification deadline. Without a clock it cannot proceed
    while the registration is unverified. *)
