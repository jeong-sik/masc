(** What the presenter can pick up after a guest speaks. *)

val for_presenter :
  Radio_store_database.t -> Radio_store_clock.context -> current:bool -> actor:string option ->
  matches:(Radio_store_piece.kept -> (bool, string) result) ->
  Radio_store_recap.pair -> (Radio_store_fields.fields, string) result
(** Inside the same snapshot as the live recap. Use the current
    programme's playout checks for [matches]. A lost microphone or
    closed conversation gives no fields. A later question in another
    thread blocks [after_reply] even if it has no answer. *)
