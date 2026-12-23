val stimulus :
  Keeper_fork_store.row -> receipt:string -> (Keeper_event_queue.stimulus, string) result
(** The queue carries a reference to a sealed result, never the fork's
    persona, private working context or mutable session state. *)

val validate :
  Keeper_fork_store.row -> keeper:string -> trace:string -> post_id:string ->
  Keeper_event_queue.fork_completion -> (unit, string) result
(** Check the receipt and original audience without projecting any content. *)

val made_in : Keeper_fork_store.row -> Ids.Turn_ref.t option list
(** The turn whose call started the fork: its model wrote the subject and the
    context after it read its conversation ([None] when the stored turn does
    not read). Empty for a fork the host started from a station event or a
    channel message. *)

val pocket :
  Keeper_fork_store.row -> keeper:string -> trace:string -> post_id:string ->
  basis:string option -> Keeper_event_queue.fork_completion -> (Yojson.Safe.t, string) result
(** Check the original owner, trace, destination and receipt. Only an exact
    match can project a pocket against the supplied execution basis. *)

val prepare :
  Keeper_fork_store.row -> keeper:string -> trace:string -> post_id:string ->
  Keeper_event_queue.fork_completion ->
  (basis:string option -> (Yojson.Safe.t, string) result, string) result
(** Complete the checked journal reads before asking the current owner
    about the task. Applying the returned projection does not yield. *)

val restore :
  Keeper_fork_store.row -> keeper:string -> trace:string -> post_id:string ->
  basis:string option -> Keeper_event_queue.fork_completion -> (Yojson.Safe.t, string) result
(** Blocking. After validating the current receipt, attach at most the
    most recently settled sibling proposal from this very turn and
    destination. The previous pocket never recursively embeds its own past.
    An unreadable prior is marked unavailable. A bad current receipt fails. *)
