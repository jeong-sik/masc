(** Which operation a (target, operation_id) reference of the delegate tools
    names among the operations its caller submitted to that target. An
    operation another caller submitted and an id no operation has are the same
    answer, [Not_own], and its match is counted from the caller's operations
    only: the rows whose source and id are read and whose source names the
    caller.

    Only the row the given id names can fail the call instead of answering it,
    whoever submitted it; for a member of a batch that includes its membership
    row and the row of the execution that holds it. [Owner_command_failed]
    carries the store's refusal to read them and [Source_unreadable] a source
    that does not decode. The content of no other row changes the result.

    The time the call takes is not part of that: it grows with the number of
    the target's operations whose id begins with the given id, other callers'
    included. *)

type found =
  | Own of Keeper_chat_operation.t
  | Not_own of Keeper_chat_operation_store.id_prefix_match
      (** No operation the caller submitted to the target has the given id.
          The match counts the operations there whose source and id are read,
          whose source names the caller and whose id begins with it. *)

type error =
  | Owner_command_failed of Keeper_owner_registry.command_error
  | Source_unreadable of string

val find
  :  base_path:string
  -> caller:string
  -> keeper_name:string
  -> Keeper_chat_operation.Operation_id.t
  -> (found, error) result

(** The wire [error_kind] of a refusal; [None] when nothing of the caller's
    begins with the given id. *)
val error_kind : Keeper_chat_operation_store.id_prefix_match -> string option

(** The execution writes the terminal reply, including when several
    submissions are members of that execution. *)
val reply_delivery_key :
  Keeper_chat_operation.t -> Keeper_chat_delivery_identity.delivery_key option

(** Only terminal assistant messages for this delivery in an exact turn. *)
val terminal_replies :
  delivery_key:Keeper_chat_delivery_identity.delivery_key ->
  Keeper_chat_store.chat_message list ->
  Keeper_chat_store.chat_message list

(** Only the failure rows of this delivery in an exact turn. *)
val request_failures :
  delivery_key:Keeper_chat_delivery_identity.delivery_key ->
  Keeper_chat_store.chat_message list ->
  Keeper_chat_store.chat_message list
