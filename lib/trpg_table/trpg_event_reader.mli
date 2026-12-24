(** Reads the events that {!Trpg_event.to_json} writes. A line that the table
    does not know is an error, never a default. *)

val of_json : Yojson.Safe.t -> string -> (Trpg_event.t, [> Trpg_json.log_error ]) result

val proposal : Yojson.Safe.t -> string -> (Trpg_scene_laws.proposal, [> Trpg_json.log_error ]) result
(** A campaign's number and a place, each from 1 and of nine digits at most,
    as a tool, an action or the log writes them. *)
