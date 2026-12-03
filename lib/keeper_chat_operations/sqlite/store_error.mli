type t =
  | Invalid_input of string
  | Unknown_operation of Keeper_operation_id.t
  | Not_queued of Keeper_operation_id.t
  | Not_running of Keeper_operation_id.t
  | Idempotency_conflict of Keeper_operation_id.t
  | Store_unavailable of string
  | Integrity_error of string
  | Native_call_unsettled

val to_string : t -> string
