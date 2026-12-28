(** Place a recording in the actual running order inside the queue
    writer. No reservation or notification is published by this read. *)

val song :
  Radio_store_clock.context -> handoff:float -> id:string -> requested:bool ->
  Radio_store_piece.kept list -> (bool, string) result
(** Standalone track, at its actual position. A listener must hear it
    in full. Even a presenter's own choice has to start in this slot. *)

val place :
  Radio_store_database.t -> Radio_store_clock.context ->
  handoff:float -> tick:float -> voice:string -> ?selection:Radio_store_piece.kept ->
  Radio_store_recording_window.need ->
  Radio_store_piece.kept list -> (Radio_retakes_laws.placement, string) result
(** Supply the handoff from the currently playing piece and the running
    order after pairing and moving any answer. For an introduction supply
    its exact [selection]. The song must occur after the voice, including
    all intervening pieces in its actual span. A guest's own booking is
    checked over the exact projected span. A request is protected only
    if its song would have finished in time without this answer. *)
