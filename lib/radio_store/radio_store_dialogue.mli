(** What the channel has aired, and what its presenter can pick up. *)

val aired :
  Radio_store_database.t -> Radio_store_clock.context ->
  host:string -> thread:string option -> (Yojson.Safe.t, string) result
(** In the caller's authorized programme snapshot, quote only completed
    speech. With no [thread], a newer question in any discussion blocks
    an older exchange. A closed thread cannot supply either turn. *)

type page = private {
  handover : Yojson.Safe.t;
  fields : Radio_store_fields.fields;
}

val read :
  Radio_store_database.t -> Radio_store_clock.context -> current:bool -> actor:string option ->
  matches:(Radio_store_piece.kept -> (bool, string) result) ->
  show:(Radio_store_piece.kept -> (Yojson.Safe.t, string) result) ->
  discussion:bool -> (page, string) result
(** Assemble the handover, live recap, on-air thread and optional
    presenter return in the caller's station snapshot. Use the trusted
    participant, the clock's programme check and its piece renderer.
    Only a discussion can carry the host's private fields. A later
    question in any thread blocks a return to an earlier answer. *)
