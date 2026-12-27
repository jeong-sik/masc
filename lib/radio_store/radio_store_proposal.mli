(** Private storage for the curator's suggestion and attribution. *)

type recording = { song : Radio_store_copy.recording; note : string }
type t = private {
  edition : string;
  opportunity : string;
  channel : string;
  curator : string;
  host : string;
  deadline : int;
}

val assignment :
  Radio_store_database.t -> Radio_store_clock.context -> host:string -> programme:string ->
  curator:string -> minimum:int -> (t, string) result
val present :
  Radio_store_database.t -> Radio_store_clock.context -> host:string -> programme:string -> (bool, string) result
val find : Radio_store_database.t -> t -> (recording option, string) result
val save :
  Radio_store_database.writing -> t -> recording -> links:string list -> at:float -> (unit, string) result
val recording : Radio_store_tracks.kept -> Radio_store_copy.recording
val origin :
  Radio_store_database.t -> Radio_store_clock.context -> current:bool -> host:string -> programme:string ->
  track:Radio_store_tracks.kept -> links:(Radio_station.Track.t -> (string list, string) result) ->
  prior:Radio_store_copy.offer option -> (Radio_store_copy.offer option, string) result
