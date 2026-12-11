(** Runs a patch cable's [in.act:<action_id>] on the Lane add-on runtime and
    publishes the [out.action_completed:<action_id>] it owes, and publishes
    [out.<output_id>] when an add-on commits an observation.

    {!Patchbay_addon_driver} walks the receipt ledger. This module gives it
    the three real Lane calls, runs every ledger call one after another, and
    hands the completed signal to the durable terminal receiver.

    Each function reports a failure in the log and returns: the receipt on
    disk keeps what is still owed, and {!recover} or the next {!settle} picks
    it up.

    @stability Evolving *)

(** Publishes one envelope to the enabled patches. *)
type emit = Patchbay_signal.trigger_envelope -> (unit, string) result

val requester : string
(** The requester name every patchbay [Act] carries in the worker's receipt. *)

val install_terminal_receiver :
  receive:(config:Workspace.config -> Patchbay_signal.trigger_envelope -> (bool,string) result) ->
  forget:(config:Workspace.config -> event_id:string -> (unit,string) result) ->
  after_release:(config:Workspace.config -> event_id:string -> (unit,string) result) -> unit

val acknowledge_terminal :
  config:Workspace.config -> Patchbay_signal.trigger_envelope -> (unit,string) result
(** Acknowledge only the exact confirmed native event after every original
    receiver accepts. The producer records that ACK before releasing custody. *)

module For_testing : sig
  val with_before_terminal_ack : (unit -> (unit,string) result) -> (unit -> 'a) -> 'a
  val with_pending_terminal : (unit -> unit) -> (unit -> 'a) -> 'a
end

val dispatch_act :
  config:Workspace.config -> Patchbay_addon_driver.request -> unit
(** Hands one [Trigger_addon_act] to the add-on's live worker. Nothing is sent
    unless exactly one live instance belongs to the add-on. When the worker
    answers with a finished action, the completed signal is published before
    this returns. *)

val accept_act :
  ?event:Patchbay_signal.trigger_envelope -> config:Workspace.config -> Patchbay_addon_driver.request -> (unit, string) result
(** Dispatches or reconciles the same request. Success means the add-on
    receipt ledger has taken custody. A refusal before acceptance remains
    an obligation of the caller. *)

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
    new revision. An output whose name no jack can hold is skipped. The signal
    is sent once, with no receipt: one lost to a stopped server is not sent
    again. *)

val retry_publications : config:Workspace.config -> unit
(** Retry interrupted publication in this server. Startup recovery restores
    outstanding transfers from the native receipts. *)

val recover : config:Workspace.config -> unit
(** {!settle} for every receipt a stopped server left open. A request the
    worker never received, or whose outcome can no longer be read, is closed
    as aborted and is not sent again. *)
