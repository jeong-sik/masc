(** Reads the events that {!Trpg_event.to_json} writes. A line that the table
    does not know is an error, never a default. *)

val of_json : Yojson.Safe.t -> string -> (Trpg_event.t, [> Trpg_json.log_error ]) result
