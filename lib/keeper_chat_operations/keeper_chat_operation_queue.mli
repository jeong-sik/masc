(** The queue of a Keeper: admits an operation, chooses the next one to run, and lets a person edit or move those still waiting. *)

module Operation = Keeper_chat_operation

type admission =
  | Accepted of Operation.t
  | Existing of Operation.t

type batch_plan = { members : Operation.Operation_id.t list; input : Yojson.Safe.t }

type batch_selector = Operation.t -> Operation.t list -> (batch_plan option, string) result

val submit
  :  ?priority:batch_selector
  -> Keeper_chat_operation_store.t
  -> now:float
  -> operation_id:Operation.Operation_id.t
  -> source:Yojson.Safe.t
  -> input:Yojson.Safe.t
  -> (admission, Keeper_chat_operation_store.error) result

val claim_next : ?may_start:(Operation.t -> bool) -> ?batch:batch_selector -> Keeper_chat_operation_store.t -> now:float -> (Operation.t option, Keeper_chat_operation_store.error) result
(** The first queued operation that waits for nothing, except that an
    operation a restart cut off in its run comes before every other: its
    execution is still open, and no other can open one until it has run.

    [may_start] excludes operations and batch members with an external
    predecessor. Use the same rule for readiness and claim. It must be
    stable for this call, must not yield, and must not reenter this store. *)

val operation_cut_off : Keeper_chat_operation_store.t -> (Operation.Operation_id.t option, Keeper_chat_operation_store.error) result
(** For a store that no process runs an operation of: the operation whose run
    the end of a process cut. It is still Running, or an earlier start put it
    back in the queue and it has not run since. The queue shows the second case
    by the execution that is still open. An operation that never had an
    execution record, as with an official client, is only known while it is
    Running. *)

val list_queued
  :  Keeper_chat_operation_store.t
  -> after_sequence:int64 option
  -> limit:int
  -> (Operation.t list, Keeper_chat_operation_store.error) result

val edit_queued
  :  Keeper_chat_operation_store.t
  -> operation_id:Operation.Operation_id.t
  -> input:Yojson.Safe.t
  -> (Operation.t, Keeper_chat_operation_store.error) result

val move_queued_to_end
  :  Keeper_chat_operation_store.t
  -> now:float
  -> operation_id:Operation.Operation_id.t
  -> (Operation.t, Keeper_chat_operation_store.error) result

(** Put one queued operation first, preserving the relative order and
    identity/input of every other operation in one transaction. *)
val move_queued_to_front : Keeper_chat_operation_store.t -> now:float -> operation_id:Operation.Operation_id.t ->
  (Operation.t, Keeper_chat_operation_store.error) result

(** Move a sender's still-queued priority cohort to the front in the supplied
    accepted order. A predecessor already running or terminal is skipped. A
    queued predecessor with a different source is rejected. All positions
    change in one transaction, so a running Keeper cannot claim an
    intermediate reversed order. *)
val move_queued_priority_cohort_to_front :
  Keeper_chat_operation_store.t -> now:float -> operation_id:Operation.Operation_id.t ->
  predecessors:Operation.Operation_id.t list -> (Operation.t, Keeper_chat_operation_store.error) result

(** Gate waiting remains the original queued operation, but cannot be claimed
    until a bound durable resolution is supplied. A deferred runtime retry
    whose provider-throttle [not_before] lies after [now] is likewise not
    claimable; the scheduled wake re-offers it once the backoff passes. *)
val has_claimable_queued : ?may_start:(Operation.t -> bool) -> Keeper_chat_operation_store.t -> now:float -> (bool, Keeper_chat_operation_store.error) result
(** Validate every unsettled semantic record before testing queue readiness.
    Settled records hold nothing back and are validated when the store opens.
    The blocked identities are indexed only for this observation; queue
    selection retains sequence order and evaluates retry deadlines at [now]. *)

val next_runtime_retry_wake : Keeper_chat_operation_store.t -> now:float -> (float option, Keeper_chat_operation_store.error) result
(** Earliest future [not_before] among cooling deferred runtime retries, so the
    owner can re-arm the drain wake after a restart (the defer-time sleeper
    dies with the process). [None] when nothing is cooling past [now]. *)

val blocked_queued_scopes : ?moving_last:Keeper_chat_operation.Operation_id.t -> ?released:Set.Make(Keeper_execution_scope_id).t -> Keeper_chat_operation_store.t -> now:float -> release_due:bool -> (Set.Make(Keeper_execution_scope_id).t, Keeper_chat_sqlite.Store_error.t) result
