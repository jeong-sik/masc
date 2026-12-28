(** Place a recording in the actual running order inside the queue
    writer. No reservation or notification is published by this read. *)

val song :
  Radio_store_clock.context -> handoff:float -> id:string -> requested:bool ->
  Radio_store_piece.kept list -> (bool, string) result
(** Standalone track, at its actual position. A listener must hear it
    in full. Even a presenter's own choice has to start in this slot. *)

val place :
  ?introduced:(string * bool * int option) ->
  Radio_store_database.t -> Radio_store_clock.context ->
  handoff:float -> tick:float -> voice:string -> Radio_store_recording_window.need ->
  Radio_store_piece.kept list -> (Radio_retakes_laws.placement, string) result
(** Supply the handoff from the currently playing piece and the running
    order after pairing and moving any answer. An introduced song, specified
    by its ID, whether it is requested, and its optional offer deadline,
    must follow the voice and fit at its actual queue position. A guest's own booking is
    checked over the exact projected span. A request is protected only
    if its song would have finished in time without this answer. *)
