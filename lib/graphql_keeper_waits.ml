module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

(* ------------------------------------------------------------------------- *)
(* Async request inventory                                                    *)
(*                                                                           *)
(* The background runs whose receipt is still to come, read from the durable  *)
(* active partition. A row says whether this process holds the run; a disk    *)
(* record nobody holds is shown as such.                                      *)
(* ------------------------------------------------------------------------- *)

type async_worker_ownership = Keeper_msg_async.worker_ownership =
  | Runtime_owned
  | Disk_only_ownership_unknown
[@@deriving enumerate]

let async_worker_ownership_name = function
  | Runtime_owned -> "RUNTIME_OWNED"
  | Disk_only_ownership_unknown -> "DISK_ONLY_OWNERSHIP_UNKNOWN"

let async_worker_ownership_typ =
  Schema.enum "AsyncWorkerOwnership"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (async_worker_ownership_name v) ~value:v)
         all_of_async_worker_ownership)

type async_request_phase = Keeper_msg_async.opened =
  | Queued
  | Running
[@@deriving enumerate]

let async_request_phase_name = function
  | Queued -> "QUEUED"
  | Running -> "RUNNING"

let async_request_phase_typ =
  Schema.enum "AsyncRequestPhase"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (async_request_phase_name v) ~value:v)
         all_of_async_request_phase)

(* Why the active partition cannot be listed. The first four are the ways the
   base path or caller is refused; the last two are the directory itself. *)
type async_inventory_failure =
  | Aif_invalid_base_path
  | Aif_invalid_caller
  | Aif_invalid_request_id
  | Aif_caller_mismatch
  | Aif_directory_rejected
  | Aif_directory_read_failed
[@@deriving enumerate]

let async_inventory_failure_name = function
  | Aif_invalid_base_path -> "INVALID_BASE_PATH"
  | Aif_invalid_caller -> "INVALID_CALLER"
  | Aif_invalid_request_id -> "INVALID_REQUEST_ID"
  | Aif_caller_mismatch -> "CALLER_MISMATCH"
  | Aif_directory_rejected -> "DIRECTORY_REJECTED"
  | Aif_directory_read_failed -> "DIRECTORY_READ_FAILED"

let async_inventory_failure_typ =
  Schema.enum "AsyncRequestsUnavailableKind"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (async_inventory_failure_name v) ~value:v)
         all_of_async_inventory_failure)

let async_inventory_failure_of = function
  | Keeper_msg_async.Inventory_access_rejected
      (Keeper_msg_async.Invalid_base_path { reason }) ->
      (Aif_invalid_base_path, Some reason)
  | Inventory_access_rejected Invalid_caller -> (Aif_invalid_caller, None)
  | Inventory_access_rejected Invalid_request_id ->
      (Aif_invalid_request_id, None)
  | Inventory_access_rejected Caller_mismatch -> (Aif_caller_mismatch, None)
  | Inventory_directory_rejected _ -> (Aif_directory_rejected, None)
  | Inventory_directory_read_failed { reason; _ } ->
      (Aif_directory_read_failed, Some reason)

type async_request_row = {
  ar_entry : Keeper_msg_async.opened Keeper_msg_async.record;
  ar_ownership : async_worker_ownership;
  ar_now : float;
}

let async_request_typ =
  Schema.obj "AsyncRequest"
    ~fields:
      [ Schema.field "requestId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : async_request_row) -> r.ar_entry.request_id)
      ; Schema.field "keeperName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : async_request_row) ->
            Keeper_id.Keeper_name.to_string r.ar_entry.keeper_name)
      ; Schema.field "submittedBy"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : async_request_row) -> r.ar_entry.submitted_by)
      ; Schema.field "status"
          ~typ:(Schema.non_null async_request_phase_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : async_request_row) -> r.ar_entry.state)
      ; Schema.field "workerOwnership"
          ~typ:(Schema.non_null async_worker_ownership_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : async_request_row) -> r.ar_ownership)
      ; Schema.field "submittedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (r : async_request_row) -> r.ar_entry.submitted_at)
      ; Schema.field "elapsedSec"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (r : async_request_row) ->
            r.ar_now -. r.ar_entry.submitted_at)
      ]

type async_requests_ready = {
  arr_requests : async_request_row list;
  arr_record_errors : int;
}

let async_requests_ready_typ =
  Schema.obj "AsyncRequestsReady"
    ~fields:
      [ Schema.field "requests"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null async_request_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (r : async_requests_ready) -> r.arr_requests)
      ; Schema.field "recordErrors"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : async_requests_ready) -> r.arr_record_errors)
      ]

let async_requests_unavailable_typ =
  Schema.obj "AsyncRequestsUnavailable"
    ~fields:
      [ Schema.field "kind"
          ~typ:(Schema.non_null async_inventory_failure_typ)
          ~args:Arg.[]
          ~resolve:(fun _ ((kind, _) : async_inventory_failure * string option) ->
            kind)
      ; Schema.field "reason"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ ((_, reason) : async_inventory_failure * string option) ->
            reason)
      ]

let async_requests_observation_typ :
    (Graphql_request_context.ctx, [ `AsyncRequestsObservation ]) Schema.abstract_typ =
  Schema.union "AsyncRequestsObservation"

let async_observation_as_ready =
  Schema.add_type async_requests_observation_typ async_requests_ready_typ

let async_observation_as_unavailable =
  Schema.add_type async_requests_observation_typ async_requests_unavailable_typ

(* One Keeper's Board-attention counts, read from its candidate and partition
   ledgers. A section that is [null] is absent, and a ledger that could not be
   read is a read error, never an empty section. *)
let keeper_board_attention_held_reason_name :
    Keeper_board_attention_status.held_reason -> string = function
  | Keeper_board_attention_status.Candidate_membership_conflict ->
      "CANDIDATE_MEMBERSHIP_CONFLICT"
  | Keeper_board_attention_status.Durable_partition_invariant ->
      "DURABLE_PARTITION_INVARIANT"
  | Keeper_board_attention_status.Exact_flow_replayed -> "EXACT_FLOW_REPLAYED"
  | Keeper_board_attention_status.Exact_flow_bookkeeping_failed ->
      "EXACT_FLOW_BOOKKEEPING_FAILED"
  | Keeper_board_attention_status.Exact_completion_failed ->
      "EXACT_COMPLETION_FAILED"
  | Keeper_board_attention_status.Unexpected_worker_failure ->
      "UNEXPECTED_WORKER_FAILURE"
  | Keeper_board_attention_status.Exact_execution_quarantined ->
      "EXACT_EXECUTION_QUARANTINED"

let keeper_board_attention_held_reason_typ =
  Schema.enum "KeeperBoardAttentionHeldReason"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value
             (keeper_board_attention_held_reason_name v)
             ~value:v)
         Keeper_board_attention_status.all_of_held_reason)

let keeper_board_attention_waiting_typ =
  Schema.obj "KeeperBoardAttentionWaiting"
    ~fields:
      [ Schema.field "count"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (w : Keeper_board_attention_status.waiting) ->
            w.count)
      ; Schema.field "oldestCreatedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (w : Keeper_board_attention_status.waiting) ->
            w.oldest_created_at)
      ]

let keeper_board_attention_failed_typ =
  Schema.obj "KeeperBoardAttentionFailed"
    ~fields:
      [ Schema.field "count"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Keeper_board_attention_status.failed) ->
            f.count)
      ; Schema.field "latestFailedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Keeper_board_attention_status.failed) ->
            f.latest_failed_at)
      ]

let keeper_board_attention_held_typ =
  Schema.obj "KeeperBoardAttentionHeld"
    ~fields:
      [ Schema.field "reason"
          ~typ:(Schema.non_null keeper_board_attention_held_reason_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (h : Keeper_board_attention_status.held) ->
            h.reason)
      ; Schema.field "count"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (h : Keeper_board_attention_status.held) -> h.count)
      ; Schema.field "latestBlockedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (h : Keeper_board_attention_status.held) ->
            h.latest_blocked_at)
      ]

let keeper_board_attention_keeper_typ =
  Schema.obj "KeeperBoardAttentionKeeper"
    ~fields:
      [ Schema.field "keeperName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_board_attention_status.keeper_status) ->
            k.keeper_name)
      ; Schema.field "waiting"
          ~typ:keeper_board_attention_waiting_typ
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_board_attention_status.keeper_status) ->
            k.waiting)
      ; Schema.field "failed"
          ~typ:keeper_board_attention_failed_typ
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_board_attention_status.keeper_status) ->
            k.failed)
      ; Schema.field "held"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_board_attention_held_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_board_attention_status.keeper_status) ->
            k.held)
      ]

let keeper_board_attention_ledger_typ =
  Schema.enum "KeeperBoardAttentionLedger"
    ~values:
      [ Schema.enum_value "CANDIDATE"
          ~value:Keeper_board_attention_status.Candidate_ledger
      ; Schema.enum_value "PARTITION"
          ~value:Keeper_board_attention_status.Partition_ledger
      ]

let keeper_board_attention_ledger_unavailable_typ =
  Schema.obj "KeeperBoardAttentionLedgerUnavailable"
    ~fields:
      [ Schema.field "keeperName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_board_attention_status.read_error) ->
            e.keeper_name)
      ; Schema.field "ledger"
          ~typ:(Schema.non_null keeper_board_attention_ledger_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_board_attention_status.read_error) ->
            e.ledger)
      ]

let keeper_board_attention_rows_unreadable_typ =
  Schema.obj "KeeperBoardAttentionRowsUnreadable"
    ~fields:
      [ Schema.field "keeperName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:
            (fun _ ((e, _rows) : Keeper_board_attention_status.read_error * int) ->
            e.keeper_name)
      ; Schema.field "ledger"
          ~typ:(Schema.non_null keeper_board_attention_ledger_typ)
          ~args:Arg.[]
          ~resolve:
            (fun _ ((e, _rows) : Keeper_board_attention_status.read_error * int) ->
            e.ledger)
      ; Schema.field "rows"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:
            (fun _ ((_e, rows) : Keeper_board_attention_status.read_error * int) ->
            rows)
      ]

let keeper_board_attention_read_error_typ :
    (Graphql_request_context.ctx, [ `KeeperBoardAttentionReadError ]) Schema.abstract_typ =
  Schema.union "KeeperBoardAttentionReadError"

let keeper_board_attention_error_as_unavailable =
  Schema.add_type keeper_board_attention_read_error_typ
    keeper_board_attention_ledger_unavailable_typ

let keeper_board_attention_error_as_rows_unreadable =
  Schema.add_type keeper_board_attention_read_error_typ
    keeper_board_attention_rows_unreadable_typ

let wrap_keeper_board_attention_error
    (e : Keeper_board_attention_status.read_error) =
  match e.problem with
  | Keeper_board_attention_status.Ledger_unavailable ->
      keeper_board_attention_error_as_unavailable e
  | Keeper_board_attention_status.Rows_unreadable rows ->
      keeper_board_attention_error_as_rows_unreadable (e, rows)

let keeper_board_attention_typ =
  Schema.obj "KeeperBoardAttention"
    ~fields:
      [ Schema.field "keepers"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_board_attention_keeper_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (t : Keeper_board_attention_status.t) -> t.keepers)
      ; Schema.field "errors"
          ~typ:
            (Schema.non_null
               (Schema.list
                  (Schema.non_null keeper_board_attention_read_error_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (t : Keeper_board_attention_status.t) ->
            List.map wrap_keeper_board_attention_error t.errors)
      ]

(* A read of one Keeper's records. The caller's private-read right for that
   Keeper is judged before the name is looked at, and a context that supplies
   no judge fails the read instead of listing a Keeper nobody could judge. *)
let read_readable_keeper ?(submit = Domain_pool_ref.submit_io_or_inline) ~name
    (live : Graphql_request_context.live_ctx) keeper read =
  match live.Graphql_request_context.reads_keeper with
  | None -> Error (Gql_field_error.Failed "Keeper read judge is not configured")
  | Some reads_keeper ->
      if not (reads_keeper keeper) then
        Error
          (Gql_field_error.Forbidden
             "caller is not authorized for this Keeper")
      else if not (Keeper_config.validate_name keeper) then
        Error (Gql_field_error.Failed (Keeper_config.invalid_name_error keeper))
      else Ok (submit ~name read)

(* One Keeper's waiting inventory: the rows the Keeper waits on beside the
   rows no Keeper owns. [source] and [wakeProducer] carry the names the
   dashboard read gives them. *)
let keeper_waiting_row_typ =
  Schema.obj "KeeperWaitingRow"
    ~fields:
      [ Schema.field "keeperName"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : Server_keeper_waiting_inventory.waiting_row) ->
            r.keeper_name)
      ; Schema.field "source"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Server_keeper_waiting_inventory.waiting_row) ->
            Server_keeper_waiting_inventory.source_to_string r.source)
      ; Schema.field "waitingOn"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Server_keeper_waiting_inventory.waiting_row) ->
            r.waiting_on)
      ; Schema.field "what"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Server_keeper_waiting_inventory.waiting_row) ->
            r.what)
      ; Schema.field "wakeProducer"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Server_keeper_waiting_inventory.waiting_row) ->
            Server_keeper_waiting_inventory.wake_producer_to_string
              r.wake_producer)
      ; Schema.field "since"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (r : Server_keeper_waiting_inventory.waiting_row) ->
            r.since)
      ; Schema.field "dueAt"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (r : Server_keeper_waiting_inventory.waiting_row) ->
            r.due_at)
      ; Schema.field "nextAction"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Server_keeper_waiting_inventory.waiting_row) ->
            Server_keeper_waiting_inventory.next_action_to_string r.next_action)
      ]

let keeper_waiting_inventory_typ =
  Schema.obj "KeeperWaitingInventory"
    ~fields:
      [ Schema.field "keeperCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:
            (fun _ (s : Server_keeper_waiting_inventory.keeper_summary) ->
            s.keeper_count)
      ; Schema.field "waitingKeeperCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:
            (fun _ (s : Server_keeper_waiting_inventory.keeper_summary) ->
            s.waiting_keeper_count)
      ; Schema.field "rowCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:
            (fun _ (s : Server_keeper_waiting_inventory.keeper_summary) ->
            List.length s.keeper_rows)
      ; Schema.field "totalRowCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:
            (fun _ (s : Server_keeper_waiting_inventory.keeper_summary) ->
            List.length s.keeper_rows + List.length s.unowned_rows)
      ; Schema.field "oldestAgeSeconds"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:
            (fun _ (s : Server_keeper_waiting_inventory.keeper_summary) ->
            s.oldest_age_seconds)
      ; Schema.field "rows"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_waiting_row_typ)))
          ~args:Arg.[]
          ~resolve:
            (fun _ (s : Server_keeper_waiting_inventory.keeper_summary) ->
            s.keeper_rows @ s.unowned_rows)
      ]
