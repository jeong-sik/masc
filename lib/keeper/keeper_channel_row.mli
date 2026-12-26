(** Whether a queued channel message can open a turn.

    The row names a message, and the Keeper's own log holds what the message
    says. No turn takes a row whose message is not in the log, or any row while
    the log holds something that does not parse. The same goes for a post that
    called the owner, once no cable brings it or while the cable cannot be
    read. Whoever reads the queue for work asks here, so such a row asks for no
    cycle and does not make its Keeper look busy to a group. *)

val event_id : Keeper_event_queue.stimulus -> string option
(** The message a channel row names. [None] for a row of another kind. *)

val owner_mention_standing :
  base_path:string ->
  keeper_name:string ->
  Keeper_external_attention.item ->
  [ `Stands | `Withdrawn | `Unread ]
(** Whether a cable still brings this message to the Keeper. Only a post that
    called the owner asks for one; every other message [`Stands]. *)

type opening =
  | Opens  (** A turn can take one of the rows now. *)
  | Opens_nothing  (** No turn takes any of them as things stand. *)
  | Not_read of Keeper_external_attention.read_error
      (** The log did not answer, and the next read may. Until one does, the
          Keeper has work. *)

val opening :
  base_path:string ->
  keeper_name:string ->
  Keeper_event_queue.stimulus Seq.t ->
  opening
(** What these rows ask for. A row of another kind [Opens], and the rows after
    it are not looked at. When all are channel rows, the Keeper's log is read
    once for all of them. *)
