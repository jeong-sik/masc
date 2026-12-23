(** Recover unread dynamic-tool results through the existing Keeper queue.
    Queue admission and wake hints do not acknowledge the result and never
    execute tools. Only a completed consumer owns the exact ACK. *)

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
    with pending/outbox deduplication, then hint the existing live owner.
    Failed provider turns may be notified again while receipts remain unread.
    An absent/paused owner is never started or unpaused. Recovery currently
    requires a nonempty resolved route: every reachable candidate must
    deliver original result context. Unavailable and unknown routes
    retain receipts without initiating model turns that cannot consume them.
    A receipt that an unsettled execution owns gets no stimulus; the Owner is
    told it arrived ({!Keeper_receipt_wait_resolution.arrived}). One durable intake covers
    the snapshot and all queue writes. A shutdown hold refuses that intake
    before reading the receipts. The live hint and Owner notification run
    after releasing the intake. *)

type receipt_route =
  | Route_ready
  | Route_unpublished
  | Route_catalog_unavailable of Runtime.missing_catalog_model
  | Route_cannot_consume

val receipt_route : Keeper_meta_contract.keeper_meta -> receipt_route
(** Every candidate the Keeper's walk may call must resolve to
    original-result delivery: the route's candidates and, for an operator
    Keeper, its spare candidates, since quota ordering or fallback may select
    any of them. A runtime still being set up and a declared binding missing
    from the catalog are distinguishable from a route that cannot consume
    receipts. *)

val route_can_consume : Keeper_meta_contract.keeper_meta -> bool
(** True only for {!Route_ready}. *)

type t

type settle_lost_waits = base_path:string -> keeper_name:string -> (unit, string) result
(** Settles the conversations that wait for a run with no worker and no
    receipt. Passed in because it writes a receipt through the background
    Execute module, which wakes through this one. *)

val create : config:Workspace.config -> settle_lost_waits:settle_lost_waits -> t
val pulse : sw:Eio.Switch.t -> t -> unit
(** Startup and existing maintenance entrypoint. Reserve one yielding discovery
    child, coalescing only overlapping scans. Cancellation releases reservations
    and propagates. Disk state, not the process-local reservation, is authority.
    Retained Keeper names are discovered afresh each pass; individual failures
    leave their receipts for a later existing maintenance pulse. A Keeper
    whose intake a shutdown holds is logged as a routine line, not a
    warning. *)
