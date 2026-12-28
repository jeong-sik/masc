(** Place a recording in the actual running order inside the queue
    writer. No reservation or notification is published by this read. *)

val place :
  Radio_store_database.t -> Radio_store_clock.context ->
  handoff:float -> tick:float -> voice:string -> Radio_store_recording_window.need ->
  Radio_store_piece.kept list -> (Radio_retakes_laws.placement, string) result
(** Supply the handoff from the currently playing piece and the running
    order after pairing and moving any answer. A guest's own booking is
    checked over the exact projected span. A request is protected only
    if its song would have finished in time without this answer. *)
