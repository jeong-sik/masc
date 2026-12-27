(** Rendering a script already authorized for this reader. *)

val summary :
  Radio_store_database.t -> refusal:(Radio_store_script.kept -> string option) -> Radio_store_script.kept ->
  (Radio_store_fields.fields, string) result

val version :
  previous:(Radio_store_script.version -> string -> (Yojson.Safe.t option, string) result) ->
  Radio_store_script.version -> (Yojson.Safe.t, string) result

val correction : Radio_store_script.correction -> Yojson.Safe.t
