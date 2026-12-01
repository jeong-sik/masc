(** Passive chat rows the Discord gateway has taken and not yet written. The
    gateway registers each message before handling the next event. The
    Keeper's ingress lane or a triggered turn can then persist those rows.

    Pending writes are process-local. A restart can lose a message whose
    transcript row was not committed. *)

type item = Message | Reaction of { user_id : string; emoji : string }

type scope =
  | All
  | One of { conversation_id : string; message_id : string; item : item }
  | Before of { conversation_id : string; trigger_message_id : string }

val add :
  base_path:string ->
  keeper_name:string ->
  conversation_id:string ->
  message_id:string ->
  ?item:item ->
  (unit -> (unit, string) result) ->
  unit
(** Registers one write per pending message or distinct reaction. The callback
    runs outside the registry lock. *)

val write_pending :
  base_path:string -> keeper_name:string -> scope:scope -> (unit, string) result
(** Tries each matching write registered before this call, in arrival order.
    A successful write is removed. A failed write stays pending and the first
    failure is returned after the other matching writes have been attempted.
    Cancellation can stop a wait for a different writer or stop the drain
    between writes. A write started by this call settles before it observes
    cancellation. A callback must not call this function. *)
