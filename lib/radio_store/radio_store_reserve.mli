(** What the station may introduce from a presenter's past broadcasts.
    No voice file, private note, listener message or script text is in
    the result. The station records a new introduction of its own. *)

type take = private {
  channel : string;
  recording : Radio_store_copy.recording;
  listen_for : string option;
  heard : float;
  script : string;
  revision : int;
}

val reviewed :
  Radio_store_database.t -> channel:string -> before:float -> (take list, string) result
(** One full broadcast per upload, the newest eligible one first. [before]
    is the start of the broadcast day. An approved take still has to clear
    the station's source settings, requests, rotation and available time. *)

val current :
  Radio_store_database.t -> before:float -> take -> (bool, string) result
(** Check the same revision again without loading the channel's history. *)

val playable :
  Radio_store_database.t -> Radio_station.Config.t -> current:bool ->
  Radio_station.Track.t list -> (Radio_station.Track.t list, string) result
(** Apply the current recording and receiver settings. A video the
    station has found unusable cannot be announced. When automatic
    playback is required, a usable video of the recording must exist. *)
