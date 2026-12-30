(** Recover unread dynamic-tool results through the existing Keeper queue.
    Queue admission and wake hints do not acknowledge the result and never
    execute tools. Only a completed consumer owns the exact ACK. *)

type automatic_wakes

val automatic_wakes :
  base_path:string -> keeper_name:string -> (automatic_wakes, string) result
(** One intake view of unowned results and their wake eligibility. *)

type eligibility =
  | Can_wake
  | Held
      (** A failed turn stopped it. It stays unread for the next turn. *)
  | No_own_wake
      (** Another result of the same run has the wake, or it is word of a call
          that has no result ({!Keeper_client_tool_outbox.wake_receipts}). It
          stays unread for the next turn. *)
  | No_unowned_result
      (** This Keeper's outbox has no unowned result with this ID. It may have
          been read, be owned by an unsettled execution, or be gone. *)

val eligibility : automatic_wakes -> receipt_id:string -> eligibility
(** Whether a result may still open a turn by itself. *)

val selected_result : Keeper_event_queue_state.pending_selection -> string option
(** The result ID of a tool-result hint, if this selection is one. *)

val after_failure :
  entry:Keeper_registry.registry_entry ->
  route:Keeper_runtime_failure_route.route ->
  selections:Keeper_event_queue_state.pending_selection list ->
  (unit, string) result
(** For an attempted effect, stop only this lane's selected tool results
    from opening another turn by themselves. The delivery authority stays
    with the outbox. New input and a fresh lane can still read it. The log
    names the lane, the failure and the stopped results. *)

(** Why [notify] did not finish. *)
type notify_error =
  | Intake_shutdown_reserved of Keeper_shutdown_types.Operation_id.t
      (** A shutdown operation holds the Keeper's intake. Nothing failed: the
          receipts stay in the outbox, and the first pass after the operation
          releases the intake notifies them. *)
  | Notify_failed of string

val notify_error_to_string : notify_error -> string

val notify : base_path:string -> keeper_name:string -> (unit, notify_error) result
(** Read the authoritative outbox, durably enqueue pointer-only notifications
    with pending/outbox deduplication, then hint the existing live owner. One
    notification tells of every result a host run left
    ({!Keeper_client_tool_outbox.wake_receipts}).
    An unread receipt may be notified again unless an attempted effect in
    its turn put that particular wake on hold for review. Word of a call that
    has no result ({!Keeper_client_tool_outbox.retain_word}) is not notified.
    An absent/paused owner is never started or unpaused. Recovery currently
    requires a nonempty resolved route: every reachable candidate must
    deliver original result context. Unpublished and unknown routes
    retain receipts without initiating model turns that cannot consume them.
    A receipt that an unsettled execution owns gets no stimulus; the Owner is
    told it arrived ({!Keeper_receipt_wait_resolution.arrived}). One durable
    intake covers the stored name, the snapshot and all queue writes. A
    shutdown hold refuses that intake before reading the receipts, and then
    neither the live hint nor the Owner's notice follows. Both run after the
    intake is released. A failed queue write does not hold back the Owner's
    notice. *)

type receipt_route =
  | Route_ready
  | Route_unpublished
  | Route_cannot_consume

val receipt_route : Keeper_meta_contract.keeper_meta -> receipt_route
(** Every candidate the Keeper's walk may call must resolve to
    original-result delivery: the route's candidates and, for an operator
    Keeper, its spare candidates, since quota ordering or fallback may select
    any of them. A runtime still being set up is distinguishable from a route
    that cannot consume receipts. *)

val route_can_consume : Keeper_meta_contract.keeper_meta -> bool
(** True only for {!Route_ready}. *)

type t

type settle_open_runs = base_path:string -> unit
(** Writes the receipts that background runs still owe
    ({!Keeper_execute_background.settle_open_runs}). *)

type settle_lost_waits = base_path:string -> keeper_name:string -> (unit, string) result
(** Settles the conversations that wait for a receipt that will not come. *)

val create
  :  config:Workspace.config
  -> settle_open_runs:settle_open_runs
  -> settle_lost_waits:settle_lost_waits
  -> t
(** Both are passed in because they write a receipt through the background
    Execute module, which wakes through this one. Each pass calls
    [settle_open_runs] first, then notifies the Keepers and settles their
    waits. *)

val pulse : sw:Eio.Switch.t -> t -> unit
(** Startup and existing maintenance entrypoint. Reserve one yielding discovery
    child, coalescing only overlapping scans. Cancellation releases reservations
    and propagates. Disk state, not the process-local reservation, is authority.
    Retained Keeper names are discovered afresh each pass; individual failures
    leave their receipts for a later existing maintenance pulse. A Keeper
    whose intake a shutdown holds is logged as a routine line, not a
    warning. *)
