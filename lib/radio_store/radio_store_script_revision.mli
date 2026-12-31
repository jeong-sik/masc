(** A returned script belongs to the author of that exact revision. *)

type request
val request : Yojson.Safe.t -> (request, Radio_store_command.trouble) result

type desk = {
  actions : Radio_store_script_actions.desk;
  question : Radio_store_script.kept -> (Radio_store_script_verdict.question, string) result;
  (** What the patch is asked about a presenter's new words. *)
  context : Radio_store_script.kept -> (Radio_store_clock.context, string) result;
  replace : Radio_store_script.kept -> prior:Radio_store_copy.recording ->
    Radio_station.Track.t -> (Radio_store_tracks.kept, Radio_store_command.trouble) result;
  (** Check the guest turn, reservations, catalogue and linked releases
      against the rejected selection. Do not reserve or queue anything. *)
  origin : Radio_store_script.kept -> Radio_store_copy.song ->
    (Radio_store_copy.offer option, string) result;
  invitation : Radio_store_ask.kept ->
    (Radio_store_transcript.t, Radio_store_command.trouble) result;
  (** Recheck the guest's private access before reading the same
      invitation transcript they could read on the microphone. *)
}

val invoke :
  Radio_store_database.t ->
  load:(Radio_store_database.t -> at:float ->
        (Radio_station.Config.t * desk, Radio_store_command.trouble) result) ->
  installation:string -> actor:string option -> now:(unit -> float) -> mark_effect:(unit -> unit) ->
  fits:(Yojson.Safe.t -> bool) -> request -> (Yojson.Safe.t, Radio_store_command.trouble) result
(** The new copy, its question or invitation, microphone changes and complete
    reply must fit in this writer. Wake delivery only after success. *)
