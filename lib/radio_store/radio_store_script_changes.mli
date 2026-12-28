(** Apply an author's explicit edits to an immutable returned version.
    Resolve material through the caller's current writer. *)

type request
val request : Yojson.Safe.t -> (request, Radio_store_command.trouble) result
val target : request -> Radio_store_script_form.target

type context = {
  today : Radio_store_date.t;
  requires_choice : bool;
  choose : prior:Radio_store_copy.recording -> Radio_station.Track.t ->
    (Radio_store_copy.recording, Radio_store_command.trouble) result;
  origin : Radio_store_copy.song -> (Radio_store_copy.offer option, string) result;
  heard : string -> (bool, string) result;
  answer : Radio_store_copy.answer -> (string list * string option, Radio_store_command.trouble) result;
}

val revise :
  context -> Radio_store_script.kept -> request -> (Radio_store_copy.t, Radio_store_command.trouble) result
(** The caller checks the author, pending turn and exact revision.
    A new selection never inherits the previous cue or substitution permission. *)
