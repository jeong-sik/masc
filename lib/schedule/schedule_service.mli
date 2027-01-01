(** User-facing service boundary for scheduled internal automation.

    This module creates durable schedule records. It does not run due work,
    authorize payload effects, or interact with consumer lifecycle state. *)

type service_error =
  | Invalid_request of string
  | Store_error of Schedule_store.store_error
  | Creation_rejected of string
  | Due_already_past of
      { due_at : float
      ; now : float
      }
      (** [create] refused a first due time before [now], the creating call's
          clock cut to the whole second. A stored past due would be marked
          [Due] by the next refresh and fire at once. *)

val service_error_to_string : service_error -> string

val create :
  Workspace_utils.config ->
  now:float ->
  runner_tick_sec:float ->
  ?passes_per_run:int ->
  ?schedule_id:string ->
  ?requested_at:float ->
  ?expires_at:float ->
  ?written_in:Schedule_domain.keeper_turn ->
  requested_by:Schedule_domain.actor ->
  scheduled_by:Schedule_domain.actor ->
  due_at:float ->
  payload:Yojson.Safe.t ->
  source:Schedule_domain.schedule_source ->
  ?recurrence:Schedule_domain.recurrence ->
  unit ->
  (Schedule_domain.schedule_request, service_error) result
(** Stores a new [Scheduled] request. [now] is the clock of the call that is
    creating it, not [requested_at], which a caller may set. [due_at] is
    compared with [now] cut to the whole second, because an RFC 3339 due time
    arrives truncated to whole seconds: a due time in the current second is
    accepted, and an earlier one is [Due_already_past]. [passes_per_run] is
    {!Schedule_domain.interval_fires_as_declared}'s, here and in {!update}.
    [written_in] is the Keeper turn whose model wrote [payload], when one
    did. *)

val update :
  Workspace_utils.config ->
  authority:Schedule_store.mutation_authority ->
  now:float ->
  runner_tick_sec:float ->
  ?passes_per_run:int ->
  ?timing_update:Schedule_store.timing_update ->
  ?expected_instance_id:string ->
  ?may_have_begun:(Schedule_domain.schedule_request -> bool) ->
  schedule_id:string ->
  ?requested_at:float ->
  ?expires_at:float ->
  ?written_in:Schedule_domain.keeper_turn ->
  requested_by:Schedule_domain.actor ->
  scheduled_by:Schedule_domain.actor ->
  due_at:float ->
  payload:Yojson.Safe.t ->
  source:Schedule_domain.schedule_source ->
  ?recurrence:Schedule_domain.recurrence ->
  unit ->
  (Schedule_domain.schedule_request, service_error) result
(** Replaces one active definition under its stable [schedule_id]. The new
    request receives a fresh instance id; the store refuses running and
    terminal schedules. [now] is the updating call's clock: the store refuses
    a due time that changes and lands before the current whole second
    ({!Schedule_store.Changed_due_already_past}), and accepts the stored due
    time sent back unchanged. [Keep_timing] preserves the latest stored due
    time and recurrence under the mutation lock, independently of the supplied snapshot.
    [Replace_upcoming] protects the occurrence the caller compared from
    being silently skipped when it falls due before the write.
    [Keep_recurrence] preserves only the latest recurrence under the lock;
    due time and expiry come from this replacement.
    [authority] comes from the trusted caller; the store checks ownership of
    the current row and the replacement under that same lock.
    [expected_instance_id] is {!Schedule_store.update_request}'s: the update
    is refused with {!Schedule_store.Stale_instance} when the stored row is
    not that instance. [written_in] is as in {!create}; without it the row
    keeps the one it had. [may_have_begun] is
    {!Schedule_store.update_request}'s too: a caller that can meet a Lane act
    has to pass it. *)

val cancel :
  ?expected_instance_id:string ->
  Workspace_utils.config ->
  authority:Schedule_store.mutation_authority ->
  schedule_id:string ->
  cancelled_by:Schedule_domain.actor ->
  reason:string ->
  withdraw_queued_wakes:
    (Schedule_domain.schedule_request ->
     Schedule_domain.cancellation ->
     (unit, Schedule_store.queued_wake_withdrawal_error) result) ->
  (Schedule_domain.schedule_request, service_error) result
(** Cancels one active schedule and stores who cancelled it and why
    ({!Schedule_domain.make_cancellation}; a blank actor id or reason is
    [Invalid_request]). [withdraw_queued_wakes] removes the wakes of that
    schedule already queued for its consumer, under the ledger lock
    ({!Schedule_store.cancel_request}). [authority] is checked against the
    current row before any queued wake is withdrawn. *)

val prune :
  scope:Schedule_store.prune_scope ->
  Workspace_utils.config ->
  (Schedule_store.state * Schedule_store.prune_receipt, service_error) result
(** Apply the explicit scope and return the committed request and wake counts. *)
