(** Why a Keeper's Owner refused a command, and whether the store may hold it anyway. *)

type operation_error_kind =
  | Invalid_operation_input
  | Unknown_operation
  | Operation_not_queued
  | Operation_idempotency_conflict
  | Operation_native_call_unsettled
  | Operation_store_unavailable

type error =
  | Reducer_rejected of Keeper_owner_reducer.error
  | Operation_rejected of Keeper_chat_operation_store.error
  | Store_unavailable of string
      (** A store call failed; it may have committed before it failed. *)
  | Store_fenced of string
      (** The command wrote nothing: a fence raised by an earlier fault
          refused it before it touched the store, or a Create found a stored
          meta that it could not set aside. *)
  | Owner_stopping
  | Owner_closed

(** Reject future external commands. *)

val error_to_string : error -> string

val operation_error_kind : Keeper_chat_operation_store.error -> operation_error_kind

val owner_error_of_operation_error : Keeper_chat_operation_store.error -> error
