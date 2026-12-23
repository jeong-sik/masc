(** The receipts operations wait for: which operation holds each, and the arrival that lets one go on. *)

module Semantic = Keeper_semantic_execution

type receipt_owners
(** Which unsettled execution owns each background-run request whose receipt
    it waits for, at one read. *)

val inspect_receipt_owners : path:string -> (receipt_owners, Keeper_chat_operation_store.error) result
(** Read-only, schema-checked transaction over the unsettled semantic
    executions. A missing database is an empty set: nothing was admitted, so
    nothing is owned. A request that two executions list is an integrity
    error, never an arbitrary pick. Never creates, upgrades or recovers a
    store, and runs no whole-database integrity audit. *)

val receipt_owner : receipt_owners -> request_id:string -> Keeper_execution_scope_id.t option
(** [None] when no unsettled execution owns the request. *)

val inspect_pending_receipt_requests : path:string -> (string list, Keeper_chat_operation_store.error) result
(** The requests whose receipt an unsettled execution still waits for, from the
    same read-only transaction as {!inspect_receipt_owners}. A missing database
    is an empty list. *)

type receipt_resolution_outcome =
  | Receipt_resolved
      (** A [Pending] entry became [Arrived], so the task may be claimable. *)
  | Receipt_already_arrived
      (** The owner's entry was not [Pending]. Nothing changed. *)
  | Receipt_without_owner
      (** No active execution owns the request. Nothing changed. *)

type receipt_entry =
  | Receipt_entry_pending  (** An active execution owns the request and waits for it. *)
  | Receipt_entry_arrived  (** An active execution owns the request and its receipt arrived. *)
  | Receipt_entry_absent  (** No active execution owns the request. *)

val receipt_entry : Keeper_chat_operation_store.t -> request_id:string -> (receipt_entry, Keeper_chat_operation_store.error) result
(** What the active executions hold for the request. Read only. *)

val resolve_receipt : Keeper_chat_operation_store.t -> now:float -> request_id:string ->
  resolution:Keeper_semantic_execution.receipt_resolution -> (receipt_resolution_outcome, Keeper_chat_operation_store.error) result
(** Records that the request's receipt arrived, in one transaction that reads
    every active execution. The owner is found by the request, not named by the
    caller, because the notification knows only the receipt. *)

val receipt_owners_of_executions : Semantic.t list -> (receipt_owners, Keeper_chat_operation_store.error) result
