(** Runs a patch cable's [in.act:<action_id>] on the Lane add-on runtime and
    publishes the [out.action_completed:<action_id>] it owes, and publishes
    [out.<output_id>] when an add-on commits an observation.

    {!Patchbay_addon_driver} walks the receipt ledger. This module gives it
    the three real Lane calls, runs every ledger call one after another, and
    hands the completed signal to the durable terminal receiver.

    Before dispatch, {!accept_act} returns any hold to the engine. After
    admission, the receipt on disk keeps what is still owed. A settlement
    notification and {!retry_publications} both reconcile that worker's answer.

    @stability Evolving *)

(** Publishes one envelope to the enabled patches. *)
type emit = Patchbay_signal.trigger_envelope -> (unit, string) result

val requester : string
(** The requester name every patchbay [Act] carries in the worker's receipt. *)

val install_terminal_receiver :
  receive:(config:Workspace.config -> subject_inputs:Patchbay_frozen_input.t list ->
    Patchbay_signal.trigger_envelope -> (bool,string) result) ->
  forget:(config:Workspace.config -> event_id:string -> (unit,string) result) ->
  after_release:(config:Workspace.config -> event_id:string -> (unit,string) result) -> unit

val acknowledge_terminal :
  config:Workspace.config -> Patchbay_signal.trigger_envelope -> (unit,string) result
(** Acknowledge only the exact confirmed native event after every original
    receiver accepts. The producer records that ACK before releasing custody. *)

module For_testing : sig
  val with_before_act_admission : (unit -> unit) -> (unit -> 'a) -> 'a
  (** Called after a durable instance selection and before Lane takes custody. *)
  val with_before_terminal_ack : (unit -> (unit,string) result) -> (unit -> 'a) -> 'a
  val with_pending_terminal : (unit -> unit) -> (unit -> 'a) -> 'a
end

type act_error = Held of Patchbay_engine.addon_act_hold | Refused of string

val accept_act :
  ?inputs:Patchbay_frozen_input.t list ->
  ?event:Patchbay_signal.trigger_envelope -> executor:Patchbay_engine.addon_executor ->
  config:Workspace.config -> Patchbay_addon_driver.request -> (unit, act_error) result
(** Dispatches or reconciles the same request. Success means the add-on
    receipt ledger has taken custody. [Held] keeps the original executor and
    request with the caller until the selected worker and authority agree. *)

val settle : config:Workspace.config -> request_id:string -> unit
(** Reads the worker's answer for a request sent earlier and moves its receipt
    as far as that answer allows. A confirmed action publishes its completed
    signal once and closes the receipt. A request with no receipt is left
    alone. *)

val requested_outputs : config:Workspace.config -> instance_id:string -> Lane_addon_output_source.t ->
  (Patchbay_signal.trigger_envelope list,string) result
(** Resolve the exact committed worker observation and its original Patchbay causal receipt. *)

val publish_outputs :
  emit:emit ->
  run_id:string ->
  installation_id:string ->
  instance_id:string ->
  seq:int ->
  output_ids:string list ->
  unit
(** Publishes [addon:<run_id>/<installation_id>.out.<output_id>] for each of
    [output_ids] of one independently committed observation. Each carries one [addon_output]
    pointer whose revision names the commit: the digest of [instance_id] and
    [seq], so every output of one commit shares it and the next commit is a
    new revision. An output whose name no jack can hold is skipped. The host
    offers the observation once. The runtime saves its coordinates with the
    pending source before routing. A stop before that write can lose the offer. *)

val retry_publications : config:Workspace.config -> unit
(** Recheck pending worker answers and interrupted transfers for this
    workspace. Reads only the recorded worker, never resubmits an action.
    Startup recovery restores these obligations from the native receipts. *)

val recover : config:Workspace.config -> unit
(** Reconcile every unresolved dispatch a stopped server left open. The
    engine alone resumes an explicit [Waiting_for_worker]. A failed read
    remains pending. A worker that confirms absence settles the request. *)
