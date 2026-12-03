module Id = Keeper_chat_operation.Operation_id

type t =
  | Invalid_input of string
  | Unknown_operation of Id.t
  | Not_queued of Id.t
  | Not_running of Id.t
  | Idempotency_conflict of Id.t
  | Store_unavailable of string
  | Integrity_error of string
  | Native_call_unsettled

let to_string = function
  | Invalid_input detail -> "invalid Keeper chat operation: " ^ detail
  | Unknown_operation operation_id ->
    "unknown Keeper chat operation: " ^ Id.to_string operation_id
  | Not_queued operation_id ->
    "Keeper chat operation is not queued: " ^ Id.to_string operation_id
  | Not_running operation_id ->
    "Keeper chat operation is not running: " ^ Id.to_string operation_id
  | Idempotency_conflict operation_id ->
    "Keeper chat operation idempotency conflict: " ^ Id.to_string operation_id
  | Store_unavailable detail -> "Keeper chat operation store unavailable: " ^ detail
  | Integrity_error detail -> "Keeper chat operation store integrity error: " ^ detail
  | Native_call_unsettled ->
    "Keeper chat operation native call blocks this change: it is active without a terminal disposition or holds an unknown-effect receipt"
;;
