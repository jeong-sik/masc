(** Explicit actions on an author's own script. An invitation to an
    editor never grants this authority. *)

type action = Cancel | Redispatch
type request
val request : action -> Yojson.Safe.t -> (request, Radio_store_command.trouble) result

type desk = {
  inputs : Radio_store_script_pages.inputs;
  current_settings : bool;
  retire : Radio_store_database.writing -> Radio_store_script.kept ->
    Radio_store_script.kept list -> (unit, string) result;
  (** Retire the calls for a waiting presenter after this invitation.
      The last argument contains only pending scripts on this programme.
      Do not wake the sender or change memory in the callback. *)
}

val invoke :
  Radio_store_database.t ->
  load:(Radio_store_database.t -> at:float ->
        (Radio_station.Config.t * desk, Radio_store_command.trouble) result) ->
  installation:string -> actor:string option -> now:(unit -> float) -> mark_effect:(unit -> unit) ->
  fits:(Yojson.Safe.t -> bool) -> request -> (Yojson.Safe.t, Radio_store_command.trouble) result
(** Load the roster and the active desk inside the writer. Check the
    caller, revision, exact message and room for the new summary in
    that transaction. Wake the sender only after success. *)
