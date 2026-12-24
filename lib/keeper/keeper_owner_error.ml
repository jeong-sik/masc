module Chat_operation_store = Keeper_chat_operation_store

type operation_error_kind =
  | Invalid_operation_input
  | Unknown_operation
  | Operation_not_queued
  | Operation_idempotency_conflict
  | Operation_native_call_unsettled
  | Operation_store_unavailable

type error =
  | Reducer_rejected of Keeper_owner_reducer.error
  | Operation_rejected of Chat_operation_store.error
  | Store_unavailable of string
  | Store_fenced of string
  | Owner_stopping
  | Owner_closed

let error_to_string = function
  | Reducer_rejected error -> Keeper_owner_reducer.error_to_string error
  | Operation_rejected error -> Chat_operation_store.error_to_string error
  | Store_unavailable detail -> "keeper owner store unavailable: " ^ detail
  | Store_fenced detail -> "keeper owner store fenced; nothing was written: " ^ detail
  | Owner_stopping -> "keeper owner is stopping"
  | Owner_closed -> "keeper owner is closed"
;;

let operation_error_kind = function
  | Chat_operation_store.Invalid_input _ -> Invalid_operation_input
  | Unknown_operation _ -> Unknown_operation
  | Not_queued _ | Not_running _ -> Operation_not_queued
  | Idempotency_conflict _ -> Operation_idempotency_conflict
  | Native_call_unsettled -> Operation_native_call_unsettled
  | Store_unavailable _ | Integrity_error _ -> Operation_store_unavailable
;;

let owner_error_of_operation_error = function
  | Chat_operation_store.Store_unavailable detail -> Store_unavailable detail
  | Integrity_error detail ->
    Store_unavailable ("Keeper chat operation integrity failure: " ^ detail)
  | (Invalid_input _ | Unknown_operation _ | Not_queued _ | Not_running _
    | Idempotency_conflict _ | Native_call_unsettled) as error ->
    Operation_rejected error
;;
