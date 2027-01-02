(** Information about songs already collected by the station. A lookup
    never contacts an outside service or changes the work queue. *)

type song = private {
  video : string option;
  code : Radio_recording.isrc option;
}

val song : video:string option -> code:Radio_recording.isrc option -> (song, string) result
(** [None] means that the track has no corresponding video or recording
    number. A supplied video must be a valid YouTube identifier. *)

type track = private {
  id : Radio_station.Track.t;
  artist : string;
  title : string;
  song : song;
}

val tracks :
  Radio_store_database.t -> Radio_station.Track.t list -> (track list, string) result
(** In request order. Only known catalogue ids have an entry. *)

val scheduled : Radio_store_database.t -> now:float -> (song list, string) result
(** Songs on air, queued songs and the lists of programmes still to
    end. A programme drops off the list at its closing instant. *)

val lookup :
  Radio_store_notes.t -> Radio_store_database.t -> now:float -> activity:(song -> Radio_notes_laws.activity) ->
  whole:bool -> Radio_station.Track.t -> ((track * Radio_store_fields.fields) option, string) result
(** [None] denotes an unknown track. A known track has at least a state.
    With [whole], a performer's article may accompany the song article.
    [activity] reads the station's current list of lookups synchronously. *)

val recent :
  Radio_store_notes.t -> Radio_store_database.t -> channel:string -> now:float ->
  activity:(song -> Radio_notes_laws.activity) -> (Yojson.Safe.t list, string) result
(** Only actual starts from the last hour, in reverse playout order.
    Of the last two songs, quote only those with matching on-air credits
    and sourced material. *)

type airing = private {
  segment : string;
  channel : string;
  sequence : int;
  started : float;
  performer : string;
  name : string;
  current : song option;
}

val airings : Radio_store_database.t -> string list -> (airing list, string) result
(** In request order, only broadcasts with an original credit. The
    catalogue must still agree before it can supply a recording or video. *)
