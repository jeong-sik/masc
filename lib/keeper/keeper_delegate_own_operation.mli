(** Which operation a (target, operation_id) reference of the delegate tools
    names among the operations its caller submitted to that target. An
    operation another caller submitted and an id no operation has are the same
    answer, and that answer is a function of the caller's own operations only. *)

type found =
  | Own of Keeper_chat_operation.t
  | Not_own of Keeper_chat_operation_store.id_prefix_match
      (** No operation the caller submitted to the target has the given id.
          The match counts the caller's operations there whose id begins with it. *)

type error =
  | Owner_command_failed of Keeper_owner_registry.command_error
  | Source_unreadable of string

val is_submitted_by : caller:string -> Keeper_chat_operation.t -> (bool, string) result

val find
  :  base_path:string
  -> caller:string
  -> keeper_name:string
  -> Keeper_chat_operation.Operation_id.t
  -> (found, error) result

(** The wire [error_kind] of a refusal; [None] when nothing of the caller's
    begins with the given id. *)
val error_kind : Keeper_chat_operation_store.id_prefix_match -> string option
