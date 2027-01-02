(** A closed programme report and its presenter's private revision. *)

type request

val request : Radio_store_fields.fields -> (request, Radio_store_command.trouble) result
(** Refuse fields belonging to another action with [invalid_fields].
    An invalid argument value has code [invalid_input]. *)
val reads_only : request -> bool

val run :
  Radio_store_database.t ->
  station:(Radio_store_database.t -> (Radio_station.Config.t, Radio_store_command.trouble) result) ->
  by:string option -> now:(unit -> float) -> fits:(Yojson.Safe.t -> bool) ->
  mark_effect:(unit -> unit) -> request -> (Yojson.Safe.t, Radio_store_command.trouble) result
(** [station] loads the current roster and checks the participant
    inside the transaction. A configuration failure aborts the call. *)
