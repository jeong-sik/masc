(** Takes an action for an instance, queues it, runs it on the worker once, and keeps its receipt. *)

type 'a patchbay_executor = Package_at_revision of string | Host_webhook of 'a
(** The package and host ports have distinct authorities. A package requires
    the exact execution revision for both selection and admission. *)

type patchbay_admission = Worker_unavailable | Admitted of Yojson.Safe.t
(** [Worker_unavailable] proves no Lane receipt was stored. A queued or
    failed action remains [Admitted] and belongs to the original worker. *)

val patchbay_action_requester : string

val dispatch_patchbay_act :
  config:Workspace.config -> run_id:string -> installation_id:string ->
  action_id:string -> executor:Lane_addon_instance.patchbay_host_action patchbay_executor ->
  Yojson.Safe.t ->
  (patchbay_admission, Lane_addon_operation.error) result
(** Only the engine's typed Act ingress can queue a host action. Its selected
    installation must own the named live incarnation. A live declaration
    must still agree with the executor selected before the first offer.
    Its typed input and authority are written to the same Lane receipt before
    [perform] can run. Other actions use the package's original schema. A stopped incarnation is recovered by {!retained_action}. *)

(** Why a scheduled action ends without a start (RFC operator-quiz §4.7). *)
type scheduled_act_refusal =
  | Given_up of Lane_action_laws.ending
      (** The declaration is gone or off, or the worker that takes acts now
          had this one and could not record its start. *)
  | Request_id_reused
      (** A receipt with this request id holds another requester or action. *)
  | Scheduler_not_allowed of string
      (** Whom the action is asked for may not use the Add-on now. *)
  | Action_refused of string
      (** The worker's action port or its schema refused it. *)

type scheduled_act_error =
  | Scheduled_act_refused of scheduled_act_refusal
  | Scheduled_act_failed of string
      (** A store could not be read or written, so nothing was decided. *)

val scheduled_act_refusal_label : scheduled_act_refusal -> string

type scheduled_act_answer =
  | Act_started of Lane_addon_action.receipt
      (** The start was recorded, so a worker may have been called with the
          action. The receipt says what came of it. *)
  | Act_waits of Lane_action_laws.wait
      (** No worker was called with it, and the declaration can still get it. *)

val scheduled_act :
  config:Workspace.config -> access:Lane_addon_sources.access ->
  keeper_caller:Keeper_access.caller -> requester:string ->
  declaration_id:string -> request_id:string -> action:Yojson.Safe.t ->
  (scheduled_act_answer, scheduled_act_error) result
(** Where the scheduled action stands. The answer is
    [Lane_action_laws.due_act_of] over every receipt with [request_id], under
    any instance, and what the last configuration pass and the live workers say
    about the declaration. When the rule gives the action to the live worker,
    [access] and [keeper_caller] are judged as a direct [Act] of theirs is
    ({!Lane_addon_visibility.require_visibility_for_caller}), and this call
    hands the action over: the receipt is stored and queued before the answer
    [Act_waits Until_its_turn]. Asking again never hands over an action that
    waits or may have started. A hand-over whose receipt could not be stored is
    [Scheduled_act_failed] and leaves none, so asking again makes it again.

    When the action's turn comes, its worker holds the schedule ledger's lock
    from the look at the schedule to the record of the start
    ({!Lane_addon_instance.register_owed_scheduled_acts}). While the lock cannot be had the action
    keeps waiting. If the primary cannot be read, the worker keeps the queued
    receipt but serves other requests until the next successful tick. *)

val resume_scheduled_acts : config:Workspace.config -> unit
(** After a successful tick, let workers recheck actions parked on a failed
    ledger read. Include withdrawn occurrences so they can settle unasked. *)

val scheduled_act_may_have_started :
  config:Workspace.config -> request_id:string -> (bool, string) result
(** Whether [scheduled_act] would answer [Act_started] for the request. Nothing
    is handed over. *)

(** What the store shows for one request under one instance. *)
type action_reading =
  | Action_held of Lane_addon_action.receipt
      (** The instance holds a receipt for the request. *)
  | No_action_held
      (** No receipt, and the instance's binding record was read from disk.
          A receipt is stored before its action is queued. This module
          removes an instance's receipts only after its binding, or when a
          save of a scheduled action failed and nothing was queued. It saves
          the state of an instance it let go no more. So the instance
          never took the request, unless a receipt file was deleted by hand
          while its binding stayed. *)
  | No_instance_record
      (** No receipt and no binding record. Either the instance's records
          were removed, with any receipt it held, or no such instance ever
          attached; the store does not tell the two apart. *)

val retained_action :
  config:Workspace.config -> instance_id:string -> request_id:string ->
  (action_reading, string) result
(** Reads what [instance_id] holds for [request_id]. An [Error] is a read that
    failed and says nothing about the request; a binding record that could not
    be read is one. A live worker retains ownership
    through evidence publication,
    so a poll still reads [Running] while that publication is in progress.
    Like [Action_status], the read repairs a failed terminal write or settles
    an orphaned request. Until that repair is durable, the same manager keeps
    the original outcome and result for this instance and request even after
    detach. A failed repair returns an error and leaves that outcome pending.
    Operator-only source: no caller is checked
    here, so the caller must already act with operator authority. *)

val install_action_settled_observer :
  (base_path:string -> instance_id:string -> request_id:string -> requester:string -> unit) -> unit
(** Install the one observer told when a request that [Act] answered as queued
    reaches a terminal state: the worker finished it, or the worker's lifetime
    ended first. It is called after that receipt is saved, on the worker's own
    fiber and with no mutex held, so it must return quickly. A terminal that
    could not be saved is not announced; {!retained_action} reads it later. *)

type action_writer = store:Lane_addon_store.t -> instance_id:string -> request_id:string ->
  Yojson.Safe.t -> (unit, string) result

val action_writer_key : action_writer Eio.Fiber.key

val action_settled_observer :
  (base_path:string -> instance_id:string -> request_id:string -> requester:string -> unit) ref

val finalize_actions : Lane_addon_instance.manager -> Lane_addon_instance.entry -> unit

val perform_action :
  Lane_addon_instance.manager -> Lane_addon_instance.entry -> Lane_addon_instance.connection ->
  Lane_addon_instance.queued_action -> unit

val action_status :
  Lane_addon_instance.manager -> (string * Yojson.Safe.t) list ->
  (Yojson.Safe.t, Lane_addon_operation.error) result

val enqueue_action :
  ?caller:string -> Lane_addon_instance.manager -> (string * Yojson.Safe.t) list ->
  (Yojson.Safe.t, Lane_addon_operation.error) result
