(** Which songs of the catalog are the same recording, and where a listener can
    hear one. {!Radio_catalog_laws} decides both. *)

module Track = Radio_station.Track

(** {1 What the station found by itself} *)

(** What the same recordings are kept under. *)
type key = By_isrc of Radio_recording.isrc | By_track of Track.t

val link : Radio_store_database.writing -> key -> Track.t list -> at:float -> (int, string) result
(** Keeps these songs as one recording, and says how many of them the catalog
    has. A song leaves the recording it was kept with before. *)

val recording : Radio_store_database.t -> Track.t -> (key option, string) result

val siblings : Radio_store_database.t -> Track.t -> (Radio_store_tracks.kept list, string) result
(** Every song of its recording, itself too, in the order of {!Track.sources}. *)

val asked : Radio_store_database.writing -> Track.t -> Radio_catalog_laws.outcome -> at:float -> (unit, string) result
(** How the last question to the other services ended. *)

val due : Radio_store_database.t -> Track.t -> now:float -> (bool, string) result
(** Whether to ask them, by {!Radio_catalog_laws.ask_again}. *)

(** {1 What may be played} *)

type access
(** What the station's settings declare to be the same recording, and which
    videos no page can show. *)

val access : Radio_station.Config.t -> current:bool -> access
(** [current] is [false] once the settings file has changed and cannot be read.
    Its files and videos stay refused as before, and no song stands in for
    another. *)

(** A file of the station has to hold what its pin says. *)
type candidate = { id : Track.t; file : string option; pin : string option }

val itself : access -> Track.t -> Radio_store_tracks.details -> candidate
(** This song, with its pin when the settings have one. *)

val others : Radio_store_database.t -> access -> Track.t -> seconds:int -> (candidate list, string) result
(** What may be played for this song of so many seconds, besides itself. *)

val automatic :
  Radio_store_database.t -> access -> ordering:bool -> ready:(candidate -> bool) ->
  (Track.t * Radio_store_tracks.details) list -> (Track.source list list, string) result
(** Where a listener without any service can hear each of these songs. While
    songs are only put in order ([ordering]), a file without a pin is not
    looked at. *)
